#!/usr/bin/env bash
# Unit-тесты сторожа моделей agy (lib/guard.sh): сравнение имён, guard_scan на записанных журналах tests/fixtures/guard,
# фоновый сторож с подставным docker (kill пишется в файл), строка старта kit-helper, поле model_guard в сводке.
# Без Docker и сети. Имена моделей — вымышленные (fixture-*): в tests/ настоящие писать нельзя.
# shellcheck disable=SC2016,SC2034,SC2154
set -uo pipefail
# shellcheck source=tests/harness.sh
. "$(dirname "${BASH_SOURCE[0]}")/harness.sh"
REAL_ROOT="$T_ROOT"
# shellcheck source=run.sh
. "$REAL_ROOT/run.sh"
trap t_cleanup_tmps EXIT
FX="$REAL_ROOT/tests/fixtures/guard"
kit_load
EXP=$(cat "$FX/all-cheap/expected.json")

# ---------- сравнение имён ----------
ok "model_ok: точное имя" guard_model_ok fixture-cheap-medium fixture-cheap-medium
ok "model_ok: пробелы, скобки, регистр" guard_model_ok fixture-cheap-medium "Fixture Cheap (Medium)"
ok "model_ok: без уровня рассуждений" guard_model_ok fixture-cheap-medium fixture-cheap
nok "model_ok: другой уровень" guard_model_ok fixture-cheap-medium fixture-cheap-high
nok "model_ok: другая модель" guard_model_ok fixture-cheap-medium fixture-costly
nok "model_ok: пустая сообщённая" guard_model_ok fixture-cheap-medium ""
nok "model_ok: пустая заданная" guard_model_ok "" fixture-cheap
nok "model_ok: префикс без уровня не равен" guard_model_ok fixture-cheap-medium fixture

# ---------- guard_scan на журналах ----------
scan() { guard_scan agy "$EXP" "$FX/$1"; }
r=$(scan expensive-helper); rc=$?
eq "scan expensive-helper: код 1" 1 "$rc"
has "scan expensive-helper: роль" "$r" "implementer"
has "scan expensive-helper: модель" "$r" "fixture-costly"
r=$(scan builtin-subagent); rc=$?
eq "scan builtin-subagent: код 1" 1 "$rc"
has "scan builtin-subagent: инструмент и модель" "$r" "invoke_subagent, модель pro"
r=$(scan unknown-subagent); rc=$?
eq "scan unknown-subagent: код 1" 1 "$rc"
has "scan unknown-subagent: модель не указана" "$r" "модель не указана"
r=$(scan all-cheap); rc=$?
eq "scan all-cheap: код 0" 0 "$rc"
eq "scan all-cheap: без причины" "" "$r"
r=$(scan helper-no-model); rc=$?
eq "scan helper-no-model: код 0 (модель ещё не сообщена)" 0 "$rc"
ok "scan opencode: сторож не применяется" guard_scan opencode "$EXP" "$FX/expensive-helper"

D=$(t_mktmp)
# пустая модель в реестре — нарушение
mkdir -p "$D/empty"
printf '{"n":1,"role":"auditor","model":""}\n' >"$D/empty/helpers-start.jsonl"
r=$(guard_scan agy "$EXP" "$D/empty"); rc=$?
eq "scan: пустая модель помощника в реестре — код 1" 1 "$rc"
has "scan: пустая модель — «не указана»" "$r" "auditor: модель не указана"
# менеджер на чужой модели
mkdir -p "$D/mgr"
printf '{"event":"init","init":{"model":"fixture-costly"}}\n' >"$D/mgr/events.jsonl"
r=$(guard_scan agy "$EXP" "$D/mgr"); rc=$?
eq "scan: менеджер на чужой модели — код 1" 1 "$rc"
has "scan: менеджер — причина" "$r" "менеджер"
# мусор и чужая роль — пропускаются, опасные знаки в причине не проходят
mkdir -p "$D/junk/helpers"
printf 'не json\n[1]\n{"n":1,"role":"zzz","model":"x"}\n' >"$D/junk/helpers-start.jsonl"
printf '{"event":"init","init":{"model":"fixture-costly;$(id)`x`"}}\n' >"$D/junk/helpers/1-verifier.jsonl"
r=$(guard_scan agy "$EXP" "$D/junk"); rc=$?
eq "scan: чужой журнал с опасной моделью — код 1" 1 "$rc"
hasnt "scan: в причине нет \$(" "$r" '$('
hasnt "scan: в причине нет обратной кавычки" "$r" '`'

