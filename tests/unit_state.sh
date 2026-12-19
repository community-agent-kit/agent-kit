#!/usr/bin/env bash
# Unit-тесты без Docker: каталог состояния KIT_STATE (путь, переезд из $KIT_ROOT/state, check_state), метка образов
# (KIT_IMAGE_TAG, чистое и грязное дерево), метка kit.copy на контейнерах и сетях, страж «~/.agent-kit не тронут».
# shellcheck disable=SC2016,SC2030,SC2031,SC2181,SC2015
set -uo pipefail
# shellcheck source=tests/harness.sh
. "$(dirname "${BASH_SOURCE[0]}")/harness.sh"
REAL_ROOT="$T_ROOT"
# shellcheck source=run.sh
. "$REAL_ROOT/run.sh"
trap t_cleanup_tmps EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@x GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@x
unset KIT_IMAGE_TAG

# ---------- страж: тесты не трогают настоящий ~/.agent-kit ----------
eq "страж: HOME теста — временная папка в .tmp/ проекта" "$T_BASE/home" "$HOME"
eq "страж: KIT_STATE по умолчанию в тестах — временный каталог" "$T_BASE/state-default" "$KIT_STATE"
ok "страж: настоящий HOME сохранён отдельно и отличается от HOME теста" test "$T_REAL_HOME" != "$HOME"

# ---------- kit_state_dir ----------
eq "kit_state_dir: KIT_STATE задан" "/some/where/st" "$(KIT_STATE=/some/where/st kit_state_dir)"
eq "kit_state_dir: по умолчанию ~/.agent-kit/state" "$HOME/.agent-kit/state" "$(unset KIT_STATE; kit_state_dir)"
out=$(KIT_STATE=rel/path kit_state_dir 2>&1) && rc=0 || rc=$?
eq "kit_state_dir: относительный путь — отказ" 1 "$rc"
has "kit_state_dir: сообщение про абсолютный путь" "$out" "абсолютный путь"
eq "run.sh при source экспортирует KIT_STATE" "$KIT_STATE" "$(bash -c 'printf %s "$KIT_STATE"')"
ok "страж: в HOME теста каталога .agent-kit нет" test ! -e "$HOME/.agent-kit"

# ---------- state_migrate ----------
mk_root() { # новая «копия kit» с папкой state/ (если $1 = with) и каталог состояния рядом
  local d
  d=$(t_mktmp)
  mkdir -p "$d/root"
  if [ "${1:-}" = "with" ]; then
    mkdir -p "$d/root/state/secrets"
    chmod 700 "$d/root/state"
    printf 'v\n' >"$d/root/state/secrets/x"
  fi
  printf '%s\n' "$d"
}
D=$(mk_root with)
out=$( (KIT_ROOT="$D/root" KIT_STATE="$D/new/state"; state_migrate) 2>&1) && rc=0 || rc=$?
eq "переезд (один каталог): код 0" 0 "$rc"
ok "переезд: файл на новом месте" test -f "$D/new/state/secrets/x"
ok "переезд: старого каталога нет" test ! -e "$D/root/state"
has "переезд: сообщение называет откуда" "$out" "$D/root/state"
has "переезд: сообщение называет куда" "$out" "-> $D/new/state"
eq "переезд: права каталога сохранены 700" 700 "$(file_mode "$D/new/state")"
out=$( (KIT_ROOT="$D/root" KIT_STATE="$D/new/state"; state_migrate) 2>&1) && rc=0 || rc=$?
eq "переезд повторно: код 0, ничего не делает" 0 "$rc"
eq "переезд повторно: без сообщения" "" "$out"

D=$(mk_root with)
mkdir -p "$D/new/state"
printf 'keep\n' >"$D/new/state/mine"
out=$( (KIT_ROOT="$D/root" KIT_STATE="$D/new/state"; state_migrate) 2>&1) && rc=0 || rc=$?
eq "переезд (оба каталога): ошибка" 1 "$rc"
has "переезд (оба): объяснение" "$out" "ничего не тронуто"
ok "переезд (оба): старый каталог на месте" test -f "$D/root/state/secrets/x"
ok "переезд (оба): новый каталог не тронут" test "$(cat "$D/new/state/mine")" = keep
eq "переезд (оба): новый каталог без чужих файлов" 1 "$(find "$D/new/state" -type f | grep -c .)"

