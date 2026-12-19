#!/usr/bin/env bash
# Unit-тесты ./run.sh probe («привет»): разбор аргументов, отказ по модели до docker, probe_default_model,
# запуск без роли менеджера/помощников, разбор ответа из events.jsonl, probe_answer_ok, запись probes.jsonl,
# отчёт, probe_all, разбор /usage, egress_digest, probe_quota_snapshot, check_live_plan.
# Без Docker и без живых агентов. Имена моделей — вымышленные (fixture-model-N) или из kit.env.
# shellcheck disable=SC2016,SC2030,SC2031,SC2181,SC2015,SC2034,SC2154,SC2317
set -uo pipefail
# shellcheck source=tests/harness.sh
. "$(dirname "${BASH_SOURCE[0]}")/harness.sh"
REAL_ROOT="$T_ROOT"
# shellcheck source=run.sh
. "$REAL_ROOT/run.sh"
trap t_cleanup_tmps EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export KIT_IMAGE_TAG=newtag1
FX="$REAL_ROOT/tests/fixtures/probe"
BAD="fixture-model-9"

kit_load
first_word() { printf '%s' "$1" | cut -d' ' -f1; }
A_OK=$(first_word "$AGY_MODELS")
C_OK=$(first_word "$OPENCODE_MODELS")
new_state() { KIT_STATE=$(t_mktmp)/state; export KIT_STATE; }
count_tmp() { find "$REAL_ROOT/.tmp" -maxdepth 1 -name 'probe-*' 2>/dev/null | wc -l | tr -d ' '; }

# ---------- probe_parse ----------
( probe_parse agy && [ "$PB_MODE" = one ] && [ "$PB_AGENT" = agy ] && [ -z "$PB_MODEL" ] ) 2>/dev/null; eq "parse: агент без модели" 0 $?
( probe_parse opencode --model "$C_OK" && [ "$PB_MODEL" = "$C_OK" ] ) 2>/dev/null; eq "parse: --model" 0 $?
( probe_parse --model "$C_OK" opencode && [ "$PB_AGENT" = opencode ] ) 2>/dev/null; eq "parse: --model до агента" 0 $?
( probe_parse --all && [ "$PB_MODE" = all ] ) 2>/dev/null; eq "parse: --all" 0 $?
( probe_parse --report && [ "$PB_MODE" = report ] ) 2>/dev/null; eq "parse: --report" 0 $?
for args in "" "zzz" "agy opencode" "--all agy" "--report agy" "--all --report" "agy --model" "agy --model -x" "agy --model a;b" "agy --bogus" "--all --model $A_OK" "--report --model $A_OK"; do
  # shellcheck disable=SC2086
  ( probe_parse $args ) >/dev/null 2>&1
  [ $? -ne 0 ] && pass "parse: отказ «${args}»" || fail "parse: отказ «${args}»"
done

# ---------- отказ по модели: до docker и без временных файлов ----------
FB=$(t_mktmp)
cat >"$FB/docker" <<EOF2
#!/bin/sh
echo called >>"$FB/marker"
exit 1
EOF2
chmod +x "$FB/docker"
new_state
before=$(count_tmp)
for args in "agy --model $BAD" "opencode --model $A_OK" "--all --model $A_OK" "--report --model $A_OK"; do
  # shellcheck disable=SC2086
  out=$( (PATH="$FB:$PATH"; cmd_probe $args) 2>&1 )
  rc=$?
  [ "$rc" -ne 0 ] && pass "cmd_probe: отказ «${args}»" || fail "cmd_probe: отказ «${args}»"
done
out=$( (PATH="$FB:$PATH"; cmd_probe agy --model "$BAD") 2>&1 )
has "cmd_probe: причина — список модели" "$out" "не разрешена для агента agy"
has "cmd_probe: подсказка — ключ kit.env" "$out" "AGY_MODELS"
[ ! -e "$FB/marker" ] && pass "cmd_probe: docker не вызывался" || fail "cmd_probe: docker не вызывался"
eq "cmd_probe: временных файлов нет" "$before" "$(count_tmp)"
[ ! -e "$KIT_STATE/probes.jsonl" ] && pass "cmd_probe: probes.jsonl не создан" || fail "cmd_probe: probes.jsonl не создан"
rm -f "$FB/marker"