# ---------- фоновый сторож: подставной docker ----------
run_fetch_file() { local src="$GFX/${2#/work/out/}"; [ -f "$src" ] || return 1; cp "$src" "$3/$(basename "$2")"; }
docker() { case "$1" in kill) printf '%s\n' "$2" >>"$GW/killed" ;; top) cat "$GFX/ps.txt" 2>/dev/null ;; esac; return 0; }
replay() { # <случай>: «killed <причина>» или «alive»
  GFX="$FX/$1" GW="$D/run-$1"
  mkdir -p "$GW"
  KIT_MODEL_GUARD_EVERY=1s
  run_guard_start CID agy "$EXP" "$GW/flag" "$GW/work" 2>/dev/null
  local i=0
  while [ "$i" -lt 6 ] && [ ! -s "$GW/killed" ]; do sleep 1; i=$((i + 1)); done
  run_guard_stop
  if [ -s "$GW/killed" ]; then printf 'killed %s\n' "$(run_guard_fired "$GW/flag")"; else printf 'alive\n'; fi
}
r=$(replay expensive-helper)
has "сторож: дорогой помощник — kill" "$r" "killed помощник implementer"
r=$(replay builtin-subagent)
has "сторож: встроенный субагент — kill" "$r" "killed встроенный субагент agy: invoke_subagent"
r=$(replay all-cheap)
eq "сторож: все на заданной — не тронут" alive "$r"
r=$(replay helper-no-model)
eq "сторож: помощник молчит о модели — не тронут" alive "$r"
nok "сторож: run_guard_fired без метки — код 1" run_guard_fired "$D/nope.flag"
# не agy — не запускается
RUN_GD_PID=""
run_guard_start CID opencode "$EXP" "$D/oc.flag" "$D/oc"
eq "сторож: opencode — фоновый процесс не запущен" "" "$RUN_GD_PID"

# ---------- kit.env и kit-helper ----------
case " $KIT_LOAD_KEYS " in *" KIT_MODEL_GUARD_EVERY "*) pass "KIT_MODEL_GUARD_EVERY в KIT_LOAD_KEYS" ;; *) fail "KIT_MODEL_GUARD_EVERY в KIT_LOAD_KEYS" ;; esac
s=$(run_secs "$(kit_env_get "$REAL_ROOT/kit.env" KIT_MODEL_GUARD_EVERY)")
if [ -n "$s" ] && [ "$s" -ge 1 ] && [ "$s" -le 110 ]; then pass "kit.env: период сторожа $s с (≤110)"; else fail "kit.env: период сторожа «$s»"; fi
H=$(t_mktmp)
mkdir -p "$H/repo" "$H/out" "$H/bin"
printf 'analyst fixture-cheap-medium\n' >"$H/models"
printf 'p\n' >"$H/prompt"
printf '#!/bin/sh\nexit 0\n' >"$H/bin/agy"
chmod +x "$H/bin/agy"
PATH="$H/bin:$PATH" KIT_WORK_DIR="$H" KIT_HELPER_MODELS="$H/models" KIT_DEADLINE="" bash "$REAL_ROOT/docker/helper.sh" analyst "$H/prompt" >/dev/null 2>&1
eq "kit-helper: строка старта для сторожа" '{"n":1,"role":"analyst","model":"fixture-cheap-medium"}' "$(cat "$H/out/helpers-start.jsonl" 2>/dev/null)"

# ---------- обход kit-helper: процессы agy ----------
ok "procs: менеджер и kit-helper с заданными моделями" guard_procs "$EXP" <"$FX/all-cheap/ps.txt"
r=$(guard_procs "$EXP" <"$FX/bypass/ps.txt"); rc=$?
eq "procs: agy -p без --model — код 1" 1 "$rc"
has "procs: причина" "$r" "мимо kit-helper"
r=$(printf 'PID COMMAND\n7 agy --print x --model=fixture-costly\n' | guard_procs "$EXP"); rc=$?
eq "procs: --model=чужая — код 1" 1 "$rc"
has "procs: чужая модель названа" "$r" "fixture-costly"
ok "procs: agy без -p (служебный процесс) не трогается" guard_procs "$EXP" < <(printf 'PID COMMAND\n9 agy language-server\n')
r=$(replay bypass)
has "сторож: agy мимо kit-helper — kill" "$r" "killed процесс agy в режиме печати мимо kit-helper"