D=$(mk_root)
out=$( (KIT_ROOT="$D/root" KIT_STATE="$D/new/state"; state_migrate) 2>&1) && rc=0 || rc=$?
eq "переезд (ничего нет): код 0" 0 "$rc"
ok "переезд (ничего нет): каталоги не созданы" test ! -e "$D/new" -a ! -e "$D/root/state"
( KIT_ROOT="$D/root" KIT_STATE="$D/new/state"; state_init ) >/dev/null 2>&1
eq "state_init создаёт каталог состояния 700" 700 "$(file_mode "$D/new/state")"

D=$(mk_root with)
out=$( (KIT_ROOT="$D/root" KIT_STATE="$D/root/state"; state_migrate) 2>&1) && rc=0 || rc=$?
eq "KIT_STATE = \$KIT_ROOT/state: переезда нет, код 0" 0 "$rc"
ok "KIT_STATE = \$KIT_ROOT/state: каталог цел" test -f "$D/root/state/secrets/x"

# переезд через ./run.sh (main): сообщение и результат
D=$(mk_root with)
cp -R "$REAL_ROOT/run.sh" "$REAL_ROOT/lib" "$REAL_ROOT/kit.env" "$D/root/"
out=$(cd "$D/root" && KIT_STATE="$D/new/state" /bin/bash ./run.sh secret set a.token </dev/null 2>&1) && rc=0 || rc=$?
has "run.sh: переезд при первом запуске команды" "$out" "состояние перенесено"
ok "run.sh: состояние переехало" test -f "$D/new/state/secrets/x"
D=$(mk_root with)
cp -R "$REAL_ROOT/run.sh" "$REAL_ROOT/lib" "$REAL_ROOT/kit.env" "$D/root/"
mkdir -p "$D/new/state"
out=$(cd "$D/root" && KIT_STATE="$D/new/state" /bin/bash ./run.sh check --static 2>&1) && rc=0 || rc=$?
has "run.sh: оба каталога — отказ с объяснением" "$out" "ничего не тронуто"
ok "run.sh: оба каталога — старый цел" test -f "$D/root/state/secrets/x"
out=$(cd "$D/root" && KIT_STATE="$D/new/state" /bin/bash ./run.sh help 2>&1) && rc=0 || rc=$?
eq "run.sh help не переносит состояние" 0 "$([ -e "$D/root/state/secrets/x" ] && echo 0 || echo 1)"

# ---------- check_state: внутри и вне копии ----------
mk_git() { # git-копия с .gitignore (state/ внутри) и состоянием; $1 — путь каталога состояния
  local d="$1"
  mkdir -p "$d"
  git -C "$d" init -q
  printf 'state/\n.tmp/\n' >"$d/.gitignore"
  git -C "$d" add .gitignore
  git -C "$d" commit -q -m init
}
D=$(t_mktmp)
mk_git "$D/copy"
mkdir -p "$D/out/secrets"
chmod 700 "$D/out" "$D/out/secrets"
printf 'v\n' >"$D/out/secrets/x"
chmod 600 "$D/out/secrets/x"
out=$(KIT_STATE="$D/out" check_state "$D/copy") && rc=0 || rc=$?
eq "check_state: KIT_STATE вне копии, всё в порядке — код 0" 0 "$rc"
chmod 755 "$D/out"
out=$(KIT_STATE="$D/out" check_state "$D/copy") && rc=0 || rc=$?
eq "check_state: права 755 — код 1" 1 "$rc"
has "check_state: права — сообщение" "$out" "имеет права 755, нужны 700"
chmod 700 "$D/out"
chmod 644 "$D/out/secrets/x"
out=$(KIT_STATE="$D/out" check_state "$D/copy") && rc=0 || rc=$?
has "check_state: секрет не 600 — сообщение" "$out" "права не 600: secrets/x"
out=$(KIT_STATE="$D/nonexistent" check_state "$D/copy") && rc=0 || rc=$?
eq "check_state: каталога нет — код 1" 1 "$rc"
D2=$(t_mktmp)
mkdir -p "$D2/plain"
mkdir -m 700 "$D2/state"
out=$(KIT_STATE="$D2/state" check_state "$D2/plain") && rc=0 || rc=$?
eq "check_state: состояние вне копии, копия не git — проверка git не нужна, код 0" 0 "$rc"
# состояние внутри копии: проверка «вне git» остаётся
mkdir -m 700 "$D/copy/state"
out=$(KIT_STATE="$D/copy/state" check_state "$D/copy") && rc=0 || rc=$?
eq "check_state: state/ внутри копии, в .gitignore — код 0" 0 "$rc"
printf '.tmp/\n' >"$D/copy/.gitignore"
out=$(KIT_STATE="$D/copy/state" check_state "$D/copy") && rc=0 || rc=$?
eq "check_state: state/ внутри копии без .gitignore — код 1" 1 "$rc"
has "check_state: сообщение про .gitignore" "$out" "state/ не в .gitignore"