# ---------- probe_default_model ----------
eq "default_model: agy — AGY_PROBE_MODEL" "$AGY_PROBE_MODEL" "$(probe_default_model agy)"
eq "default_model: opencode — OPENCODE_MODEL" "$OPENCODE_MODEL" "$(probe_default_model opencode)"
( AGY_PROBE_MODEL=""; eq "default_model: agy при пустом AGY_PROBE_MODEL — AGY_MODEL" "$AGY_MODEL" "$(probe_default_model agy)" )

# ---------- /usage ----------
q=$(probe_quota_parse "$FX/usage-agy.jsonl")
eq "usage: окна и вложенность" '[{"window":"5h","remaining_fraction":0.8},{"window":"weekly","remaining_fraction":0.55},{"window":"fixture-model-2","remaining_fraction":0.3}]' "$q"
eq "usage: мусор — null" null "$(probe_quota_parse "$FX/usage-junk.txt")"
eq "usage: нет файла — null" null "$(probe_quota_parse "$FX/nonexistent")"
printf '{"remaining_fraction":0.5}\n' >"$T_BASE/u1.json"
eq "usage: объект без имени — «?»" '[{"window":"?","remaining_fraction":0.5}]' "$(probe_quota_parse "$T_BASE/u1.json")"
printf '{"a b;c":{"remaining_fraction":0.25},"w":{"window":"x;y$z","remaining_fraction":0}}\n' >"$T_BASE/u2.json"
eq "usage: имя окна — белый набор" '[{"window":"a b?c","remaining_fraction":0.25},{"window":"x?y?z","remaining_fraction":0}]' "$(probe_quota_parse "$T_BASE/u2.json")"

# ---------- egress denied ----------
EGL="$T_BASE/eg.log"
cat >"$EGL" <<'EOF2'
{"event": "deny", "host": "example.com", "port": 443, "reason": "x"}
{"event": "deny", "host": "example.com", "port": 443, "reason": "x"}
{"event": "deny", "host": "a.example.org", "port": 80}
{"event": "deny", "host": "Bad Host", "port": 80}
{"event": "deny", "reason": "method", "request": "CONNECT secret.example/x"}
{"event": "would-deny", "host": "w.example.org"}
{"event": "allow", "host": "api.example.com", "port": 443}
не json
EOF2
egress_digest "$EGL"
eq "egress: denied по хосту, по порядку хоста" "a.example.org 1 null
example.com 2 null" "$EG_DENIED"
eq "egress: hosts не содержит отказанных" "api.example.com" "$EG_HOSTS"
egress_digest "$T_BASE/nonexistent"
eq "egress: нет журнала — denied пусто" "" "$EG_DENIED"
egress_acc_reset
egress_digest "$EGL"; egress_acc_add
printf '{"event": "deny", "host": "example.com"}\n{"event": "deny", "host": "z.example.net"}\n' >"$T_BASE/eg2.log"
egress_digest "$T_BASE/eg2.log"; egress_acc_add
egress_acc_apply
eq "egress: denied суммируется по кругам" "a.example.org 1 null
example.com 3 null
z.example.net 1 null" "$EG_DENIED"
printf '%s\n' \
  '{"event": "deny", "host": "g.example.com", "port": 443, "reason": "not-allowed", "cause": "not_allowed"}' \
  '{"event": "deny", "host": "g.example.com", "port": 443, "reason": "over-limit", "cause": "over_limit"}' \
  '{"event": "deny", "host": "g.example.com", "port": 443, "reason": "over-limit", "cause": "over_limit"}' \
  '{"event": "deny", "host": "old.example.com", "port": 443, "reason": "x"}' \
  '{"event": "deny", "host": "odd.example.com", "port": 443, "cause": "weird"}' \
  '{"event": "deny", "host": "odd2.example.com", "port": 443, "cause": 5}' >"$T_BASE/eg3.log"