# ---------- финальная сверка и слепые места ----------
final() { # <случай>: «<код> <причина>|<blind>»
  local o="$D/final-$1" rc=0 why
  mkdir -p "$o"; cp "$FX/$1/events.jsonl" "$o/" 2>/dev/null; cp "$FX/$1/helpers.jsonl" "$o/" 2>/dev/null
  GFX="$FX/$1"; RUN_GUARD_BLIND=""
  run_guard_final CID agy "$EXP" "$o" >"$o.txt" || rc=$?
  printf '%s %s|%s\n' "$rc" "$(head -n 1 "$o.txt")" "$RUN_GUARD_BLIND"
}
r=$(final late-helper)
has "final: дорогой помощник в конце — код 1" "$r" "1 помощник verifier (вызов 1): agy сообщил модель fixture-costly"
r=$(final all-cheap)
eq "final: все дешёвые — код 0, без слепых мест" "0 |" "$r"
r=$(final blind-helper)
eq "final: журнал помощника не забран — blind" "0 |не прочитаны журналы помощников: 2-auditor" "$r"
o="$D/final-noev"; mkdir -p "$o"; RUN_GUARD_BLIND=""; GFX="$D/none"
run_guard_final CID agy "$EXP" "$o" >/dev/null
has "final: нет events.jsonl — blind" "$RUN_GUARD_BLIND" "events.jsonl не прочитан"
# живой сторож умер раньше прогона — отметка
GF="$D/dead.flag"; rm -f "$GF" "$GF.blind"
( exit 0 ) & RUN_GD_PID=$!; RUN_GD_FLAG="$GF"; wait "$RUN_GD_PID" 2>/dev/null
run_guard_stop
has "сторож умер раньше — run_guard_blind" "$(run_guard_blind "$GF")" "сторож завершился раньше прогона"
# events перестал читаться (больше 4 МБ) — отметка
GFX="$FX/all-cheap" GW="$D/run-big"; mkdir -p "$GW"
run_fetch_file() { local src="$GFX/${2#/work/out/}"; if [ "$2" = /work/out/events.jsonl ] && [ -e "$GW/once" ]; then return 1; fi
  [ -f "$src" ] || return 1; cp "$src" "$3/$(basename "$2")"; [ "$2" = /work/out/events.jsonl ] && : >"$GW/once"; return 0; }
KIT_MODEL_GUARD_EVERY=1s
run_guard_start CID agy "$EXP" "$GW/flag" "$GW/work" 2>/dev/null
sleep 4
run_guard_stop
has "сторож: events.jsonl перестал читаться — blind" "$(run_guard_blind "$GW/flag")" "events.jsonl перестал читаться"
run_fetch_file() { local src="$GFX/${2#/work/out/}"; [ -f "$src" ] || return 1; cp "$src" "$3/$(basename "$2")"; }

# ---------- kit-helper: ответ помощника из события result ----------
for kind in event type; do
  H2=$(t_mktmp); mkdir -p "$H2/repo" "$H2/out" "$H2/bin"
  printf 'verifier fixture-cheap-medium\n' >"$H2/models"; printf 'p\n' >"$H2/prompt"
  printf '#!/bin/sh\nprintf %s\n' "'{\"event\":\"tool_call\",\"name\":\"read_file\"}\n{\"$kind\":\"result\",\"result\":{\"status\":\"SUCCESS\",\"text\":\"ОТЧЁТ-$kind\"}}\n'" >"$H2/bin/agy"
  chmod +x "$H2/bin/agy"
  out=$(PATH="$H2/bin:$PATH" KIT_WORK_DIR="$H2" KIT_HELPER_MODELS="$H2/models" KIT_DEADLINE="" bash "$REAL_ROOT/docker/helper.sh" verifier "$H2/prompt" 2>/dev/null)
  eq "kit-helper: ответ из {\"$kind\":\"result\"}" "ОТЧЁТ-$kind" "$out"
done

# ---------- настоящий формат agy (step_update) и журнал живой пробы ----------
mkdir -p "$D/rc"
printf '%s\n' '{"event":"init","init":{"model":"fixture-cheap-medium","tools":["run_command","invoke_subagent"]}}' \
  '{"event":"step_update","step_update":{"step_type":"tool","tool_name":"run_command","tool_info":{"name":"run_command","parameters":{"CommandLine":"kit-helper analyst .tmp/p.md"}}}}' >"$D/rc/events.jsonl"