# ---------- метка образов ----------
D=$(t_mktmp)
mk_git "$D/c"
short=$(git -C "$D/c" rev-parse --short HEAD)
eq "метка: чистое дерево — короткий хеш" "$short" "$(KIT_ROOT="$D/c" kit_image_tag)"
eq "kit_image: kit-<цель>:<хеш>" "kit-agy:$short" "$(KIT_ROOT="$D/c" kit_image agy)"
printf 'x\n' >"$D/c/new.txt"
eq "метка: неотслеживаемый файл — wip" wip "$(KIT_ROOT="$D/c" kit_image_tag)"
rm "$D/c/new.txt"
printf 'y\n' >>"$D/c/.gitignore"
eq "метка: правка отслеживаемого файла — wip" wip "$(KIT_ROOT="$D/c" kit_image_tag)"
eq "kit_image: грязное дерево — kit-try:wip" "kit-try:wip" "$(KIT_ROOT="$D/c" kit_image try)"
git -C "$D/c" checkout -q .gitignore
eq "метка: после возврата правки снова хеш" "$short" "$(KIT_ROOT="$D/c" kit_image_tag)"
mkdir -p "$D/c/state"
eq "метка: игнорируемый каталог не делает дерево грязным" "$short" "$(KIT_ROOT="$D/c" kit_image_tag)"
eq "метка: KIT_IMAGE_TAG задана явно (чистое дерево)" "v1.2" "$(KIT_ROOT="$D/c" KIT_IMAGE_TAG=v1.2 kit_image_tag)"
printf 'z\n' >"$D/c/new.txt"
eq "метка: KIT_IMAGE_TAG задана явно (грязное дерево)" "v1.2" "$(KIT_ROOT="$D/c" KIT_IMAGE_TAG=v1.2 kit_image_tag)"
eq "kit_image: явная метка" "kit-egress:v1.2" "$(KIT_ROOT="$D/c" KIT_IMAGE_TAG=v1.2 kit_image egress)"
for bad in 'a b' '-x' '.x' 'a:b' 'a/b' 'a;b'; do
  out=$(KIT_ROOT="$D/c" KIT_IMAGE_TAG="$bad" kit_image_tag 2>&1) && rc=0 || rc=$?
  eq "метка: недопустимая KIT_IMAGE_TAG «${bad}» — отказ" 1 "$rc"
done
mkdir -p "$D/nogit"
eq "метка: не git-каталог — wip" wip "$(KIT_ROOT="$D/nogit" kit_image_tag)"
mkdir -p "$D/c/sub"
eq "метка: подкаталог чужого репо не считается копией — wip" wip "$(KIT_ROOT="$D/c/sub" kit_image_tag)"
git -C "$D/c" add new.txt
git -C "$D/c" commit -q -m two
short2=$(git -C "$D/c" rev-parse --short HEAD)
ok "метка: другой коммит — другой хеш (копии не мешают друг другу)" test "$short" != "$short2"
eq "метка: новый коммит, чистое дерево" "$short2" "$(KIT_ROOT="$D/c" kit_image_tag)"
# ссылка на копию: путь физический
ln -s "$D/c" "$D/link"
eq "метка: копия по символьной ссылке — тот же хеш" "$short2" "$(KIT_ROOT="$D/link" kit_image_tag)"