egress_digest "$T_BASE/eg3.log"
eq "egress: denied с причиной — два элемента на один хост, старые и чужие — null" "g.example.com 1 not_allowed
g.example.com 2 over_limit
odd.example.com 1 null
odd2.example.com 1 null
old.example.com 1 null" "$EG_DENIED"
egress_acc_reset
egress_digest "$T_BASE/eg3.log"; egress_acc_add
printf '{"event": "deny", "host": "g.example.com", "cause": "over_limit"}\n{"event": "deny", "host": "g.example.com", "cause": "not_allowed"}\n' >"$T_BASE/eg4.log"
egress_digest "$T_BASE/eg4.log"; egress_acc_add
egress_acc_apply
eq "egress: denied по кругам суммируется по паре хост+причина" "g.example.com 2 not_allowed
g.example.com 3 over_limit
odd.example.com 1 null
odd2.example.com 1 null
old.example.com 1 null" "$EG_DENIED"

# ---------- probe_answer_from_events и probe_answer_ok ----------
EVD=$(t_mktmp)
cat >"$EVD/agy-ok.jsonl" <<'EOF2'
{"event":"result","result":{"status":"SUCCESS","response":"ok","model":"fixture-model-1"}}
EOF2
cat >"$EVD/agy-bad.jsonl" <<'EOF2'
{"event":"result","result":{"status":"SUCCESS","response":"token invalid\x01","model":"fixture-model-1"}}
EOF2
cat >"$EVD/oc-ok.jsonl" <<'EOF2'
{"type":"text","part":{"type":"text","text":"OK."}}
{"type":"step_finish","part":{"type":"step-finish","reason":"stop"}}
EOF2
cat >"$EVD/oc-bad.jsonl" <<'EOF2'
{"type":"text","part":{"type":"text","text":"token invalid"}}
{"type":"step_finish","part":{"type":"step-finish","reason":"stop"}}
EOF2
eq "answer agy: ok" "ok" "$(probe_answer_from_events agy "$EVD/agy-ok.jsonl")"
eq "answer opencode: OK." "OK." "$(probe_answer_from_events opencode "$EVD/oc-ok.jsonl")"
eq "answer: нет файла — пусто" "" "$(probe_answer_from_events agy "$EVD/nonexistent")"

probe_answer_ok "ok"; eq "answer_ok: ok — 0" 0 $?
probe_answer_ok "OK."; eq "answer_ok: OK. — 0" 0 $?
probe_answer_ok "Да, ok!"; eq "answer_ok: Да, ok! — 0" 0 $?
nok "answer_ok: token invalid — != 0" probe_answer_ok "token invalid"
nok "answer_ok: not_ok — != 0" probe_answer_ok "not_ok"
nok "answer_ok: пусто — != 0" probe_answer_ok ""

# ---------- _probe_model_from_events ----------
eq "model_from_events: agy-init.jsonl" "fixture-model-1" "$(_probe_model_from_events agy "$REAL_ROOT/tests/fixtures/events/agy-init.jsonl")"
jq -n -c --arg m "bad;model"$'\x1b\xe2\x80\xae'"name/1:2_3-4" '{event:"init",init:{model:$m}}' >"$EVD/agy-dirty-model.jsonl"
eq "model_from_events: белый набор на грязном init.model" "badmodelname/1:2_3-4" "$(_probe_model_from_events agy "$EVD/agy-dirty-model.jsonl")"
LONG_M=$(printf 'm%.0s' $(seq 1 120))
printf '{"event":"init","init":{"model":"%s"}}\n' "$LONG_M" >"$EVD/agy-long-model.jsonl"
M_LONG_OUT=$(_probe_model_from_events agy "$EVD/agy-long-model.jsonl")
eq "model_from_events: обрезка до 100 символов" 100 "${#M_LONG_OUT}"
eq "model_from_events: без события init — пусто" "" "$(_probe_model_from_events agy "$EVD/agy-ok.jsonl")"
eq "model_from_events: нет файла — пусто" "" "$(_probe_model_from_events agy "$EVD/nonexistent")"

