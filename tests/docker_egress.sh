#!/usr/bin/env bash
# Сетевой тест kit-egress без внешней сети: две docker-сети (обе --internal), подставной хост с алиасами
# в «внешней» сети, прокси в обеих, клиент только во внутренней.
# Проверяет: enforce (разрешённый 200, неразрешённый и чужой порт и IP-литерал 403, не-CONNECT 405),
# нет прямого выхода и внешнего DNS у клиента, режим log (would-deny, пропуск), счётчик байт в summary,
# порог отправленного (over-limit, закрытие туннеля, новый CONNECT 403, код выхода 3).
# Использование: tests/docker_egress.sh   (нужны образы kit-egress:<метка>, kit-base:<метка>, kit-try:<метка>)
set -euo pipefail
# shellcheck source=lib/common.sh
KTAG=$(. "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"; kit_image_tag) # метка образов этой копии

ID="t$$"
IN="kit-test-in-$ID"
EXT="kit-test-ext-$ID"
FAKE="kit-test-fake-$ID"
TESTIMG="kit-egress-test:$ID"
LABEL="kit.test=$ID"
FAILS=0
PASSES=0
PROXY_PORT=3128

cleanup() {
  local c
  for c in $(docker ps -aq --filter "label=$LABEL"); do docker rm -f "$c" >/dev/null 2>&1 || true; done
  docker network rm "$IN" "$EXT" >/dev/null 2>&1 || true
  docker rmi "$TESTIMG" >/dev/null 2>&1 || true
}
trap cleanup EXIT

pass() { printf 'PASS: %s\n' "$1"; PASSES=$((PASSES + 1)); }
fail() { printf 'FAIL: %s\n' "$1"; FAILS=$((FAILS + 1)); }
check() { # <имя> <команда...>
  local name="$1"
  shift
  if "$@"; then pass "$name"; else fail "$name"; fi
}
contains() { case "$1" in *"$2"*) return 0 ;; *) return 1 ;; esac; }

has_all_reasons() {
  contains "$1" '"reason": "not-allowed"' && contains "$1" '"reason": "port"' &&
    contains "$1" '"reason": "ip-literal"' && contains "$1" '"reason": "method"'
}
counters_ok() { [ "${1:-0}" -ge 204800 ] && [ "${2:-0}" -gt 0 ]; }

client() { # команда в клиентском контейнере: только внутренняя сеть, без привилегий
  docker run --rm --label "$LABEL" --network "$IN" --cap-drop ALL --security-opt no-new-privileges \
    --pids-limit 128 --memory 256m kit-base:"$KTAG" "$@"
}

# --- окружение ---
docker network create --internal --label "$LABEL" "$IN" >/dev/null
docker network create --internal --label "$LABEL" "$EXT" >/dev/null

# Образ прокси с тестовым списком (один файл данных; код прокси тот же).
printf 'FROM kit-egress:%s\nUSER root\nRUN printf "allowed.test\\n" > /etc/kit-egress/allow/test.txt\nUSER 10001:10001\n' "$KTAG" |
  docker build -q -t "$TESTIMG" - >/dev/null

docker run -d --label "$LABEL" --name "$FAKE" --network "$EXT" \
  --network-alias allowed.test --network-alias blocked.test -u 10001:10001 kit-try:"$KTAG" \
  sh -c 'mkdir -p /tmp/srv && head -c 204800 /dev/zero >/tmp/srv/blob && cd /tmp/srv && exec python3 -c "