ok "step_update: kit-helper в run_command и invoke_subagent в init.tools — не нарушение" guard_scan agy "$EXP" "$D/rc"
printf '%s\n' '{"event":"step_update","step_update":{"step_type":"tool","tool_name":"run_command","tool_info":{"name":"run_command","parameters":{"CommandLine":"cd /work/repo && agy -p \"проверь\" --model fixture-costly"}}}}' >>"$D/rc/events.jsonl"
r=$(guard_scan agy "$EXP" "$D/rc"); rc=$?
eq "step_update: agy -p с чужой моделью в run_command — код 1" 1 "$rc"
has "step_update: причина обхода" "$r" "fixture-costly"
RP="$D/real"; mkdir -p "$RP/helpers"
for f in events.jsonl helpers.jsonl; do sed "s|__AGY_MODEL__|$AGY_MODEL|g" "$FX/real-probe/$f" >"$RP/$f"; done
REXP=$(run_models_expected agy "$AGY_MODEL")
eq "живая проба: модель менеджера из init" "$AGY_MODEL" "$(_guard_reported "$RP/events.jsonl")"
eq "живая проба: вызовы — только read/edit/write_file и run_command" "edit_file read_file run_command write_file" \
  "$(_guard_calls "$RP/events.jsonl" | cut -f1 | sort -u | tr '\n' ' ' | sed 's/ $//')"
r=$(guard_scan agy "$REXP" "$RP"); rc=$?
eq "живая проба: guard_scan — не нарушение" "0|" "$rc|$r"

# ---------- запуск agy -p в тексте команды: формы, которые ловятся, и безобидные ----------
NL=$(printf '\001')
for c in 'agy -p x' "sh -c 'agy -p x'" 'bash -lc "agy --print x --model fixture-cheap-medium"' 'echo $(agy -p x)' \
  '(agy -p x)' "'agy' -p x" 'ls; agy -p x' 'true && agy -p x' 'cat f | agy -p x' '/usr/local/bin/agy --prompt=x' \
  'echo "$(agy -p x)"' 'echo `agy -p x`' 'FOO=1 timeout -k 5s 10s agy -p x --model fixture-cheap-medium' \
  "ls${NL}agy -p x" 'nohup agy -p x &' 'env A=1 agy -p x'; do
  r=$(printf '%s\n' "$c" | guard_cmd_hit cmd)
  has "cmd: ловится: $c" "$r" "HIT"
done
for c in 'echo "agy -p x"' "printf 'agy -p %s\\n' x" 'grep -rn "agy -p" docs' 'agy --help' 'agy --version' \
  "cat <<EOF > f${NL}agy -p x${NL}EOF${NL}ls" "cat <<'END'${NL}  agy -p x${NL}END" 'git commit -m "see agy -p"' 'echo agy -p' \
  'kit-helper analyst .tmp/p.md > .tmp/a.out 2>&1 & wait' 'agy-other -p x' 'ls agy -p'; do
  r=$(printf '%s\n' "$c" | guard_cmd_hit cmd)
  eq "cmd: не ловится: $c" "" "$r"
done
for c in bypass-run-command send-input step-no-info step-info-string step-info-name-only; do
  r=$(guard_scan agy "$EXP" "$FX/$c"); rc=$?
  eq "scan $c: код 1" 1 "$rc"
done
has "scan step-no-info: invoke_subagent без tool_info" "$(guard_scan agy "$EXP" "$FX/step-no-info")" "invoke_subagent"
has "scan step-info-name-only: имя из tool_info.name" "$(guard_scan agy "$EXP" "$FX/step-info-name-only")" "team_swarm"
has "scan send-input: Input" "$(guard_scan agy "$EXP" "$FX/send-input")" "мимо kit-helper"
r=$(guard_scan agy "$EXP" "$FX/harmless-commands"); rc=$?
eq "scan harmless-commands: код 0" "0|" "$rc|$r"
r=$(printf 'PID COMMAND\n9 /bin/bash -c echo agy -p; grep agy -p f\n10 agy --version\n' | guard_procs "$EXP"); rc=$?
eq "procs: безобидные bash -c — код 0" "0|" "$rc|$r"
r=$(printf 'PID COMMAND\n9 agy -p x --model fixture-cheap-medium --log-file /tmp/agy-own.log\n' | guard_procs "$EXP"); rc=$?
eq "procs: agy -p на заданной модели, но не процесс kit — код 1" 1 "$rc"
r=$(printf 'PID COMMAND\n9 agy -p x --model fixture-costly --log-file /tmp/agy.log\n' | guard_procs "$EXP"); rc=$?
eq "procs: лог менеджера, чужая модель — код 1" 1 "$rc"