# ---------- probe_hello_exec: без роли менеджера, без помощников, AGY_PROBE_MODEL, 1m ----------
new_state
mkdir -p "$(dirname "$(agent_login_host_path agy)")"
printf '{"t":"fixture"}' >"$(agent_login_host_path agy)"
chmod 600 "$(agent_login_host_path agy)"

PB_TMP=$(t_mktmp)
CAPTURED_WORDS=""
CAPTURED_TIMEOUT=""
run_round_launch() {
  CAPTURED_WORDS=" ${RUN_WORDS[*]} "
  # срок в kit-entry — 4-й аргумент RUN_WORDS
  CAPTURED_TIMEOUT="${RUN_WORDS[3]}"
  return 1
}
probe_hello_exec agy "$AGY_PROBE_MODEL" "rprobe1" >/dev/null 2>&1 || true
hasnt "hello_exec: нет --agent manager" "$CAPTURED_WORDS" " --agent manager "
hasnt "hello_exec: нет --agent" "$CAPTURED_WORDS" " --agent "
has "hello_exec: модель AGY_PROBE_MODEL" "$CAPTURED_WORDS" " --model $AGY_PROBE_MODEL "
eq "hello_exec: срок 1m" "1m" "$CAPTURED_TIMEOUT"
rm -rf "$PB_TMP"; PB_TMP=""

# ---------- probe_hello_exec: ветки решения (TIMEOUT, AGENT_FAIL, BAD_ANSWER, ok) ----------
PB_TMP=$(t_mktmp)
MOCK_DOCKER_RC=0
MOCK_WD_FIRED=0
MOCK_EVENTS_SRC=""
run_round_launch() { RUN_CID="cid-$1"; return 0; }
run_watchdog_start() { if [ "${MOCK_WD_FIRED:-0}" -eq 1 ]; then : >"$3"; fi; }
run_watchdog_stop() { return 0; }
net_down() { return 0; }
run_fetch_file() {
  if [ -n "${MOCK_EVENTS_SRC:-}" ] && [ -f "$MOCK_EVENTS_SRC" ]; then
    cp "$MOCK_EVENTS_SRC" "$3/events.jsonl"
    return 0
  fi
  return 1
}
docker() {
  case "${1:-}" in
    start) return "${MOCK_DOCKER_RC:-0}" ;;
    rm) return 0 ;;
  esac
}

cat >"$EVD/agy-init-ok.jsonl" <<'EOF2'
{"event":"init","init":{"model":"fixture-model-init"}}
{"event":"result","result":{"status":"SUCCESS","response":"ok"}}
EOF2
cat >"$EVD/agy-fail-event.jsonl" <<'EOF2'
{"event":"result","result":{"status":"ERROR","response":"ok"}}
EOF2
cat >"$EVD/agy-bad-ans.jsonl" <<'EOF2'
{"event":"result","result":{"status":"SUCCESS","response":"token invalid","model":"fixture-model-1"}}
EOF2

MOCK_DOCKER_RC=124; MOCK_WD_FIRED=0; MOCK_EVENTS_SRC="$EVD/agy-init-ok.jsonl"
probe_hello_exec agy "$AGY_PROBE_MODEL" "rpb1" >/dev/null 2>&1; rc=$?
eq "hello_exec TIMEOUT rc=124: код 0" 0 "$rc"
eq "hello_exec TIMEOUT rc=124: passed=false" false "$PH_PASSED"
eq "hello_exec TIMEOUT rc=124: reason=TIMEOUT" "TIMEOUT" "$PH_REASON"

MOCK_DOCKER_RC=0; MOCK_WD_FIRED=1; MOCK_EVENTS_SRC="$EVD/agy-init-ok.jsonl"
probe_hello_exec agy "$AGY_PROBE_MODEL" "rpb2" >/dev/null 2>&1; rc=$?
eq "hello_exec TIMEOUT watchdog: passed=false" false "$PH_PASSED"
eq "hello_exec TIMEOUT watchdog: reason=TIMEOUT" "TIMEOUT" "$PH_REASON"