import http.server as h
class H(h.SimpleHTTPRequestHandler):
    def do_POST(self):
        n = int(self.headers[\"Content-Length\"])
        while n > 0:
            n -= len(self.rfile.read(min(n, 65536)))
        self.send_response(200)
        self.send_header(\"Content-Length\", \"0\")
        self.end_headers()
h.test(H, port=443, bind=\"0.0.0.0\")
"' >/dev/null

start_proxy() { # <имя> <режим> [порог МБ]
  local name="$1" mode="$2" maxmb="${3:-0}" priv=(-e EGRESS_TEST_ALLOW_PRIVATE=1)
  [ -z "${STRICT:-}" ] || priv=()
  docker create --label "$LABEL" --name "$name" --network "$IN" --cap-drop ALL \
    --security-opt no-new-privileges --read-only --pids-limit 128 --memory 256m \
    -e EGRESS_ALLOW=/etc/kit-egress/allow/test.txt -e "EGRESS_MODE=$mode" -e "EGRESS_MAX_UP_MB=$maxmb" ${priv[@]+"${priv[@]}"} \
    "$TESTIMG" >/dev/null
  docker network connect "$EXT" "$name"
  docker start "$name" >/dev/null
  local i=0
  until docker logs "$name" 2>&1 | grep -q '"event": "listening"'; do
    i=$((i + 1))
    [ "$i" -le 30 ] || { fail "прокси $name не запустился"; return 1; }
    sleep 1
  done
}

stop_proxy() { # <имя>: SIGTERM, ждёт завершения, печатает код выхода
  docker stop -t 10 "$1" >/dev/null
  docker inspect -f '{{.State.ExitCode}}' "$1"
}

# Подставной хост готов?
i=0
until client curl -s -o /dev/null --noproxy '*' --connect-timeout 2 "http://allowed.test:443/blob" 2>/dev/null ||
  docker run --rm --label "$LABEL" --network "$EXT" kit-base:"$KTAG" curl -s -o /dev/null --connect-timeout 2 http://allowed.test:443/blob; do
  i=$((i + 1))
  [ "$i" -le 20 ] || { fail "подставной хост не поднялся"; break; }
  sleep 1
done

# --- enforce ---
P1="kit-test-egress-enforce-$ID"
start_proxy "$P1" enforce
PX="http://$P1:$PROXY_PORT"

out=$(client curl -sS -p -x "$PX" -o /dev/null -w '%{http_code} %{size_download}' http://allowed.test:443/blob 2>&1) || true
check "enforce: разрешённый хост через CONNECT — 200 и 204800 байт" contains "$out" "200 204800"

out=$(client curl -sS -p -x "$PX" -o /dev/null -w '%{http_code}' http://blocked.test:443/blob 2>&1) || true
check "enforce: неразрешённый хост — отказ (CONNECT 403)" contains "$out" "403"

out=$(client curl -sS -p -x "$PX" -o /dev/null http://allowed.test:80/ 2>&1) || true
check "enforce: чужой порт (80) — 403" contains "$out" "403"

out=$(client curl -sS -p -x "$PX" -o /dev/null http://1.1.1.1:443/ 2>&1) || true
check "enforce: IP-литерал — 403" contains "$out" "403"

out=$(client curl -sS -x "$PX" -o /dev/null -w '%{http_code}' http://allowed.test:443/blob 2>&1) || true
check "обычный (не CONNECT) запрос через прокси — 405" contains "$out" "405"

out=$(client curl -sS --noproxy '*' --connect-timeout 3 -o /dev/null http://allowed.test:443/blob 2>&1) && rc=0 || rc=$?
check "клиент без прокси не достигает хоста по имени (нет DNS)" test "$rc" -ne 0
out=$(client curl -sS --noproxy '*' --connect-timeout 3 -o /dev/null https://1.1.1.1/ 2>&1) && rc=0 || rc=$?
check "клиент без прокси не достигает 1.1.1.1" test "$rc" -ne 0
out=$(client getent hosts example.com 2>&1) && rc=0 || rc=$?
check "внешнего DNS у клиента нет" test "$rc" -ne 0

code=$(stop_proxy "$P1")
logs=$(docker logs "$P1" 2>&1)
check "журнал: allow и deny записаны" contains "$logs" '"event": "deny"'
check "журнал: причины not-allowed, port, ip-literal, method" has_all_reasons "$logs"
summary=$(printf '%s\n' "$logs" | grep '"event": "summary"' | tail -n 1)
down=$(printf '%s' "$summary" | sed -n 's/.*"down": \([0-9]*\).*/\1/p')
up=$(printf '%s' "$summary" | sed -n 's/.*"up": \([0-9]*\).*/\1/p')
printf 'summary: %s\n' "$summary"
check "summary: счётчик down >= 204800 и up > 0" counters_ok "$down" "$up"
check "код выхода прокси при штатной остановке — 0" test "$code" = "0"

# --- без тестового исключения: имя из списка, разрешающееся в частный адрес, отвергается (enforce и log) ---
for m in enforce log; do
  PS="kit-test-egress-strict-$m-$ID"
  STRICT=1 start_proxy "$PS" "$m"
  out=$(client curl -sS -p -x "http://$PS:$PROXY_PORT" -o /dev/null -w '%{http_code}' http://allowed.test:443/blob 2>&1) || true
  check "$m: имя из списка с частным адресом — 403 (без тестового исключения)" contains "$out" "403"
  stop_proxy "$PS" >/dev/null
  check "$m: журнал — причина private-address" contains "$(docker logs "$PS" 2>&1)" '"reason": "private-address"'
done

# --- log ---
P2="kit-test-egress-log-$ID"
start_proxy "$P2" log
out=$(client curl -sS -p -x "http://$P2:$PROXY_PORT" -o /dev/null -w '%{http_code} %{size_download}' http://blocked.test:443/blob 2>&1) || true
check "log: неразрешённый хост проходит" contains "$out" "200 204800"
out=$(client curl -sS -p -x "http://$P2:$PROXY_PORT" -o /dev/null http://1.1.1.1:443/ 2>&1) || true
check "log: IP-литерал — 403 (отвергается и в log)" contains "$out" "403"
out=$(client curl -sS -p -x "http://$P2:$PROXY_PORT" -o /dev/null http://blocked.test:80/ 2>&1) || true
check "log: чужой порт (80) — 403 (отвергается и в log)" contains "$out" "403"
stop_proxy "$P2" >/dev/null
logs=$(docker logs "$P2" 2>&1)
check "log: журнал содержит would-deny" contains "$logs" '"event": "would-deny"'
check "log: IP-литерал записан как deny ip-literal" contains "$logs" '"event": "deny", "host": "1.1.1.1"'
check "log: would-deny только для not-allowed" test "$(printf '%s\n' "$logs" | grep '"event": "would-deny"' | grep -vc '"reason": "not-allowed"' || true)" = "0"

# --- порог отправленного ---
P3="kit-test-egress-limit-$ID"
start_proxy "$P3" enforce 1
out=$(client sh -c "head -c 3145728 /dev/zero | curl -sS -p -x http://$P3:$PROXY_PORT --data-binary @- -o /dev/null -w '%{http_code}' http://allowed.test:443/blob" 2>&1) && rc=0 || rc=$?
check "порог 1 МБ: загрузка 3 МБ обрывается" test "$rc" -ne 0
out=$(client curl -sS -p -x "http://$P3:$PROXY_PORT" -o /dev/null http://allowed.test:443/blob 2>&1) || true
check "после превышения новый CONNECT — 403" contains "$out" "403"
code=$(stop_proxy "$P3")
logs=$(docker logs "$P3" 2>&1)
check "журнал: событие over-limit" contains "$logs" '"event": "over-limit"'
check "summary: over_limit true" contains "$logs" '"over_limit": true'
check "код выхода при превышении — 3" test "$code" = "3"

printf '\ndocker_egress: %s passed, %s failed\n' "$PASSES" "$FAILS"
[ "$FAILS" -eq 0 ]