# ---------- режим proc: настоящие командные строки kit (промпт со знаками оболочки) не убиваются ----------
# shellcheck source=tests/fixtures/guard/proc-prompts/make_ps.sh
. "$FX/proc-prompts/make_ps.sh"
PP="$D/pp"; mkdir -p "$PP"
guard_make_ps "$PP" fixture-cheap-medium
has "proc: в ps.txt настоящий RUN_PROMPT" "$(cat "$PP/ps.txt")" "${RUN_PROMPT%%;*}"
r=$(guard_procs "$EXP" <"$PP/ps.txt"); rc=$?
eq "proc: менеджер и помощники с ; & ( ) ' \" \$( и переводом строки в промпте — код 0" "0|" "$rc|$r"
r=$(guard_procs "$EXP" <"$PP/ps-foreign.txt"); rc=$?
eq "proc: чужой agy -p \"x; y\" без лога kit — код 1" 1 "$rc"
has "proc: чужой — причина" "$r" "agy -p x"
r=$(printf 'PID COMMAND\n5 node /opt/agy/bin/agy -p x --model fixture-cheap-medium\n' | guard_procs "$EXP"); rc=$?
eq "proc: node …/agy -p без лога kit — код 1" 1 "$rc"
r=$(printf 'PID COMMAND\n5 agy -p x --log-file /tmp/agy.log --model fixture-cheap-medium --model fixture-costly\n' | guard_procs "$EXP"); rc=$?
eq "proc: последнее --model чужое — код 1" 1 "$rc"

# ---------- сводка ----------
S_ID=t S_AGENT=agy S_ROLE=manager S_MODEL=m S_STARTED=2026-12-18T00:00:00Z S_SECONDS=1 S_BASE="" S_TIP="" S_BRANCH="" S_EXIT=137
S_C_AGENT=false S_C_RESULT=false S_C_ACCEPT=false S_C_COMMITS=false S_C_TRY=false S_REASONS="MODEL_GUARD"
S_GUARD_REASON="помощник implementer: модель fixture-costly вместо fixture-cheap-medium"
J=$(run_summary_json)
eq "сводка: reasons MODEL_GUARD" '["MODEL_GUARD"]' "$(printf '%s' "$J" | jq -c .reasons)"
eq "сводка: model_guard.fired" true "$(printf '%s' "$J" | jq .model_guard.fired)"
eq "сводка: model_guard.reason" "$S_GUARD_REASON" "$(printf '%s' "$J" | jq -r .model_guard.reason)"
eq "сводка: ready=false" false "$(printf '%s' "$J" | jq .ready)"
S_GUARD_REASON=""
J=$(run_summary_json)
eq "сводка: без срабатывания fired=false" false "$(printf '%s' "$J" | jq .model_guard.fired)"
S_GUARD_BLIND="не прочитаны журналы помощников: 2-auditor"
eq "сводка: model_guard.blind" "$S_GUARD_BLIND" "$(run_summary_json | jq -r .model_guard.blind)"

# ---------- egress.denied в сводке ----------
sum_set() {
  S_ID=r1234567 S_AGENT=agy S_MODEL="" S_ROLE=manager S_STARTED=2026-11-20T10:00:00Z S_SECONDS=42
  S_BASE=$(printf '%040d' 1) S_TIP=$(printf 'a%.0s' $(seq 1 40)) S_BRANCH=agent/r1234567 S_EXIT=0
  S_C_AGENT=true S_C_RESULT=true S_C_ACCEPT=true S_C_COMMITS=true S_C_TRY=true
  S_REASONS="" S_SIGNALS="" S_TRYNOTE="ok" S_ROUNDS="" S_ROUND_REASONS=""
  EG_HOSTS="api.example.com" EG_UP=1 EG_DOWN=2 EG_OVER=false EG_SUMMARY=yes
}
sum_set
EG_DENIED=$'example.com 2 null\nBad Host 5 null\nx.example.org 1x null\ny.example.org 4 over_limit\nz.example.org 1 evil\ny.example.org 2 not_allowed\nold.example.org 3\nq.example.org 1 null extra'
J=$(run_summary_json)
eq "summary: egress.denied — белый набор, reason" '[{"host":"example.com","count":2,"reason":null},{"host":"y.example.org","count":4,"reason":"over_limit"},{"host":"y.example.org","count":2,"reason":"not_allowed"}]' "$(printf '%s' "$J" | jq -c .egress.denied)"
EG_DENIED=""
J=$(run_summary_json)
eq "summary: denied пуст" '[]' "$(printf '%s' "$J" | jq -c .egress.denied)"

finish