MOCK_DOCKER_RC=2; MOCK_WD_FIRED=0; MOCK_EVENTS_SRC="$EVD/agy-init-ok.jsonl"
probe_hello_exec agy "$AGY_PROBE_MODEL" "rpb3" >/dev/null 2>&1; rc=$?
eq "hello_exec AGENT_FAIL rc!=0: passed=false" false "$PH_PASSED"
eq "hello_exec AGENT_FAIL rc!=0: reason=AGENT_FAIL" "AGENT_FAIL" "$PH_REASON"

MOCK_DOCKER_RC=0; MOCK_WD_FIRED=0; MOCK_EVENTS_SRC=""
probe_hello_exec agy "$AGY_PROBE_MODEL" "rpb4" >/dev/null 2>&1; rc=$?
eq "hello_exec AGENT_FAIL нет events.jsonl: passed=false" false "$PH_PASSED"
eq "hello_exec AGENT_FAIL нет events.jsonl: reason=AGENT_FAIL" "AGENT_FAIL" "$PH_REASON"

MOCK_DOCKER_RC=0; MOCK_WD_FIRED=0; MOCK_EVENTS_SRC="$EVD/agy-fail-event.jsonl"
probe_hello_exec agy "$AGY_PROBE_MODEL" "rpb5" >/dev/null 2>&1; rc=$?
eq "hello_exec AGENT_FAIL плохие события: passed=false" false "$PH_PASSED"
eq "hello_exec AGENT_FAIL плохие события: reason=AGENT_FAIL" "AGENT_FAIL" "$PH_REASON"

MOCK_DOCKER_RC=0; MOCK_WD_FIRED=0; MOCK_EVENTS_SRC="$EVD/agy-bad-ans.jsonl"
probe_hello_exec agy "$AGY_PROBE_MODEL" "rpb6" >/dev/null 2>&1; rc=$?
eq "hello_exec BAD_ANSWER: passed=false" false "$PH_PASSED"
eq "hello_exec BAD_ANSWER: reason=BAD_ANSWER" "BAD_ANSWER" "$PH_REASON"

MOCK_DOCKER_RC=0; MOCK_WD_FIRED=0; MOCK_EVENTS_SRC="$EVD/agy-init-ok.jsonl"
probe_hello_exec agy "$AGY_PROBE_MODEL" "rpb7" >/dev/null 2>&1; rc=$?
eq "hello_exec ok: код 0" 0 "$rc"
eq "hello_exec ok: passed=true" true "$PH_PASSED"
eq "hello_exec ok: reason пусто" "" "$PH_REASON"
eq "hello_exec ok: answer=ok" "ok" "$PH_ANSWER"
eq "hello_exec ok: model_reported из init" "fixture-model-init" "$PH_MODEL_REPORTED"

unset -f docker
rm -rf "$PB_TMP"; PB_TMP=""

# ---------- check_live_plan: пустая роль, AGY_PROBE_MODEL, 1m ----------
BASE0=$(printf '%040d' 0)
check_live_plan agy rlive1 "" "$BASE0"
CW=" ${RUN_WORDS[*]} "
hasnt "check_live_plan: нет --agent" "$CW" " --agent "
has "check_live_plan: модель AGY_PROBE_MODEL" "$CW" " --model $AGY_PROBE_MODEL "
eq "check_live_plan: срок 1m" "1m" "${RUN_WORDS[3]}"

# ---------- probe_one: запись в probes.jsonl, права 600, строка для чтения ----------
probe_images_ok() { return 0; }
HELLO_RC=0
HELLO_PASSED=true
HELLO_ANSWER="ok"
HELLO_SECONDS=3
HELLO_REASON=""
HELLO_REP_MODEL="fixture-model-1"
probe_hello_exec() {
  PH_PASSED="$HELLO_PASSED"
  PH_ANSWER="$HELLO_ANSWER"
  PH_SECONDS="$HELLO_SECONDS"
  PH_REASON="$HELLO_REASON"
  PH_MODEL_REPORTED="$HELLO_REP_MODEL"
  return "$HELLO_RC"
}

