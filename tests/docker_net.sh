#!/usr/bin/env bash
# Сеть на прогон через настоящие net_up/net_down и container_args, без внешней сети: внешняя сеть прогона
# --internal, подставной хост получает имя из настоящего списка agy. Плюс копирование lib и окружение контейнеров.
# shellcheck disable=SC2016  # переменные раскрываются внутри контейнера
set -uo pipefail
# shellcheck source=tests/harness.sh
. "$(dirname "${BASH_SOURCE[0]}")/harness.sh"
KIT_ROOT="$T_ROOT" KIT_STATE="$T_STATE_DEFAULT"
export KIT_ROOT
# shellcheck source=lib/common.sh
. "$KIT_ROOT/lib/common.sh"
# shellcheck source=lib/agents.sh
. "$KIT_ROOT/lib/agents.sh"
KTAG=$(kit_image_tag) # метка образов этой копии (до подмены KIT_ROOT)
kit_load
for a in $KIT_AGENTS; do kit_gen "$a" || { fail "kit_gen $a"; finish; exit 1; }; done

ID1="t$$a"
ID2="t$$b"
TL="kit.test=$$"
cleanup() {
  local c
  net_down "$ID1" >/dev/null 2>&1
  net_down "$ID2" >/dev/null 2>&1
  for c in $(docker ps -aq --filter "label=$TL"); do docker rm -f "$c" >/dev/null 2>&1; done
  t_cleanup_tmps
}
trap cleanup EXIT

TMP=$(t_mktmp)

fake_server() { # <сеть> <id> <алиас...>: подставной хост на 443
  local net="$1" id="$2" al=() a
  shift 2
  for a in "$@"; do al+=(--network-alias "$a"); done
  docker run -d --label "$TL" --label "kit.run=$id" --network "$net" "${al[@]}" -u 10001:10001 kit-try:"$KTAG" \
    sh -c 'mkdir -p /tmp/srv && head -c 1024 /dev/zero >/tmp/srv/blob && cd /tmp/srv && exec python3 -m http.server 443' >/dev/null
}
agent_run() { # <id> <команда...>: контейнер агента с настоящими флагами run
  local id="$1"
  shift
  container_args run agy "$id"
  docker run --rm "${CONTAINER_ARGS[@]}" --entrypoint "" kit-try:"$KTAG" "$@"
}
wait_fake() { # <id>
  local i=0
  until docker run --rm --network "kit-ext-$1" kit-try:"$KTAG" curl -s -o /dev/null --connect-timeout 2 http://oauth2.googleapis.com:443/blob 2>/dev/null; do
    i=$((i + 1))
    [ "$i" -le 20 ] || return 1
    sleep 1
  done
}

# ---------- enforce ----------
if net_up "$ID1" agy enforce ext-internal; then pass "net_up: сети и kit-egress подняты"; else fail "net_up не удался"; fi
fake_server "kit-ext-$ID1" "$ID1" oauth2.googleapis.com blocked.test
ok "подставной хост доступен во внешней сети" wait_fake "$ID1"

eq "сеть kit-agents-<id>: internal" true "$(docker network inspect -f '{{.Internal}}' "kit-agents-$ID1")"
eq "сеть kit-agents-<id>: метка kit.run" "$ID1" "$(docker network inspect -f '{{index .Labels "kit.run"}}' "kit-agents-$ID1")"
eq "сеть kit-ext-<id>: метка kit.run" "$ID1" "$(docker network inspect -f '{{index .Labels "kit.run"}}' "kit-ext-$ID1")"
eq "kit-egress-<id>: метка kit.run" "$ID1" "$(docker inspect -f '{{index .Config.Labels "kit.run"}}' "kit-egress-$ID1")"
eq "kit-egress: пользователь 10001:10001" "10001:10001" "$(docker inspect -f '{{.Config.User}}' "kit-egress-$ID1")"
eq "kit-egress: корневая ФС только для чтения" true "$(docker inspect -f '{{.HostConfig.ReadonlyRootfs}}' "kit-egress-$ID1")"
has "kit-egress: cap-drop ALL" "$(docker inspect -f '{{.HostConfig.CapDrop}}' "kit-egress-$ID1")" "ALL"
has "kit-egress: no-new-privileges" "$(docker inspect -f '{{.HostConfig.SecurityOpt}}' "kit-egress-$ID1")" "no-new-privileges"
has "kit-egress: список агента из образа" "$(docker inspect -f '{{.Config.Env}}' "kit-egress-$ID1")" "EGRESS_ALLOW=/etc/kit-egress/allow/agy.txt"