# check печатает метку (статический режим, настоящий корень, временное состояние)
out=$(cd "$REAL_ROOT" && KIT_IMAGE_TAG=probe1 /bin/bash ./run.sh check --static 2>&1) || true
has "check: печатает метку образов" "$out" "метка образов: probe1"

# ---------- метка kit.copy на контейнерах и сетях ----------
kit_load
RRP=$(cd -P "$REAL_ROOT" && pwd)
for kind in run login try; do
  container_args "$kind" agy lbl1
  all=" ${CONTAINER_ARGS[*]} "
  has "container_args $kind: --label kit.copy=<путь копии>" "$all" " --label kit.copy=$RRP "
  eq "container_args $kind: kit.copy ровно один раз" 1 "$(printf '%s' "$all" | grep -o 'kit\.copy=' | grep -c .)"
done
for kind in egress egress-test; do
  container_args "$kind" agy lbl1 enforce
  all=" ${CONTAINER_ARGS[*]} "
  has "container_args $kind: --label kit.copy=<путь копии>" "$all" " --label kit.copy=$RRP "
done
container_args run agy lbl1
base=("${CONTAINER_ARGS[@]}")
ok "check_flags run: с меткой kit.copy проходит" check_flags run "${base[@]}"
# убрать пару «--label kit.copy=…»
no_copy=()
i=0
while [ "$i" -lt "${#base[@]}" ]; do
  if [ "${base[$i]}" = "--label" ] && [ "${base[$((i + 1))]#kit.copy=}" != "${base[$((i + 1))]}" ]; then i=$((i + 2)); continue; fi
  no_copy+=("${base[$i]}")
  i=$((i + 1))
done
out=$(check_flags run "${no_copy[@]}") && rc=0 || rc=$?
eq "check_flags run: без kit.copy — отказ" 1 "$rc"
has "check_flags run: без kit.copy — сообщение" "$out" "kit.copy"
out=$(check_flags run "${base[@]}" --label "kit.copy=$RRP") && rc=0 || rc=$?
eq "check_flags run: kit.copy дважды — отказ" 1 "$rc"
out=$(check_flags run "${no_copy[@]}" --label "kit.copy=/other/copy") && rc=0 || rc=$?
eq "check_flags run: kit.copy чужой копии — отказ" 1 "$rc"
out=$(check_flags run "${no_copy[@]}" --label "kit.copy=/other/copy" --label "kit.copy=$RRP") && rc=0 || rc=$?
eq "check_flags run: лишняя чужая метка — отказ" 1 "$rc"

# сети: подставной docker записывает аргументы
FB=$(t_mktmp)
cat >"$FB/docker" <<'DEOF'
#!/bin/sh
printf '%s\n' "$*" >>"$FAKE_DLOG"
case "$1" in
  create) echo fakecid ;;
  logs) echo '{"event": "listening"}' ;;
  inspect) echo true ;;
esac
exit 0
DEOF
chmod +x "$FB/docker"
export FAKE_DLOG="$FB/docker.log"
: >"$FAKE_DLOG"
( PATH="$FB:$PATH"; net_up lbl2 agy enforce ) >/dev/null 2>&1; eq "net_up с подставным docker: код 0" 0 $?
nets=$(grep '^network create' "$FAKE_DLOG")
eq "net_up: создано две сети" 2 "$(printf '%s\n' "$nets" | grep -c .)"
eq "net_up: обе сети с меткой kit.copy" 2 "$(printf '%s\n' "$nets" | grep -c -- "--label kit.copy=$RRP ")"
eq "net_up: обе сети с меткой kit.run" 2 "$(printf '%s\n' "$nets" | grep -c -- '--label kit.run=lbl2 ')"
ok "net_up: kit-egress создан с меткой kit.copy" grep -q -- "^create .*--label kit.copy=$RRP " "$FAKE_DLOG"
eq "net_up: образ kit-egress с меткой (KIT_IMAGE_TAG не задана — wip или хеш)" 1 "$(grep -c "^create .* kit-egress:[A-Za-z0-9_.-]*\( \|$\)" "$FAKE_DLOG")"

finish