new_state
nb=$(count_tmp)
out=$(probe_one agy "$AGY_PROBE_MODEL" 2>"$T_BASE/err"); rc=$?
eq "probe_one: ok — код 0" 0 "$rc"
printf '%s' "$out" | jq -e . >/dev/null 2>&1; eq "probe_one: stdout — одна строка JSON" 0 $?
eq "probe_one: agent" agy "$(printf '%s' "$out" | jq -r .agent)"
eq "probe_one: model" "$AGY_PROBE_MODEL" "$(printf '%s' "$out" | jq -r .model)"
eq "probe_one: model_reported" "fixture-model-1" "$(printf '%s' "$out" | jq -r .model_reported)"
eq "probe_one: passed" true "$(printf '%s' "$out" | jq -r .passed)"
eq "probe_one: answer" "ok" "$(printf '%s' "$out" | jq -r .answer)"
eq "probe_one: seconds" 3 "$(printf '%s' "$out" | jq -r .seconds)"
eq "probe_one: reason" null "$(printf '%s' "$out" | jq -c .reason)"
err=$(cat "$T_BASE/err")
has "probe_one: строка для чтения — ok" "$err" "agy $AGY_PROBE_MODEL: ok, 3 с, ok"
F="$KIT_STATE/probes.jsonl"
eq "probes.jsonl: права 600" 600 "$(file_mode "$F")"
eq "probes.jsonl: одна строка" 1 "$(wc -l <"$F" | tr -d ' ')"
eq "probes.jsonl: совпадает со stdout" "$out" "$(cat "$F")"
eq "probe_one: временная папка убрана" "$nb" "$(count_tmp)"

# ответ без ok -> код != 0, но запись в probes.jsonl с passed: false
HELLO_PASSED=false
HELLO_ANSWER="token invalid"
HELLO_SECONDS=5
HELLO_REASON="BAD_ANSWER"
out2=$(probe_one agy "$AGY_PROBE_MODEL" 2>"$T_BASE/err2"); rc=$?
[ "$rc" -ne 0 ] && pass "probe_one: без ok — код != 0" || fail "probe_one: без ok — код != 0"
eq "probe_one: без ok — passed false" false "$(printf '%s' "$out2" | jq -r .passed)"
eq "probe_one: без ok — reason" "BAD_ANSWER" "$(printf '%s' "$out2" | jq -r .reason)"
eq "probes.jsonl: дозапись при ошибке ответа" 2 "$(wc -l <"$F" | tr -d ' ')"
has "probe_one: строка для чтения — нет" "$(cat "$T_BASE/err2")" "agy $AGY_PROBE_MODEL: token invalid, 5 с, нет"

# инфраструктурный сбой до запуска -> код 1, записи нет
HELLO_RC=1
probe_one agy "$AGY_PROBE_MODEL" >/dev/null 2>&1; rc=$?
eq "probe_one: сбой до запуска — код 1" 1 "$rc"
eq "probes.jsonl: при сбое до запуска записи нет" 2 "$(wc -l <"$F" | tr -d ' ')"
HELLO_RC=0

# ---------- probe_hello_record: белый набор ----------
DIRTY_ESC=$'\x1b'
DIRTY_BIDI=$'\xe2\x80\xae'
R_DIRTY=$(probe_hello_record agy "fixture-model-1" true "ok${DIRTY_ESC}${DIRTY_BIDI};end" 4 "BAD${DIRTY_ESC}${DIRTY_BIDI};x_1" "mod${DIRTY_ESC}${DIRTY_BIDI};_1")
eq "hello_record: answer — ESC и bidi заменены на ?, ; сохранён" "ok??;end" "$(printf '%s' "$R_DIRTY" | jq -r .answer)"
eq "hello_record: model_reported — белый набор" "mod_1" "$(printf '%s' "$R_DIRTY" | jq -r .model_reported)"
eq "hello_record: reason — белый набор" "BAD_1" "$(printf '%s' "$R_DIRTY" | jq -r .reason)"