out=$(agent_run "$ID1" curl -sS -p -o /dev/null -w '%{http_code}' http://oauth2.googleapis.com:443/blob 2>&1) || true
eq "enforce: разрешённый хост через прокси из окружения (http_proxy) — 200" 200 "$out"
out=$(agent_run "$ID1" curl -sS -p -o /dev/null -w '%{http_code}' http://blocked.test:443/blob 2>&1) || true
has "enforce: неразрешённый хост — отказ прокси" "$out" "403"
out=$(agent_run "$ID1" sh -c 'curl -sS -p -o /dev/null -w "%{http_code}" -x "$HTTPS_PROXY" http://oauth2.googleapis.com:443/blob' 2>&1) || true
eq "HTTPS_PROXY (верхний регистр) указывает на kit-egress" 200 "$out"

nok "агент не достигает хоста по имени без прокси" agent_run "$ID1" curl -sS --noproxy '*' --connect-timeout 3 -o /dev/null http://blocked.test:443/blob
nok "агент не достигает 1.1.1.1 без прокси" agent_run "$ID1" curl -sS --noproxy '*' --connect-timeout 3 -o /dev/null https://1.1.1.1/
nok "внешнего DNS нет (example.com)" agent_run "$ID1" getent hosts example.com
nok "host.docker.internal не разрешается" agent_run "$ID1" getent hosts host.docker.internal
nok "gateway.docker.internal не разрешается" agent_run "$ID1" getent hosts gateway.docker.internal
nok "host.docker.internal недоступен по HTTP" agent_run "$ID1" curl -sS --noproxy '*' --connect-timeout 3 -o /dev/null http://host.docker.internal/
gw=$(docker network inspect -f '{{range .IPAM.Config}}{{.Gateway}}{{end}}' "kit-agents-$ID1")
if [ -n "$gw" ]; then
  nok "адрес шлюза сети ($gw) недоступен" agent_run "$ID1" curl -sS --noproxy '*' --connect-timeout 3 -o /dev/null "http://$gw/"
else
  pass "у внутренней сети нет адреса шлюза"
fi
nok "агент не достигает хоста подставной внешней сети напрямую" agent_run "$ID1" curl -sS --noproxy '*' --connect-timeout 3 -o /dev/null http://oauth2.googleapis.com:443/blob

net_down "$ID1" "$TMP/egress1.log"
sum=$(grep '"event": "summary"' "$TMP/egress1.log" | tail -n 1)
has "net_down: журнал содержит summary" "$sum" '"event": "summary"'
has "net_down: summary содержит счётчик up" "$sum" '"up":'
eq "net_down: контейнеров прогона не осталось" 0 "$(docker ps -aq --filter "label=kit.run=$ID1" | grep -c . || true)"
eq "net_down: сетей прогона не осталось" 0 "$(docker network ls -q --filter "label=kit.run=$ID1" | grep -c . || true)"

# ---------- log (вход) ----------
if net_up "$ID2" agy log ext-internal; then pass "net_up log: поднят"; else fail "net_up log не удался"; fi
fake_server "kit-ext-$ID2" "$ID2" blocked.test oauth2.googleapis.com
ok "подставной хост (log) доступен" wait_fake "$ID2"
out=$(agent_run "$ID2" curl -sS -p -o /dev/null -w '%{http_code}' http://blocked.test:443/blob 2>&1) || true
eq "log: неразрешённый хост проходит" 200 "$out"
net_down "$ID2" "$TMP/egress2.log"
has "log: журнал содержит would-deny" "$(cat "$TMP/egress2.log")" '"event": "would-deny"'

# ---------- копирование через lib ----------
mkdir -p "$TMP/in/proj"
printf 'data\n' >"$TMP/in/proj/f.txt"
CID=$(docker create --label "$TL" --network none -u 10001:10001 kit-base:"$KTAG" sh -c 'mkdir -p /work/out; stat -c %u:%g /work/proj/f.txt > /work/out/owner.txt; echo r > /work/out/r.txt')
ok "copy_in: копирование внутрь" copy_in "$CID" "$TMP/in" /work proj
docker start -a "$CID" >/dev/null 2>&1
ok "copy_out: копирование наружу в новую папку (создаётся сама)" copy_out "$CID" /work/out "$TMP/out1"
eq "copy_out: содержимое получено" "r" "$(cat "$TMP/out1/out/r.txt" 2>/dev/null)"
eq "copy_in: владелец файла внутри 10001:10001" "10001:10001" "$(cat "$TMP/out1/out/owner.txt" 2>/dev/null)"
ok "copy_out: владелец — пользователь хоста" test -O "$TMP/out1/out/r.txt"
nok "copy_out: несуществующий путь — отказ" copy_out "$CID" /work/nope "$TMP/out2"
mkdir "$TMP/out3"
nok "copy_out: уже существующая папка — отказ" copy_out "$CID" /work/out "$TMP/out3"

# ---------- окружение контейнеров kit-* (токена нет) ----------
FX=$(t_mktmp)
mkdir -p "$FX/state/secrets"
printf 'fixturesecretvalue1234\n' >"$FX/state/secrets/fx"
N1="kit-test-envname-$$"
N2="kit-test-envval-$$"
docker create --label "$TL" --label "kit.run=fx$$" --name "$N1" -e KIT_TEST_TOKEN=x kit-base:"$KTAG" true >/dev/null
docker create --label "$TL" --label "kit.run=fx$$" --name "$N2" -e FOO=fixturesecretvalue1234 kit-base:"$KTAG" true >/dev/null
out=$(check_container_env "$FX") && rc=0 || rc=$?
eq "check_container_env: найдено нарушение — код 1" 1 "$rc"
has "check_container_env: имя переменной с token" "$out" "в окружении контейнера $N1 есть переменная"
has "check_container_env: значение секрета из state/secrets" "$out" "в окружении контейнера $N2 есть значение секрета из state/secrets/fx"
hasnt "check_container_env: значение секрета не печатается" "$out" "fixturesecretvalue1234"
# значения секретов и путь state/secrets в аргументах, метках и монтированиях
N4="kit-test-envcmd-$$"
N5="kit-test-envlabel-$$"
N6="kit-test-envmount-$$"
docker create --label "$TL" --label "kit.run=fx$$" --name "$N4" kit-base:"$KTAG" echo fixturesecretvalue1234 >/dev/null
docker create --label "$TL" --label "kit.run=fx$$" --label "x=fixturesecretvalue1234" --name "$N5" kit-base:"$KTAG" true >/dev/null
docker create --label "$TL" --label "kit.run=fx$$" -v "$FX/state/secrets:/s:ro" --name "$N6" kit-base:"$KTAG" true >/dev/null
out=$(check_container_env "$FX") || true
has "check_container_env: значение секрета в команде контейнера" "$out" "контейнера $N4 есть значение секрета из state/secrets/fx"
has "check_container_env: значение секрета в метке контейнера" "$out" "контейнера $N5 есть значение секрета из state/secrets/fx"
has "check_container_env: путь state/secrets в монтированиях" "$out" "контейнера $N6 есть путь state/secrets"
hasnt "check_container_env: значение секрета не печатается (команда, метка)" "$out" "fixturesecretvalue1234"
# пустые и короткие (<16) значения секретов не совпадают со всем подряд
FX2=$(t_mktmp)
mkdir -p "$FX2/state/secrets"
printf 'ab\n\nshort\n' >"$FX2/state/secrets/short"
N3="kit-test-envshort-$$"
docker create --label "$TL" --label "kit.run=fx$$" --name "$N3" -e FOO=abshort -e BAR=x kit-base:"$KTAG" true >/dev/null
out=$(check_container_env "$FX2" | grep -c "$N3" || true)
eq "check_container_env: короткие и пустые значения секретов не дают ложных срабатываний" 0 "$out"
docker rm -f "$N1" "$N2" "$N3" "$N4" "$N5" "$N6" >/dev/null 2>&1
out=$(check_container_env "$FX" | grep -c "kit-test-env" || true)
eq "check_container_env: после удаления контейнеров нарушений нет" 0 "$out"

finish