R_NULL=$(probe_hello_record agy "fixture-model-1" false "${DIRTY_ESC};${DIRTY_BIDI}" 1 "${DIRTY_ESC};${DIRTY_BIDI}abc" "${DIRTY_ESC};${DIRTY_BIDI}")
eq "hello_record: model_reported — null при полном отсеве" "null" "$(printf '%s' "$R_NULL" | jq -c .model_reported)"
eq "hello_record: reason — null при полном отсеве" "null" "$(printf '%s' "$R_NULL" | jq -c .reason)"

LONG_ANS=$(printf 'a%.0s' $(seq 1 220))
LONG_REP=$(printf 'm%.0s' $(seq 1 120))
LONG_RSN=$(printf 'R%.0s' $(seq 1 80))
R_LONG=$(probe_hello_record agy "fixture-model-1" false "$LONG_ANS" 1 "$LONG_RSN" "$LONG_REP")
V_ANS=$(printf '%s' "$R_LONG" | jq -r .answer)
V_REP=$(printf '%s' "$R_LONG" | jq -r .model_reported)
V_RSN=$(printf '%s' "$R_LONG" | jq -r .reason)
eq "hello_record: answer обрезан до 200" 200 "${#V_ANS}"
eq "hello_record: model_reported обрезан до 100" 100 "${#V_REP}"
eq "hello_record: reason обрезан до 60" 60 "${#V_RSN}"

# ---------- probe_report ----------
new_state
out=$(probe_report); rc=$?
eq "report: нет файла — код 0" 0 $rc
eq "report: нет файла — текст" "проб нет" "$out"
mkdir -p "$KIT_STATE"; : >"$KIT_STATE/probes.jsonl"
eq "report: пустой файл" "проб нет" "$(probe_report)"
{
  jq -n -c '{ts:"2026-11-20T10:00:00Z",agent:"agy",model:"fixture-model-1",image_tag:"old1",passed:false,seconds:10,answer:"нет"}'
  printf 'битая строка {\n'
  jq -n -c '{ts:"2026-11-20T10:01:00Z",agent:"opencode",model:"fixture-model-2",image_tag:"old1",passed:true,seconds:4,answer:"ok"}'
  jq -n -c '{ts:"2026-11-20T10:02:00Z",agent:"agy",model:"fixture-model-1",image_tag:"new2",passed:true,seconds:2,answer:"ok"}'
} >"$KIT_STATE/probes.jsonl"
rep=$(probe_report)
eq "report: заголовок + две комбинации" 3 "$(printf '%s\n' "$rep" | wc -l | tr -d ' ')"
agyrow=$(printf '%s\n' "$rep" | grep 'fixture-model-1')
has "report: последняя запись комбинации" "$agyrow" "new2"
has "report: колонка ответ" "$agyrow" "ok"
has "report: заголовок — ответ" "$rep" "ответ"

# ---------- probe_all ----------
mkfile() {
  local f
  f=$(agent_login_host_path "$1")
  mkdir -p "$(dirname "$f")"
  printf '{"t":"fixture"}' >"$f"
  chmod 600 "$f"
}
new_state
nok "probe_all: нет входов — код != 0" probe_all

new_state; mkfile agy
HELLO_PASSED=true; HELLO_ANSWER="ok"; HELLO_SECONDS=2; HELLO_REASON=""
out=$(probe_all 2>/dev/null); rc=$?
eq "probe_all: agy ok — код 0" 0 "$rc"
has "probe_all: opencode пропущен" "$out" "opencode: нет входа (пропущен)"
eq "probe_all: одна запись в probes.jsonl" 1 "$(wc -l <"$KIT_STATE/probes.jsonl" | tr -d ' ')"

new_state; mkfile agy; mkfile opencode
HELLO_PASSED=false; HELLO_ANSWER="bad"; HELLO_REASON="BAD_ANSWER"
probe_all >/dev/null 2>&1; rc=$?
[ "$rc" -ne 0 ] && pass "probe_all: ошибка ответа — код != 0" || fail "probe_all: ошибка ответа — код != 0"

# ---------- usage ----------
u=$(usage)
has "usage: probe <агент>" "$u" "./run.sh probe <агент> [--model <имя>]"
has "usage: probe --all" "$u" "./run.sh probe --all"
has "usage: probe --report" "$u" "./run.sh probe --report"
has "usage: bench <агент>" "$u" "./run.sh bench <агент> --model <имя>"
has "usage: bench --all" "$u" "./run.sh bench --all"
has "usage: bench --report" "$u" "./run.sh bench --report"

# ---------- probe_quota_snapshot (задача 084): снимок квоты вокруг run ----------
SNAPD=$(t_mktmp)
printf 'bundle\n' >"$SNAPD/base.bundle"
SHA_S=0000000000000000000000000000000000000000
probe_quota_fetch() { printf 'вызван\n' >>"$SNAPD/fetch.calls"; }
eq "snapshot: opencode — null без пробы" null "$(probe_quota_snapshot opencode rxqa "$SNAPD/base.bundle" "$SHA_S")"
eq "snapshot: opencode — null без пробы" null "$(probe_quota_snapshot opencode rxqa "$SNAPD/base.bundle" "$SHA_S")"
eq "snapshot: не agy — probe_quota_fetch не вызывался" no "$([ -e "$SNAPD/fetch.calls" ] && echo yes || echo no)"
nsq=$(find "$REAL_ROOT/.tmp" -maxdepth 1 -name 'quota.*' 2>/dev/null | wc -l | tr -d ' ')
probe_quota_fetch() { # <агент> <id>: видит базу пробы и среду
  printf '%s|%s|%s|%s|%s\n' "$1" "$2" "${PB_BASE:-}" "$(cat "$PB_TMP/base.bundle" 2>/dev/null)" "${KIT_EGRESS_ROUND_MB-unset}" >"$SNAPD/args"
  printf '[{"window":"5h","remaining_fraction":0.85,"extra":"x"},{"window":"b;c","remaining_fraction":2}]\n'
}
KIT_EGRESS_ROUND_MB=7
PB_BEFORE="${PB_TMP:-}|${PB_BASE:-}"
eq "snapshot: agy — массив окон, лишнее и вне 0..1 отброшено" '[{"window":"5h","remaining_fraction":0.85}]' "$(probe_quota_snapshot agy rxqa "$SNAPD/base.bundle" "$SHA_S")"
eq "snapshot: агент, id, база и копия bundle переданы пробе, KIT_EGRESS_ROUND_MB сброшен" "agy|rxqa|$SHA_S|bundle|unset" "$(cat "$SNAPD/args")"
eq "snapshot: глобал KIT_EGRESS_ROUND_MB в вызывающем цел" 7 "$KIT_EGRESS_ROUND_MB"
unset KIT_EGRESS_ROUND_MB
eq "snapshot: глобалы PB_TMP и PB_BASE вызывающего не тронуты" "$PB_BEFORE" "${PB_TMP:-}|${PB_BASE:-}"
eq "snapshot: временная папка убрана" "$nsq" "$(find "$REAL_ROOT/.tmp" -maxdepth 1 -name 'quota.*' 2>/dev/null | wc -l | tr -d ' ')"
probe_quota_fetch() { printf 'null\n'; }
eq "snapshot: проба вернула null — null" null "$(probe_quota_snapshot agy rxqa "$SNAPD/base.bundle" "$SHA_S")"
probe_quota_fetch() { printf 'мусор\n'; }
eq "snapshot: проба вернула мусор — null" null "$(probe_quota_snapshot agy rxqa "$SNAPD/base.bundle" "$SHA_S")"
probe_quota_fetch() { return 3; }
eq "snapshot: проба упала — null" null "$(probe_quota_snapshot agy rxqa "$SNAPD/base.bundle" "$SHA_S")"
probe_quota_fetch() { printf '[{"window":"5h","remaining_fraction":0.5}]\n'; }
eq "snapshot: нет bundle — null" null "$(probe_quota_snapshot agy rxqa "$SNAPD/нет.bundle" "$SHA_S")"
probe_quota_snapshot agy rxqa "$SNAPD/base.bundle" "$SHA_S" >/dev/null; eq "snapshot: код 0" 0 $?

finish
