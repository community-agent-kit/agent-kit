#!/usr/bin/env bash
# Unit-тесты выбора модели на прогон и расхода: --model, списки *_MODELS, kit_model_allowed, формат модели в командах
# агентов, check, конфиг opencode без whitelist, разбор расхода из образцов (tests/fixtures/events) и поля usage в сводке.
# Без Docker (docker подставной), без сети. Имена моделей из шаблонов check_model_names берутся из kit.env
# (kit_env_get) или вымышлены (fixture-model-N): в tests/ их писать нельзя.
# shellcheck disable=SC2016,SC2030,SC2031,SC2181,SC2015,SC2034,SC2154
set -uo pipefail
# shellcheck source=tests/harness.sh
. "$(dirname "${BASH_SOURCE[0]}")/harness.sh"
REAL_ROOT="$T_ROOT"
# shellcheck source=run.sh
. "$REAL_ROOT/run.sh"
trap t_cleanup_tmps EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
FX="$REAL_ROOT/tests/fixtures/events"
BAD="fixture-model-9"

kit_load
for a in $KIT_AGENTS; do kit_gen "$a" || { printf 'FAIL: kit_gen %s в начале теста\n' "$a"; T_FAIL=$((T_FAIL + 1)); }; done
first_word() { printf '%s' "$1" | cut -d' ' -f1; }
A_OK=$(first_word "$AGY_MODELS")
O_OK=$(first_word "$OPENCODE_MODELS")
C_OK="$O_OK"  # модель другого агента (opencode) для проверок отказа agy

# ---------- kit.env: списки ----------
for k in AGY_MODELS OPENCODE_MODELS; do
  case " $KIT_LOAD_KEYS " in *" $k "*) pass "$k в KIT_LOAD_KEYS" ;; *) fail "$k в KIT_LOAD_KEYS" ;; esac
  [ -n "$(kit_env_get "$REAL_ROOT/kit.env" "$k")" ] && pass "kit.env: $k не пуст" || fail "kit.env: $k не пуст"
done
# список opencode из одной бесплатной модели (имена моделей — только в kit.env)
eq "kit.env: число моделей opencode" 1 "$(printf '%s\n' "$OPENCODE_MODELS" | tr ' ' '\n' | grep -c .)"
for m in $AGY_MODELS $OPENCODE_MODELS; do
  printf '%s' "$m" | grep -Eq '^[A-Za-z0-9._:/-]{1,100}$' && [ "${m#-}" = "$m" ] || fail "модель «${m}» не проходит белый набор"
done
for k in AGY OPENCODE; do
  mv_="${k}_MODEL"
  [ -n "${!mv_}" ] && pass "kit.env: $mv_ не пусто (модель обязательна)" || fail "kit.env: $mv_ не пусто (модель обязательна)"
  kit_model_allowed "$(printf '%s' "$k" | tr '[:upper:]' '[:lower:]')" "${!mv_}" && pass "kit.env: $mv_ входит в список" || fail "kit.env: $mv_ входит в список"
done
# модель вне списка (в том числе другие бесплатные) — отказ
FREE_MODELS="opencode/deepseek-v4.1-flash-free opencode/hy4-flash-free opencode/longcat-2.5-free"
for m in $FREE_MODELS; do
  nok "kit_model_allowed: модель вне списка $m — отказ" kit_model_allowed opencode "$m"
done

# ---------- kit_model_allowed ----------
ok "kit_model_allowed: agy, первая модель списка" kit_model_allowed agy "$A_OK"
ok "kit_model_allowed: opencode, первая модель списка" kit_model_allowed opencode "$O_OK"
nok "kit_model_allowed: чужая модель" kit_model_allowed agy "$BAD"
nok "kit_model_allowed: модель другого агента" kit_model_allowed agy "$C_OK"
nok "kit_model_allowed: пустая модель" kit_model_allowed agy ""
nok "kit_model_allowed: неизвестный агент" kit_model_allowed zzz "$C_OK"
(AGY_MODELS=""; kit_model_allowed agy "$A_OK") && fail "kit_model_allowed: пустой список — отказ" || pass "kit_model_allowed: пустой список — отказ"
(unset AGY_MODELS; kit_model_allowed agy "$A_OK") && fail "kit_model_allowed: нет списка — отказ" || pass "kit_model_allowed: нет списка — отказ"

# ---------- run_parse --model ----------
( run_parse agy /r /t --model "$A_OK" && [ "$RP_MODEL" = "$A_OK" ] ) 2>/dev/null; eq "run_parse: --model разобран" 0 $?
( run_parse agy /r /t && [ -z "$RP_MODEL" ] ) 2>/dev/null; eq "run_parse: без --model RP_MODEL пуст" 0 $?
( run_parse --model "$O_OK" opencode /r /t --role auditor --dry-run && [ "$RP_MODEL" = "$O_OK" ] && [ "$RP_ROLE" = auditor ] ) 2>/dev/null
eq "run_parse: --model в любом месте" 0 $?
( run_parse agy /r /t --model ) >/dev/null 2>&1; [ $? -ne 0 ] && pass "run_parse: --model без значения — отказ" || fail "run_parse: --model без значения — отказ"
( run_parse agy /r /t --model "" ) >/dev/null 2>&1; [ $? -ne 0 ] && pass "run_parse: --model с пустым значением — отказ" || fail "run_parse: --model с пустым значением — отказ"
( run_parse agy /r /t --model -x ) >/dev/null 2>&1; [ $? -ne 0 ] && pass "run_parse: --model с ведущим «-» — отказ" || fail "run_parse: --model с ведущим «-» — отказ"
( run_parse agy /r /t --model --dry-run ) >/dev/null 2>&1; [ $? -ne 0 ] && pass "run_parse: --model --dry-run — отказ" || fail "run_parse: --model --dry-run — отказ"
for bad in 'a;b' 'a b' 'a$b' 'a`b' 'a|b' 'a*' 'a"b' "a'b" 'я'; do
  ( run_parse agy /r /t --model "$bad" ) >/dev/null 2>&1
  [ $? -ne 0 ] && pass "run_parse: --model «${bad}» — отказ" || fail "run_parse: --model «${bad}» — отказ"
done
long=$(printf 'a%.0s' $(seq 1 101))
( run_parse agy /r /t --model "$long" ) >/dev/null 2>&1; [ $? -ne 0 ] && pass "run_parse: --model длиннее 100 — отказ" || fail "run_parse: --model длиннее 100 — отказ"
( run_parse agy /r /t --model=x ) >/dev/null 2>&1; [ $? -ne 0 ] && pass "run_parse: --model=x (слитно) — отказ" || fail "run_parse: --model=x (слитно) — отказ"

# ---------- agent_cmd: точный формат ----------
P="PROMPT" R="analyst" M="fixture-model-1"
words() { "$@" | tr '\n' ' '; }
eq "agent_cmd agy: с моделью" "agy -p PROMPT --agent analyst --model fixture-model-1 --settings /kit/system/agy/settings.json --mode accept-edits --output-format stream-json --log-file /tmp/agy.log " "$(words agent_cmd agy "$P" "$R" "$M")"
eq "agent_cmd agy: без модели" "agy -p PROMPT --agent analyst --settings /kit/system/agy/settings.json --mode accept-edits --output-format stream-json --log-file /tmp/agy.log " "$(words agent_cmd agy "$P" "$R" "")"
eq "agent_cmd agy: без роли" "agy -p PROMPT --model fixture-model-1 --settings /kit/system/agy/settings.json --mode accept-edits --output-format stream-json --log-file /tmp/agy.log " "$(words agent_cmd agy "$P" "" "$M")"
eq "agent_cmd opencode: с моделью" "opencode run --standalone --format json --auto --agent analyst --model fixture-model-1 PROMPT " "$(words agent_cmd opencode "$P" "$R" "$M")"
eq "agent_cmd opencode: без модели" "opencode run --standalone --format json --auto --agent analyst PROMPT " "$(words agent_cmd opencode "$P" "$R" "")"
eq "agent_cmd opencode: без роли" "opencode run --standalone --format json --auto --model fixture-model-1 PROMPT " "$(words agent_cmd opencode "$P" "" "$M")"

# ---------- run_plan: модель — явный пятый аргумент ----------
BASE0=$(printf '%040d' 0)
for a in agy opencode; do
  mv_="$(printf '%s' "$a" | tr '[:lower:]' '[:upper:]')_MODEL"
  run_plan "$a" rmodel1 manager "$BASE0" "$M"
  has "run_plan $a: --model <м> в команде контейнера" " ${RUN_WORDS[*]} " " --model $M "
  run_plan "$a" rmodel1 manager "$BASE0"
  hasnt "run_plan $a: без модели нет --model" " ${RUN_WORDS[*]} " " --model "
  # значение *_MODEL из окружения run_plan больше не читает
  ( printf -v "$mv_" '%s' "$BAD"; run_plan "$a" rmodel1 manager "$BASE0"; case " ${RUN_WORDS[*]} " in *" $BAD "*) exit 1 ;; esac ) && pass "run_plan $a: *_MODEL из окружения не читается" || fail "run_plan $a: *_MODEL из окружения не читается"
  ( run_plan "$a" rmodel1 manager "$BASE0" 'a b' ) >/dev/null 2>&1; [ $? -ne 0 ] && pass "run_plan $a: плохие знаки модели — отказ" || fail "run_plan $a: плохие знаки модели — отказ"
done

# ---------- run_model_resolve ----------
for a in agy opencode; do
  mv_="$(printf '%s' "$a" | tr '[:lower:]' '[:upper:]')_MODEL"
  out=$( (RP_MODEL=""; printf -v "$mv_" '%s' ""; run_model_resolve "$a") 2>&1 ); rc=$?
  [ "$rc" -ne 0 ] && pass "run_model_resolve $a: пусто и пусто — отказ" || fail "run_model_resolve $a: пусто и пусто — отказ"
  has "run_model_resolve $a: причина — модель менеджера не задана" "$out" "модель менеджера не задана"
  has "run_model_resolve $a: причина называет ключ" "$out" "$mv_"
done
( RP_MODEL="$A_OK"; AGY_MODEL=""; run_model_resolve agy && [ "$RUN_MODEL" = "$A_OK" ] ) 2>/dev/null; eq "run_model_resolve: --model из списка" 0 $?
( RP_MODEL=""; AGY_MODEL="$A_OK"; run_model_resolve agy && [ "$RUN_MODEL" = "$A_OK" ] ) 2>/dev/null; eq "run_model_resolve: *_MODEL из kit.env" 0 $?
( RP_MODEL="$BAD"; AGY_MODEL=""; run_model_resolve agy ) >/dev/null 2>&1; [ $? -ne 0 ] && pass "run_model_resolve: --model вне списка — отказ" || fail "run_model_resolve: --model вне списка — отказ"
( RP_MODEL="$C_OK"; run_model_resolve agy ) >/dev/null 2>&1; [ $? -ne 0 ] && pass "run_model_resolve: модель другого агента — отказ" || fail "run_model_resolve: модель другого агента — отказ"
out=$( (RP_MODEL="$BAD"; run_model_resolve opencode) 2>&1 )
has "run_model_resolve: причина называет модель" "$out" "$BAD"
has "run_model_resolve: причина называет агента" "$out" "opencode"
has "run_model_resolve: причина указывает список" "$out" "OPENCODE_MODELS"

# ---------- отказ до контейнера: run, run --dry-run, task (подставной docker) ----------
PROJ=$(t_mktmp)
printf '# demo\n' >"$PROJ/AGENTS.md"
printf '# ABC-1 · задача\n' >"$PROJ/task.md"
FAKEBIN=$(t_mktmp)
printf '#!/bin/sh\necho "called $*" >> "%s/docker.log"\nexit 1\n' "$FAKEBIN" >"$FAKEBIN/docker"
chmod +x "$FAKEBIN/docker"
runsh() { PATH="$FAKEBIN:$PATH" /bin/bash "$REAL_ROOT/run.sh" "$@" 2>&1; }
for a in agy opencode; do
  rm -f "$FAKEBIN/docker.log"
  out=$(runsh run "$a" "$PROJ" "$PROJ/task.md" --model "$BAD"); rc=$?
  [ "$rc" -ne 0 ] && pass "run $a: модель вне списка — отказ" || fail "run $a: модель вне списка — отказ"
  has "run $a: причина называет модель и список" "$out" "$BAD"
  has "run $a: причина называет ключ списка" "$out" "$(printf '%s' "$a" | tr '[:lower:]' '[:upper:]')_MODELS"
  eq "run $a: docker не вызывался" no "$([ -e "$FAKEBIN/docker.log" ] && echo yes || echo no)"
  out=$(runsh run "$a" "$PROJ" "$PROJ/task.md" --dry-run --model "$BAD"); rc=$?
  [ "$rc" -ne 0 ] && pass "run --dry-run $a: модель вне списка — отказ" || fail "run --dry-run $a: модель вне списка — отказ"
  has "run --dry-run $a: причина называет модель" "$out" "$BAD"
  hasnt "run --dry-run $a: плана нет" "$out" "команда:"
done
# пустая модель менеджера (в копии kit с пустым <АГЕНТ>_MODEL): отказ до docker; --model её заменяет
EK="$(t_mktmp)/kit"
mkdir -p "$EK"
cp -R "$REAL_ROOT/run.sh" "$REAL_ROOT/lib" "$REAL_ROOT/heads" "$REAL_ROOT/rules" "$REAL_ROOT/system" "$REAL_ROOT/skills" "$REAL_ROOT/docker" "$EK/"
mkdir -p "$EK/docs" "$EK/state" "$EK/.tmp"
[ -f "$REAL_ROOT/docs/project-agents-template.md" ] && cp "$REAL_ROOT/docs/project-agents-template.md" "$EK/docs/"
sed -e 's/^AGY_MODEL=.*/AGY_MODEL=/' -e 's/^OPENCODE_MODEL=.*/OPENCODE_MODEL=/' "$REAL_ROOT/kit.env" >"$EK/kit.env"
ek_run() { PATH="$FAKEBIN:$PATH" KIT_STATE="$EK/state" /bin/bash "$EK/run.sh" "$@" 2>&1; }
for a in agy opencode; do
  mv_="$(printf '%s' "$a" | tr '[:lower:]' '[:upper:]')_MODEL"
  for mode in "run:" "run:--dry-run"; do
    cmd=${mode%%:*} fl=${mode#*:}
    rm -f "$FAKEBIN/docker.log"
    out=$(ek_run "$cmd" "$a" "$PROJ" "$PROJ/task.md" ${fl:+"$fl"}); rc=$?
    [ "$rc" -ne 0 ] && pass "$cmd ${fl:-} $a: пустая модель — отказ" || fail "$cmd ${fl:-} $a: пустая модель — отказ"
    has "$cmd ${fl:-} $a: причина — модель менеджера не задана" "$out" "модель менеджера не задана"
    has "$cmd ${fl:-} $a: причина называет $mv_" "$out" "$mv_"
    eq "$cmd ${fl:-} $a: docker не вызывался" no "$([ -e "$FAKEBIN/docker.log" ] && echo yes || echo no)"
  done
done
out=$(ek_run run agy "$PROJ" "$PROJ/task.md" --dry-run --model "$A_OK"); rc=$?
eq "dry-run agy: пустая AGY_MODEL, но --model из списка — код 0" 0 "$rc"
# модель другого агента, маска, частичное имя
for bad in "$C_OK" '*' "${A_OK%?}"; do
  out=$(runsh run agy "$PROJ" "$PROJ/task.md" --dry-run --model "$bad"); rc=$?
  [ "$rc" -ne 0 ] && pass "dry-run agy: «${bad}» вне списка — отказ" || fail "dry-run agy: «${bad}» вне списка — отказ"
done
# разрешённая модель: dry-run печатает её в команде, docker не вызывается
for pair in "agy $A_OK" "opencode $O_OK"; do
  a=${pair%% *} m=${pair#* }
  rm -f "$FAKEBIN/docker.log"
  out=$(runsh run "$a" "$PROJ" "$PROJ/task.md" --dry-run --model "$m"); rc=$?
  eq "dry-run $a: разрешённая модель — код 0" 0 "$rc"
  has "dry-run $a: модель в команде агента" "$out" " --model $m"
  eq "dry-run $a: docker не вызывался" no "$([ -e "$FAKEBIN/docker.log" ] && echo yes || echo no)"
done
out=$(runsh run agy "$PROJ" "$PROJ/task.md" --dry-run); rc=$?
eq "dry-run agy: без --model берётся AGY_MODEL из kit.env — код 0" 0 "$rc"
has "dry-run agy: AGY_MODEL из kit.env в команде" "$out" " --model $AGY_MODEL "
# окружение не подменяет kit.env: AGY_MODEL/AGY_MODELS из окружения игнорируются
out=$(AGY_MODEL="$BAD" AGY_MODELS="$BAD" runsh run agy "$PROJ" "$PROJ/task.md" --dry-run --model "$BAD"); rc=$?
[ "$rc" -ne 0 ] && pass "dry-run: список из окружения не расширяет kit.env" || fail "dry-run: список из окружения не расширяет kit.env"
out=$(AGY_MODEL="$BAD" runsh run agy "$PROJ" "$PROJ/task.md" --dry-run); rc=$?
eq "dry-run: *_MODEL из окружения не подменяет kit.env" 0 "$rc"
hasnt "dry-run: *_MODEL из окружения не попала в команду" "$out" "$BAD"
# *_MODEL из kit.env — модель по умолчанию прогона; вне списка — отказ при запуске
KR="$(t_mktmp)/kit"
mkdir -p "$KR"
cp -R "$REAL_ROOT/run.sh" "$REAL_ROOT/lib" "$REAL_ROOT/heads" "$REAL_ROOT/rules" "$REAL_ROOT/system" "$REAL_ROOT/skills" "$REAL_ROOT/docker" "$KR/"
mkdir -p "$KR/docs" "$KR/state" "$KR/.tmp"
[ -f "$REAL_ROOT/docs/project-agents-template.md" ] && cp "$REAL_ROOT/docs/project-agents-template.md" "$KR/docs/"
kr_run() { PATH="$FAKEBIN:$PATH" KIT_STATE="$KR/state" /bin/bash "$KR/run.sh" run agy "$PROJ" "$PROJ/task.md" --dry-run "$@" 2>&1; }
sed "s/^AGY_MODEL=.*/AGY_MODEL=$A_OK/" "$REAL_ROOT/kit.env" >"$KR/kit.env"
out=$(kr_run); rc=$?
eq "AGY_MODEL из kit.env в списке — код 0" 0 "$rc"
has "AGY_MODEL из kit.env попала в команду" "$out" " --model $A_OK "
out=$(kr_run --model "$(printf '%s' "$AGY_MODELS" | cut -d' ' -f2)"); rc=$?
has "--model главнее AGY_MODEL" "$out" " --model $(printf '%s' "$AGY_MODELS" | cut -d' ' -f2) "
sed "s/^AGY_MODEL=.*/AGY_MODEL=$BAD/" "$REAL_ROOT/kit.env" >"$KR/kit.env"
out=$(kr_run); rc=$?
[ "$rc" -ne 0 ] && pass "AGY_MODEL вне списка в kit.env — отказ" || fail "AGY_MODEL вне списка в kit.env — отказ"
has "AGY_MODEL вне списка — причина называет список" "$out" "AGY_MODELS"
out=$(kr_run --model "$A_OK"); rc=$?
eq "AGY_MODEL вне списка, но --model из списка — код 0" 0 "$rc"
sed "s/^AGY_MODELS=.*/AGY_MODELS=/" "$REAL_ROOT/kit.env" >"$KR/kit.env"
out=$(kr_run --model "$A_OK"); rc=$?
[ "$rc" -ne 0 ] && pass "пустой список agy — любая модель отказ" || fail "пустой список agy — любая модель отказ"
out=$(kr_run); rc=$?
[ "$rc" -ne 0 ] && pass "пустой список agy и AGY_MODEL задана — отказ" || fail "пустой список agy и AGY_MODEL задана — отказ"

# ---------- check: *_MODEL вне списка ----------
mk_kit() {
  local d
  d=$(t_mktmp)
  git -C "$d" init -q
  cp "$REAL_ROOT/run.sh" "$REAL_ROOT/kit.env" "$REAL_ROOT/.gitignore" "$d/"
  cp -R "$REAL_ROOT/lib" "$REAL_ROOT/heads" "$REAL_ROOT/rules" "$REAL_ROOT/system" "$REAL_ROOT/skills" "$d/"
  mkdir -p "$d/docs" && cp "$REAL_ROOT/docs/project-agents-template.md" "$d/docs/"
  mkdir -m 0700 "$d/state"
  printf 'fixtureword\n' >"$d/state/forbidden-names.txt"
  printf '%s\n' "$d"
}
run_check() { (cd "$1" && KIT_STATE="$PWD/state" /bin/bash ./run.sh check --static 2>&1); }
setkey() { sed -i.bak "s#^$2=.*#$2=$3#" "$1/kit.env" && rm "$1/kit.env.bak"; }
R=$(mk_kit)
out=$(run_check "$R") && rc=0 || rc=$?
eq "check: штатный kit.env — код 0" 0 "$rc"
for pair in "AGY $A_OK" "OPENCODE $O_OK"; do
  k=${pair%% *} m=${pair#* }
  R=$(mk_kit); setkey "$R" "${k}_MODEL" "$m"
  out=$(run_check "$R") && rc=0 || rc=$?
  eq "check: ${k}_MODEL из списка — код 0" 0 "$rc"
  R=$(mk_kit); setkey "$R" "${k}_MODEL" "$BAD"
  out=$(run_check "$R") && rc=0 || rc=$?
  eq "check: ${k}_MODEL вне списка — код 1" 1 "$rc"
  has "check: ${k}_MODEL вне списка — проблема называет ключи" "$out" "${k}_MODEL"
  has "check: ${k}_MODEL вне списка — проблема называет список" "$out" "${k}_MODELS"
  R=$(mk_kit); setkey "$R" "${k}_MODEL" "$m"; setkey "$R" "${k}_MODELS" ""
  out=$(run_check "$R") && rc=0 || rc=$?
  eq "check: ${k}_MODEL при пустом списке — код 1" 1 "$rc"
  R=$(mk_kit); grep -v "^${k}_MODELS=" "$REAL_ROOT/kit.env" >"$R/kit.env"; setkey "$R" "${k}_MODEL" "$m"
  out=$(run_check "$R") && rc=0 || rc=$?
  eq "check: ${k}_MODEL при отсутствующем списке — код 1" 1 "$rc"
done
R=$(mk_kit); setkey "$R" AGY_MODELS "$A_OK a;b"
out=$(run_check "$R") && rc=0 || rc=$?
eq "check: недопустимые знаки в списке — код 1" 1 "$rc"
R=$(mk_kit); setkey "$R" AGY_MODELS ""
out=$(run_check "$R") && rc=0 || rc=$?
eq "check: пустой список при заданной AGY_MODEL — код 1" 1 "$rc"
for k in AGY OPENCODE; do
  R=$(mk_kit); setkey "$R" "${k}_MODEL" ""
  out=$(run_check "$R") && rc=0 || rc=$?
  eq "check: пустая ${k}_MODEL — код 1" 1 "$rc"
  has "check: пустая ${k}_MODEL — проблема называет ключ" "$out" "${k}_MODEL"
  has "check: пустая ${k}_MODEL — причина" "$out" "модель менеджера не задана"
done

# ---------- конфиг opencode: без whitelist (бесплатные модели выключены в образе) ----------
CFG="$REAL_ROOT/system/opencode/config.json"
jq -e . "$CFG" >/dev/null 2>&1; eq "opencode config: валидный JSON" 0 $?
eq "opencode config: нет provider.opencode (whitelist бесплатных убран)" null "$(jq '.provider.opencode' "$CFG")"
eq "opencode config: нет whitelist ни у одного провайдера" 0 "$(jq '[.provider // {} | .[] | select(has("whitelist"))] | length' "$CFG")"
eq "opencode config: нет модели по умолчанию" null "$(jq '.model' "$CFG")"

# ---------- расход: run_usage_parse по образцам ----------
U() { run_usage_parse "$1" "$2"; }
KEYS='["cache_tokens","cost_usd","input_tokens","model_reported","output_tokens","reasoning_tokens"]'
for a in agy opencode; do
  for v in ok error; do
    out=$(U "$a" "$FX/$a-$v.jsonl")
    eq "usage $a-$v: одна строка" 1 "$(printf '%s\n' "$out" | grep -c .)"
    eq "usage $a-$v: ключи одинаковы" "$KEYS" "$(printf '%s' "$out" | jq -c 'keys')"
  done
done
eq "usage agy-ok" '{"model_reported":"fixture-model-1","input_tokens":1200,"output_tokens":340,"cache_tokens":100,"reasoning_tokens":30,"cost_usd":null}' "$(U agy "$FX/agy-ok.jsonl")"
eq "usage agy-error" '{"model_reported":null,"input_tokens":1200,"output_tokens":0,"cache_tokens":null,"reasoning_tokens":null,"cost_usd":null}' "$(U agy "$FX/agy-error.jsonl")"
eq "usage opencode-ok (сумма по step_finish)" '{"model_reported":null,"input_tokens":900,"output_tokens":120,"cache_tokens":530,"reasoning_tokens":15,"cost_usd":0.005}' "$(U opencode "$FX/opencode-ok.jsonl")"
eq "usage opencode-error" '{"model_reported":null,"input_tokens":900,"output_tokens":0,"cache_tokens":null,"reasoning_tokens":null,"cost_usd":null}' "$(U opencode "$FX/opencode-error.jsonl")"
NULLS='{"model_reported":null,"input_tokens":null,"output_tokens":null,"cache_tokens":null,"reasoning_tokens":null,"cost_usd":null}'
GARB=$(t_mktmp)
: >"$GARB/empty.jsonl"
printf 'не json\n{oops\n\n[1,2]\n"str"\n42\nnull\n' >"$GARB/garbage.jsonl"
for a in agy opencode; do
  eq "usage $a: пустой файл — null" "$NULLS" "$(U "$a" "$GARB/empty.jsonl")"
  eq "usage $a: мусор — null" "$NULLS" "$(U "$a" "$GARB/garbage.jsonl")"
  eq "usage $a: нет файла — null" "$NULLS" "$(U "$a" "$GARB/нет.jsonl")"
done
eq "usage: неизвестный агент — null" "$NULLS" "$(U zzz "$FX/agy-ok.jsonl")"
# белый набор: только число >= 0; строки, отрицательные, объекты, булевы — null; модель — по белому набору
printf '%s\n' '{"event":"result","result":{"status":"SUCCESS","model":"bad model;x","usage":{"input_tokens":"12","output_tokens":-5,"cache_tokens":{"a":1},"reasoning_tokens":true}}}' >"$GARB/hostile-agy.jsonl"
eq "usage agy: нечисловые и отрицательные значения — null" "$NULLS" "$(U agy "$GARB/hostile-agy.jsonl")"
printf '%s\n' '{"type":"step_finish","part":{"tokens":{"input":5,"output":"x","reasoning":-1,"cache":{"read":2}},"cost":"free"}}' 'не json' '{"type":"step_finish","part":{"tokens":{"input":7}}}' >"$GARB/hostile-oc.jsonl"
eq "usage opencode: суммируются только числа ≥ 0, остальное — null" '{"model_reported":null,"input_tokens":12,"output_tokens":null,"cache_tokens":2,"reasoning_tokens":null,"cost_usd":null}' "$(U opencode "$GARB/hostile-oc.jsonl")"

# opencode: модель из экспорта сессии session.json рядом с событиями
SX=$(t_mktmp)
TOK_OK='{"model_reported":"fixture-provider/fixture-model-3","input_tokens":900,"output_tokens":120,"cache_tokens":530,"reasoning_tokens":15,"cost_usd":0.005}'
oc_pair() { # <events> <файл экспорта или -> -> каталог пары в SX
  local d; d=$(mktemp -d "$SX/p.XXXXXX")
  cp "$FX/$1" "$d/events.jsonl"
  if [ "$2" != - ]; then cp "$2" "$d/session.json"; fi
  printf '%s' "$d"
}
d=$(oc_pair opencode-ok.jsonl "$FX/opencode-session.json")
eq "usage opencode: модель из экспорта — последний assistant" "$TOK_OK" "$(U opencode "$d/events.jsonl")"
d=$(oc_pair opencode-provider.jsonl "$FX/opencode-session.json")
eq "usage opencode: экспорт главнее step_finish" fixture-provider/fixture-model-3 "$(U opencode "$d/events.jsonl" | jq -r .model_reported)"
d=$(oc_pair opencode-ok.jsonl -)
eq "usage opencode: без экспорта — прежнее (null)" null "$(U opencode "$d/events.jsonl" | jq -r .model_reported)"
d=$(oc_pair opencode-provider.jsonl -)
eq "usage opencode: без экспорта — модель из step_finish" fixture-model-1 "$(U opencode "$d/events.jsonl" | jq -r .model_reported)"
printf '%s' '{"messages":[{"info":{"role":"assistant","providerID":"","modelID":"fixture-model-4"}}]}' >"$SX/e1.json"
d=$(oc_pair opencode-ok.jsonl "$SX/e1.json")
eq "usage opencode: пустой providerID — только modelID" fixture-model-4 "$(U opencode "$d/events.jsonl" | jq -r .model_reported)"
printf '%s' '{"messages":[{"info":{"role":"assistant","modelID":"fixture-model-5"}}]}' >"$SX/e2.json"
d=$(oc_pair opencode-ok.jsonl "$SX/e2.json")
eq "usage opencode: нет providerID — только modelID" fixture-model-5 "$(U opencode "$d/events.jsonl" | jq -r .model_reported)"
printf 'не json\n' >"$SX/b1.json"
printf '%s' '{"messages":"x"}' >"$SX/b2.json"
printf '%s' '{"messages":[{"info":{"role":"user"}}]}' >"$SX/b3.json"
printf '%s' '{"messages":[{"info":{"role":"assistant","providerID":"fixture-provider","modelID":"bad model"}}]}' >"$SX/b4.json"
printf '%s' '{"messages":[{"info":{"role":"assistant","providerID":"fixture-provider","modelID":"$(id)"}}]}' >"$SX/b5.json"
: >"$SX/b6.json"
for b in b1 b2 b3 b4 b5 b6; do
  d=$(oc_pair opencode-ok.jsonl "$SX/$b.json")
  eq "usage opencode: битый экспорт $b + opencode-ok — как без экспорта" "$(U opencode "$FX/opencode-ok.jsonl")" "$(U opencode "$d/events.jsonl")"
  d=$(oc_pair opencode-provider.jsonl "$SX/$b.json")
  U opencode "$d/events.jsonl" >"$SX/out.json"; rc=$?
  eq "usage opencode: битый экспорт $b + provider — модель из step_finish, код 0" "fixture-model-1 0" "$(jq -r .model_reported "$SX/out.json") $rc"
done
# opencode: формат экспорта 2.x (info.model); ответ модели в 2.x не найден — не разбирается
V2="$FX/opencode-session-v2.json"
d=$(oc_pair opencode-ok.jsonl "$V2")
eq "usage opencode v2: модель из info.model" fixture-provider/fixture-model-6 "$(U opencode "$d/events.jsonl" | jq -r .model_reported)"
d=$(oc_pair opencode-provider.jsonl "$V2")
eq "usage opencode v2: экспорт главнее step_finish" fixture-provider/fixture-model-6 "$(U opencode "$d/events.jsonl" | jq -r .model_reported)"
printf '%s' '{"info":{"model":{"id":"fixture-model-7","providerID":""}},"messages":[]}' >"$SX/v1.json"
d=$(oc_pair opencode-ok.jsonl "$SX/v1.json")
eq "usage opencode v2: пустой providerID — только id" fixture-model-7 "$(U opencode "$d/events.jsonl" | jq -r .model_reported)"
printf '%s' '{"info":{"model":{"id":"fixture-model-8"}},"messages":[]}' >"$SX/v2.json"
d=$(oc_pair opencode-ok.jsonl "$SX/v2.json")
eq "usage opencode v2: нет providerID — только id" fixture-model-8 "$(U opencode "$d/events.jsonl" | jq -r .model_reported)"
printf '%s' '{"info":{"model":{"id":"fixture-model-6","providerID":"fixture-provider"}},"messages":"x"}' >"$SX/v3.json"
d=$(oc_pair opencode-ok.jsonl "$SX/v3.json")
eq "usage opencode v2: messages не массив — модель из info.model" fixture-provider/fixture-model-6 "$(U opencode "$d/events.jsonl" | jq -r .model_reported)"
printf '%s' '{"info":{"model":"x"},"messages":[{"info":{"role":"assistant","providerID":"fixture-provider","modelID":"fixture-model-2"}}]}' >"$SX/v4.json"
d=$(oc_pair opencode-ok.jsonl "$SX/v4.json")
eq "usage opencode v2: битый info.model, валидные 1.x — модель из 1.x" fixture-provider/fixture-model-2 "$(U opencode "$d/events.jsonl" | jq -r .model_reported)"
printf '%s' '{"info":{"model":{"id":"bad model","providerID":"p"}},"messages":[{"info":{"role":"assistant","providerID":"fixture-provider","modelID":"fixture-model-2"}}]}' >"$SX/v5.json"
d=$(oc_pair opencode-ok.jsonl "$SX/v5.json")
eq "usage opencode v2: имя не прошло белый набор, валидные 1.x — модель из 1.x" fixture-provider/fixture-model-2 "$(U opencode "$d/events.jsonl" | jq -r .model_reported)"
printf '%s' '{"messages":["x",5,{"info":{"role":"assistant","providerID":"fixture-provider","modelID":"fixture-model-2"}}]}' >"$SX/v6.json"
d=$(oc_pair opencode-ok.jsonl "$SX/v6.json")
eq "usage opencode v2: элементы messages строка/число перед 1.x — модель из 1.x" fixture-provider/fixture-model-2 "$(U opencode "$d/events.jsonl" | jq -r .model_reported)"
printf '%s' '{"info":{"model":{"id":"fixture-model-9","providerID":5}},"messages":[]}' >"$SX/v7.json"
d=$(oc_pair opencode-ok.jsonl "$SX/v7.json")
eq "usage opencode v2: providerID не строка — только id" fixture-model-9 "$(U opencode "$d/events.jsonl" | jq -r .model_reported)"
printf '%s' '{"info":"x","messages":[]}' >"$SX/c1.json"
printf '%s' '{"info":{"model":"x"}}' >"$SX/c2.json"
printf '%s' '{"info":{"model":5}}' >"$SX/c3.json"
printf '%s' '{"info":{"model":{"id":"bad model","providerID":"fixture-provider"}}}' >"$SX/c4.json"
printf '%s' '{"info":{"model":{"id":"$(id)","providerID":"fixture-provider"}}}' >"$SX/c5.json"
printf '%s' '{"info":{"model":{"providerID":"fixture-provider"}}}' >"$SX/c6.json"
printf '%s' '[]' >"$SX/c7.json"
for b in c1 c2 c3 c4 c5 c6 c7; do
  d=$(oc_pair opencode-ok.jsonl "$SX/$b.json")
  eq "usage opencode v2: битый экспорт $b + opencode-ok — как без экспорта" "$(U opencode "$FX/opencode-ok.jsonl")" "$(U opencode "$d/events.jsonl")"
  d=$(oc_pair opencode-provider.jsonl "$SX/$b.json")
  U opencode "$d/events.jsonl" >"$SX/out.json"; rc=$?
  eq "usage opencode v2: битый экспорт $b + provider — модель из step_finish, код 0" "fixture-model-1 0" "$(jq -r .model_reported "$SX/out.json") $rc"
done
d=$(oc_pair opencode-provider.jsonl -)
cp "$FX/opencode-session.json" "$SX/real.json"
ln -s "$SX/real.json" "$d/session.json"
eq "usage opencode: session.json-ссылка игнорируется" fixture-model-1 "$(U opencode "$d/events.jsonl" | jq -r .model_reported)"
d=$(oc_pair opencode-provider.jsonl "$FX/opencode-session.json")
eq "usage agy: session.json рядом не влияет" fixture-model-1 "$(U agy "$FX/agy-ok.jsonl" | jq -r .model_reported)"

# ---------- run_usage_merge: несколько кругов ----------
l1=$(U opencode "$FX/opencode-ok.jsonl")
l2=$(U opencode "$FX/opencode-ok.jsonl")
eq "usage merge: два круга суммируются" '{"model_reported":null,"input_tokens":1800,"output_tokens":240,"cache_tokens":1060,"reasoning_tokens":30,"cost_usd":0.01}' "$(printf '%s\n%s\n' "$l1" "$l2" | run_usage_merge)"
eq "usage merge: круг без данных не обнуляет сумму" "$l1" "$(printf '%s\n%s\n' "$l1" "$NULLS" | run_usage_merge)"
eq "usage merge: все круги без данных — null" "$NULLS" "$(printf '%s\n%s\n' "$NULLS" "$NULLS" | run_usage_merge)"
eq "usage merge: пустой вход — null" "$NULLS" "$(printf '' | run_usage_merge)"
eq "usage merge: мусорные строки пропускаются" "$l1" "$(printf 'мусор\n%s\n[1]\n' "$l1" | run_usage_merge)"

# ---------- сводка: usage и model ----------
sum_set() {
  S_ID=r1234567 S_AGENT=$1 S_MODEL="$2" S_ROLE=manager S_STARTED=2026-11-20T10:00:00Z S_SECONDS=42
  S_BASE=$(printf '%040d' 1) S_TIP=$(printf 'a%.0s' $(seq 1 40)) S_BRANCH=agent/r1234567 S_EXIT=0
  S_C_AGENT=true S_C_RESULT=true S_C_ACCEPT=true S_C_COMMITS=true S_C_TRY=true
  S_REASONS="" S_SIGNALS="" S_TRYNOTE="" S_ROUNDS="" S_ROUND_REASONS="" S_USAGE_LINES="$3"
  EG_HOSTS="" EG_UP=0 EG_DOWN=0 EG_OVER=false EG_SUMMARY=yes
}
sum_set agy "$A_OK" "$(U agy "$FX/agy-ok.jsonl")"; Ja=$(run_summary_json)
sum_set opencode "$O_OK" "$(U opencode "$FX/opencode-ok.jsonl")"; Jo=$(run_summary_json)
eq "summary: ключи верхнего уровня одинаковы (agy/opencode)" "$(printf '%s' "$Ja" | jq -c 'keys')" "$(printf '%s' "$Jo" | jq -c 'keys')"
eq "summary: ключи usage одинаковы" "$KEYS" "$(printf '%s' "$Ja" | jq -c '.usage | keys')"
eq "summary: ключи usage (opencode)" "$KEYS" "$(printf '%s' "$Jo" | jq -c '.usage | keys')"
has "summary: есть seconds и model" "$(printf '%s' "$Ja" | jq -c '[.seconds, .model]')" "42"
eq "summary: model — фактическая (эффективная)" "$A_OK" "$(printf '%s' "$Ja" | jq -r .model)"
eq "summary: usage agy" 1200 "$(printf '%s' "$Ja" | jq .usage.input_tokens)"
eq "summary: usage opencode: рассуждения" 15 "$(printf '%s' "$Jo" | jq .usage.reasoning_tokens)"
eq "summary: usage model_reported" fixture-model-1 "$(printf '%s' "$Ja" | jq -r .usage.model_reported)"
sum_set agy "" ""; J0=$(run_summary_json)
eq "summary: без данных usage — все null" "$NULLS" "$(printf '%s' "$J0" | jq -c .usage | jq -c '{model_reported,input_tokens,output_tokens,cache_tokens,reasoning_tokens,cost_usd}')"
eq "summary: пустая модель — по умолчанию агента" "по умолчанию агента" "$(printf '%s' "$J0" | jq -r .model)"
sum_set agy "$A_OK" "$(printf '%s\n%s\n' "$(U agy "$FX/agy-ok.jsonl")" "$(U agy "$FX/agy-error.jsonl")")"; J2=$(run_summary_json)
eq "summary: два круга — токены суммируются" "2400 340" "$(printf '%s' "$J2" | jq -r '"\(.usage.input_tokens) \(.usage.output_tokens)"')"
# враждебные строки расхода не ломают сводку и не попадают в неё как есть
sum_set agy "$A_OK" $'{"input_tokens":"x"}\nne json\n{"model_reported":"a b\\"c","input_tokens":-1,"output_tokens":[1]}\n"; rm -rf /"'
Jh=$(run_summary_json)
printf '%s' "$Jh" | jq -e . >/dev/null 2>&1; eq "summary враждебный usage: валидный JSON" 0 $?
eq "summary враждебный usage: всё null" "$NULLS" "$(printf '%s' "$Jh" | jq -c '.usage | {model_reported,input_tokens,output_tokens,cache_tokens,reasoning_tokens,cost_usd}')"

# ---------- модель на роль (задача 018): ключи kit.env ----------
ROLES4="analyst auditor implementer verifier"
for r in $ROLES4; do
  k="AGY_MODEL_$(printf '%s' "$r" | tr '[:lower:]' '[:upper:]')"
  case " $KIT_LOAD_KEYS " in *" $k "*) pass "$k в KIT_LOAD_KEYS" ;; *) fail "$k в KIT_LOAD_KEYS" ;; esac
  [ -n "${!k}" ] && pass "kit.env: $k не пуст" || fail "kit.env: $k не пуст"
  kit_model_allowed agy "${!k}" && pass "kit.env: $k входит в AGY_MODELS" || fail "kit.env: $k входит в AGY_MODELS"
  eq "kit_role_model_problem agy/$r: пусто (ключ в порядке)" "" "$(kit_role_model_problem agy "$r")"
  eq "kit_role_model_problem agy/$r: пустой ключ — причина" "$k пуста: модель роли $r не задана (обязательна для каждой роли)" "$( (eval "$k=''"; kit_role_model_problem agy "$r") )"
  has "kit_role_model_problem agy/$r: вне списка — причина" "$( (eval "$k=$BAD"; kit_role_model_problem agy "$r") )" "$k не входит в AGY_MODELS"
done
for a in opencode; do
  A_UP=$(printf '%s' "$a" | tr '[:lower:]' '[:upper:]')
  for r in $ROLES4; do
    k="${A_UP}_MODEL_$(printf '%s' "$r" | tr '[:lower:]' '[:upper:]')"
    case " $KIT_LOAD_KEYS " in *" $k "*) pass "$k в KIT_LOAD_KEYS" ;; *) fail "$k в KIT_LOAD_KEYS" ;; esac
    [ -n "${!k}" ] && pass "kit.env: $k не пуст" || fail "kit.env: $k не пуст"
    kit_model_allowed "$a" "${!k}" && pass "kit.env: $k входит в ${A_UP}_MODELS" || fail "kit.env: $k входит в ${A_UP}_MODELS"
  done
done

# check: пустой и неразрешённый ключ роли — проблема, названа ключ
R=$(mk_kit)
out=$(run_check "$R") && rc=0 || rc=$?
eq "check: штатные AGY_MODEL_* — код 0" 0 "$rc"
hasnt "check: штатные AGY_MODEL_* — проблем по ключам ролей нет" "$out" "AGY_MODEL_"
for a in agy opencode; do
  A_UP=$(printf '%s' "$a" | tr '[:lower:]' '[:upper:]')
  for r in $ROLES4; do
    k="${A_UP}_MODEL_$(printf '%s' "$r" | tr '[:lower:]' '[:upper:]')"
    R=$(mk_kit); setkey "$R" "$k" ""
    out=$(run_check "$R") && rc=0 || rc=$?
    eq "check: пустая $k — код 1" 1 "$rc"
    has "check: пустая $k — проблема называет ключ" "$out" "$k пуста"
    R=$(mk_kit); setkey "$R" "$k" "$BAD"
    out=$(run_check "$R") && rc=0 || rc=$?
    eq "check: $k вне списка — код 1" 1 "$rc"
    has "check: $k вне списка — проблема называет ключ и список" "$out" "$k не входит в ${A_UP}_MODELS"
  done
done
# пустой AGY_MODEL: понятная проблема (менеджер), ролевые ключи в порядке
R=$(mk_kit); setkey "$R" AGY_MODEL ""
out=$(run_check "$R") && rc=0 || rc=$?
eq "check: пустая AGY_MODEL — код 1" 1 "$rc"
has "check: пустая AGY_MODEL — причина" "$out" "AGY_MODEL пуста: модель менеджера не задана"
hasnt "check: пустая AGY_MODEL — ролевые ключи не названы" "$out" "AGY_MODEL_ANALYST"
# исходная шапка с конкретной моделью по-прежнему проблема (заглушка — inherit или пусто)
R=$(mk_kit)
out=$(run_check "$R") && rc=0 || rc=$?

# run/dry-run/task: пустой и неразрешённый ключ роли — отказ до docker; --model роль не заменяет
out=$(runsh run agy "$PROJ" "$PROJ/task.md" --dry-run); rc=$?
eq "dry-run agy со штатными AGY_MODEL_*: код 0" 0 "$rc"
for a in agy opencode; do
  A_UP=$(printf '%s' "$a" | tr '[:lower:]' '[:upper:]')
  mgr_ok=$(first_word "$(kit_env_get "$REAL_ROOT/kit.env" "${A_UP}_MODELS")")
  for r in $ROLES4; do
    k="${A_UP}_MODEL_$(printf '%s' "$r" | tr '[:lower:]' '[:upper:]')"
    for val in "" "$BAD"; do
      sed -e "s#^$k=.*#$k=$val#" "$REAL_ROOT/kit.env" >"$EK/kit.env"
      for mode in "run:" "run:--dry-run"; do
        cmd=${mode%%:*} fl=${mode#*:}
        rm -f "$FAKEBIN/docker.log"
        out=$(ek_run "$cmd" "$a" "$PROJ" "$PROJ/task.md" --model "$mgr_ok" ${fl:+"$fl"}); rc=$?
        [ "$rc" -ne 0 ] && pass "$cmd ${fl:-} $a: $k=«${val}» — отказ" || fail "$cmd ${fl:-} $a: $k=«${val}» — отказ"
        has "$cmd ${fl:-} $a: причина называет $k" "$out" "$k"
        eq "$cmd ${fl:-} $a: $k=«${val}»: docker не вызывался" no "$([ -e "$FAKEBIN/docker.log" ] && echo yes || echo no)"
      done
    done
  done
done
cp "$REAL_ROOT/kit.env" "$EK/kit.env"

GK=$(t_mktmp)
mkdir -p "$GK/kit" "$GK/state"
cp -R "$REAL_ROOT/heads" "$GK/kit/"
gen_role_model() { # <агент> <роль>: значение ключа роли в kit.env
  local v; v=$(kit_role_model_var "$1" "$2"); printf '%s' "${!v}"
}
head_model_lines() { sed -n '2,/^---$/p' "$1" | grep '^model:'; } # строки model: во frontmatter (между ---)
for a in agy opencode; do
  rm -rf "$GK/state"; mkdir -p "$GK/state"
  (KIT_ROOT="$GK/kit" KIT_STATE="$GK/state"; kit_gen "$a") >/dev/null 2>&1 && rc=0 || rc=$?
  eq "kit_gen $a: код 0" 0 "$rc"
  for r in $ROLES4; do
    f="$GK/state/gen/$a/agents/$r.md"
    if [ "$a" = agy ]; then
      eq "kit_gen agy/$r: подстановки в шапку нет, model: inherit" "model: inherit" "$(head_model_lines "$f")"
      eq "kit_gen agy: helper-models, строка роли $r" "$r $(gen_role_model agy "$r")" "$(grep "^$r " "$GK/state/gen/agy/helper-models")"
      continue
    fi
    m=$(gen_role_model "$a" "$r")
    eq "kit_gen $a/$r: во frontmatter одна строка model: <модель роли>" "model: $m" "$(head_model_lines "$f")"
    eq "kit_gen $a/$r: первая строка шапки ---" "---" "$(head -n 1 "$f")"
  done
  f="$GK/state/gen/$a/agents/manager.md"
  [ "$a" != opencode ] || eq "kit_gen opencode/analyst: model — вторая строка (внутри frontmatter)" "model: $(gen_role_model opencode analyst)" "$(sed -n 2p "$GK/state/gen/opencode/agents/analyst.md")"
  case "$a" in
    opencode) eq "kit_gen opencode/manager: поля model нет" "" "$(head_model_lines "$f")" ;;
    *) eq "kit_gen $a/manager: остаётся model: inherit" "model: inherit" "$(head_model_lines "$f")" ;;
  esac
done
# agy: даже заданный в окружении AGY_MODEL_ANALYST в шапку не попадает
rm -rf "$GK/state"; mkdir -p "$GK/state"
(KIT_ROOT="$GK/kit" KIT_STATE="$GK/state"; AGY_MODEL_ANALYST="$A_OK"; kit_gen agy) >/dev/null 2>&1 && rc=0 || rc=$?
eq "kit_gen agy с AGY_MODEL_ANALYST в окружении: код 0" 0 "$rc"
eq "kit_gen agy: переменная окружения в шапку не подставляется" "model: inherit" "$(head_model_lines "$GK/state/gen/agy/agents/analyst.md")"
eq "kit_gen agy: helper-models — четыре строки" 4 "$(grep -c . "$GK/state/gen/agy/helper-models")"
eq "kit_gen agy: helper-models — права 644" 644 "$(stat -c %a "$GK/state/gen/agy/helper-models" 2>/dev/null || stat -f %Lp "$GK/state/gen/agy/helper-models")"
eq "kit_gen agy: helper-models — модель из окружения (подоболочка) у analyst" "analyst $A_OK" "$(grep '^analyst ' "$GK/state/gen/agy/helper-models")"
# повторный kit_gen не переписывает файл
cp -p "$GK/state/gen/agy/helper-models" "$GK/hm.copy"
(KIT_ROOT="$GK/kit" KIT_STATE="$GK/state"; AGY_MODEL_ANALYST="$A_OK"; kit_gen agy) >/dev/null 2>&1
eq "kit_gen agy: helper-models идемпотентен" "" "$(cmp "$GK/hm.copy" "$GK/state/gen/agy/helper-models" 2>&1)"
# пустая или неразрешённая модель роли agy — отказ, helper-models не пишется
for val in "" "$BAD"; do
  rm -rf "$GK/state"; mkdir -p "$GK/state"
  out=$( (KIT_ROOT="$GK/kit" KIT_STATE="$GK/state"; AGY_MODEL_AUDITOR="$val"; kit_gen agy) 2>&1 ) && rc=0 || rc=$?
  eq "kit_gen agy: AGY_MODEL_AUDITOR=«${val}» — код 1" 1 "$rc"
  has "kit_gen agy: причина называет ключ" "$out" "AGY_MODEL_AUDITOR"
  eq "kit_gen agy: helper-models не записан" no "$([ -e "$GK/state/gen/agy/helper-models" ] && echo yes || echo no)"
done
# пустая или неразрешённая модель роли — kit_gen отказывает и ничего не пишет
for val in "" "$BAD"; do
  rm -rf "$GK/state"; mkdir -p "$GK/state"
done
eq "kit_gen: имя модели роли со знаком | — код 1" 1 "$rc"
# --model меняет только менеджера: шапки — по ключам ролей, команда агента — --model

# ---------- сверка фактической модели: models в сводке и MODEL_MISMATCH ----------
MN='{"manager":null,"analyst":null,"auditor":null,"implementer":null,"verifier":null}'
eq "models agy-ok: менеджер из result.model, помощники null" '{"manager":"fixture-model-1","analyst":null,"auditor":null,"implementer":null,"verifier":null}' "$(run_models_parse agy "$FX/agy-ok.jsonl")"
eq "models opencode-ok: агент модель не сообщил — null" "$MN" "$(run_models_parse opencode "$FX/opencode-ok.jsonl")"
eq "models opencode-model: менеджер из modelID" '{"manager":"fixture-model-1","analyst":null,"auditor":null,"implementer":null,"verifier":null}' "$(run_models_parse opencode "$FX/opencode-model.jsonl")"
# agy: модель менеджера — init.model первого init-события; result.model — запасной путь (задача 084)
eq "usage agy-init: model_reported из init.model" fixture-model-1 "$(U agy "$FX/agy-init.jsonl" | jq -r .model_reported)"
eq "models agy-init: менеджер из init.model" '{"manager":"fixture-model-1","analyst":null,"auditor":null,"implementer":null,"verifier":null}' "$(run_models_parse agy "$FX/agy-init.jsonl")"
printf '%s\n' '{"event":"init","init":{"model":"bad model;x"}}' '{"event":"result","result":{"status":"SUCCESS","usage":{}}}' >"$GARB/agy-init-bad.jsonl"
eq "usage agy: init.model вне белого набора — null" null "$(U agy "$GARB/agy-init-bad.jsonl" | jq -c .model_reported)"
eq "models agy: init.model вне белого набора — manager null" null "$(run_models_parse agy "$GARB/agy-init-bad.jsonl" | jq -c .manager)"
printf '%s\n' '{"event":"tool_call"}' '{"event":"result","result":{"status":"SUCCESS","usage":{}}}' >"$GARB/agy-noinit.jsonl"
eq "models agy: нет init и нет result.model — manager null" null "$(run_models_parse agy "$GARB/agy-noinit.jsonl" | jq -c .manager)"
eq "usage agy: нет init и нет result.model — model_reported null" null "$(U agy "$GARB/agy-noinit.jsonl" | jq -c .model_reported)"
eq "models agy: result.model без init — запасной путь" fixture-model-1 "$(run_models_parse agy "$FX/agy-ok.jsonl" | jq -r .manager)"
printf '%s\n' '{"event":"init","init":{"model":"fixture-model-7"}}' '{"event":"init","init":{"model":"fixture-model-8"}}' '{"event":"result","result":{"status":"SUCCESS","model":"fixture-model-6","usage":{}}}' >"$GARB/agy-init-both.jsonl"
eq "usage agy: init и result.model разные — init (первый init)" fixture-model-7 "$(U agy "$GARB/agy-init-both.jsonl" | jq -r .model_reported)"
printf '%s\n' '{"event":"init","init":"строка"}' '{"event":"init","init":{"model":5}}' '{"event":"result","result":{"status":"SUCCESS","model":"fixture-model-6","usage":{}}}' >"$GARB/agy-init-odd.jsonl"
eq "usage agy: init не объект или model не строка — запасной result.model" fixture-model-6 "$(U agy "$GARB/agy-init-odd.jsonl" | jq -r .model_reported)"
eq "models: неизвестный агент — null" "$MN" "$(run_models_parse zzz "$FX/agy-ok.jsonl")"
EXP1='{"manager":"fixture-model-1","analyst":"fixture-model-2","auditor":"fixture-model-4","implementer":"fixture-model-5","verifier":"fixture-model-3"}'
eq "mismatch agy-mismatch: менеджер" "manager" "$(run_models_parse agy "$FX/agy-mismatch.jsonl" | run_models_mismatch "$EXP1")"
eq "mismatch opencode-mismatch: менеджер" "manager" "$(run_models_parse opencode "$FX/opencode-mismatch.jsonl" | run_models_mismatch "$EXP1")"
eq "mismatch: провайдер/имя заданного, имя без провайдера сообщено — совпадение" "" "$(run_models_parse opencode "$FX/opencode-provider.jsonl" | run_models_mismatch '{"manager":"acme-go/fixture-model-1"}')"
eq "mismatch: другая модель с тем же провайдером — расхождение" "manager" "$(run_models_parse opencode "$FX/opencode-provider.jsonl" | run_models_mismatch '{"manager":"acme-go/fixture-model-2"}')"
eq "mismatch: заданное без «/» перед сообщённым окончанием — расхождение" "manager" "$(run_models_parse opencode "$FX/opencode-provider.jsonl" | run_models_mismatch '{"manager":"acme-go/xfixture-model-1"}')"
eq "mismatch: имя с точкой в заданном (экранирование) — расхождение" "manager" "$(printf '%s\n' '{"manager":"fixture-model-1-20260101"}' | run_models_mismatch '{"manager":"fixture-model-1x"}')"
eq "mismatch: точка в заданном не шаблон" "" "$(printf '%s\n' '{"manager":"fixture.model-20260101"}' | run_models_mismatch '{"manager":"fixture.model"}')"
eq "mismatch: точка в заданном не шаблон (другой знак)" "manager" "$(printf '%s\n' '{"manager":"fixtureXmodel-20260101"}' | run_models_mismatch '{"manager":"fixture.model"}')"
# --role: ожидаемая модель основной ветки
eq "run_main_model: --role verifier (opencode) — модель проверяющего" "$(gen_role_model opencode verifier)" "$(run_main_model opencode verifier fixture-model-1)"
eq "run_main_model: agy --role analyst — модель прогона (шапка agy остаётся inherit, запуск идёт с --model прогона)" fixture-model-1 "$(run_main_model agy analyst fixture-model-1)"
eq "mismatch: агент не сообщил — не расхождение" "" "$(run_models_parse opencode "$FX/opencode-ok.jsonl" | run_models_mismatch "$EXP1")"
eq "mismatch: заданных моделей нет — не расхождение" "" "$(run_models_parse agy "$FX/agy-mismatch.jsonl" | run_models_mismatch '{}')"
eq "mismatch: мусор вместо заданных — пусто" "" "$(run_models_parse agy "$FX/agy-mismatch.jsonl" | run_models_mismatch 'не json')"
ex=$(run_models_expected opencode "$O_OK")
eq "expected: пять ролей" 5 "$(printf '%s' "$ex" | jq 'keys | length')"
eq "models merge: пустой вход — null" "$MN" "$(printf '' | run_models_merge)"
mexp_set() { S_MODELS_EXPECTED="$1"; S_MODELS_LINES="$2"; S_MODEL_MISMATCH="${3:-false}"; }
Jc=$(run_summary_json)
sum_set agy "$A_OK" "$(U agy "$FX/agy-ok.jsonl")"; mexp_set "$(run_models_expected agy fixture-model-1)" "$(run_models_parse agy "$FX/agy-ok.jsonl")"
Ja=$(run_summary_json)
eq "summary agy: manager сообщён" '{"expected":"fixture-model-1","actual":"fixture-model-1","calls":null}' "$(printf '%s' "$Ja" | jq -c .models.manager)"
eq "summary agy: analyst.expected — ключ роли" "$AGY_MODEL_ANALYST" "$(printf '%s' "$Ja" | jq -r .models.analyst.expected)"
eq "summary agy: analyst.actual null (реестра нет)" null "$(printf '%s' "$Ja" | jq -c .models.analyst.actual)"
eq "summary agy без реестра: calls — нули" '{"analyst":0,"auditor":0,"implementer":0,"verifier":0}' "$(printf '%s' "$Ja" | jq -c '[.models | to_entries[] | select(.key != "manager") | {key, value: .value.calls}] | from_entries')"
eq "summary agy без реестра: calls менеджера — null" null "$(printf '%s' "$Ja" | jq -c .models.manager.calls)"
# agy: реестр вызовов kit-helper (недоверенный): модель последнего вызова роли и число вызовов
HR="$FX/agy-helpers.jsonl"
eq "models agy-helpers: actual ролей из реестра" '{"manager":"fixture-model-1","analyst":"fixture-model-1","auditor":null,"implementer":"fixture-model-3","verifier":"fixture-model-2"}' "$(run_models_parse agy "$FX/agy-ok.jsonl" "$HR")"
eq "models agy без реестра: помощники null" '{"manager":"fixture-model-1","analyst":null,"auditor":null,"implementer":null,"verifier":null}' "$(run_models_parse agy "$FX/agy-ok.jsonl" "$GARB/нет.jsonl")"
eq "models agy: реестр без событий — менеджер null, помощники из реестра" '{"manager":null,"analyst":"fixture-model-1","auditor":null,"implementer":"fixture-model-3","verifier":"fixture-model-2"}' "$(run_models_parse agy "$GARB/нет.jsonl" "$HR")"
eq "models agy: мусорный реестр — помощники null" '{"manager":"fixture-model-1","analyst":null,"auditor":null,"implementer":null,"verifier":null}' "$(run_models_parse agy "$FX/agy-ok.jsonl" "$GARB/garbage.jsonl")"
LR=$(t_mktmp)/last.jsonl
printf '%s\n' '{"n":1,"role":"implementer","model":"fixture-model-2","code":0}' '{"n":2,"role":"implementer","model":"bad model;x","code":0}' >"$LR"
eq "models agy: невалидная модель в последней записи роли — null" '{"manager":"fixture-model-1","analyst":null,"auditor":null,"implementer":null,"verifier":null}' "$(run_models_parse agy "$FX/agy-ok.jsonl" "$LR")"
eq "calls agy-helpers: число строк по ролям" '{"analyst":1,"auditor":1,"implementer":2,"verifier":1}' "$(run_helpers_calls agy "$HR")"
eq "calls agy: нет файла — нули" '{"analyst":0,"auditor":0,"implementer":0,"verifier":0}' "$(run_helpers_calls agy "$GARB/нет.jsonl")"
eq "calls agy: мусор — нули" '{"analyst":0,"auditor":0,"implementer":0,"verifier":0}' "$(run_helpers_calls agy "$GARB/garbage.jsonl")"
eq "calls opencode: null" '{"analyst":null,"auditor":null,"implementer":null,"verifier":null}' "$(run_helpers_calls opencode "$HR")"
sum_set agy "$A_OK" "$(U agy "$FX/agy-ok.jsonl")"; mexp_set "$(run_models_expected agy fixture-model-1)" "$(run_models_parse agy "$FX/agy-ok.jsonl" "$HR")"
S_CALLS_LINES="$(run_helpers_calls agy "$HR")"$'\n'"$(run_helpers_calls agy "$HR")"
Jh2=$(run_summary_json)
eq "summary agy+реестр: implementer.actual" fixture-model-3 "$(printf '%s' "$Jh2" | jq -r .models.implementer.actual)"
eq "summary agy+реестр: implementer.expected — ключ роли" "$AGY_MODEL_IMPLEMENTER" "$(printf '%s' "$Jh2" | jq -r .models.implementer.expected)"
eq "summary agy+реестр: calls суммируются по кругам" '{"analyst":2,"auditor":2,"implementer":4,"verifier":2}' "$(printf '%s' "$Jh2" | jq -c '[.models | to_entries[] | select(.key != "manager") | {key, value: .value.calls}] | from_entries')"
S_CALLS_LINES=""
S_CALLS_LINES=""
sum_set opencode "$O_OK" "$(U opencode "$FX/opencode-ok.jsonl")"; mexp_set "$(run_models_expected opencode "$O_OK")" "$(run_models_parse opencode "$FX/opencode-ok.jsonl")"
Jo=$(run_summary_json)
eq "summary opencode: все actual null" '[null]' "$(printf '%s' "$Jo" | jq -c '[.models[].actual] | unique')"
has "summary opencode: пометка" "$(printf '%s' "$Jo" | jq -r .models_note)" "не сообщил модель"
eq "summary opencode: null — не ошибка (ready=true)" true "$(printf '%s' "$Jo" | jq .ready)"
for f in agy-mismatch opencode-mismatch; do
  a=${f%-mismatch}
  sum_set "$a" fixture-model-1 "$(U "$a" "$FX/$f.jsonl")"
  ml=$(run_models_parse "$a" "$FX/$f.jsonl"); me=$(run_models_expected "$a" fixture-model-1)
  mm=$(printf '%s\n' "$ml" | run_models_mismatch "$me")
  has "mismatch $a: расхождение у менеджера" " $mm " " manager "
  mexp_set "$me" "$ml" true
  J=$(run_summary_json)
  eq "summary $a-mismatch: ready=false" false "$(printf '%s' "$J" | jq .ready)"
  eq "summary $a-mismatch: actual менеджера — фактическая" fixture-model-9 "$(printf '%s' "$J" | jq -r .models.manager.actual)"
  eq "summary $a-mismatch: expected менеджера — заданная" fixture-model-1 "$(printf '%s' "$J" | jq -r .models.manager.expected)"
done
sum_set agy "$A_OK" ""; S_REASONS="MODEL_MISMATCH"; mexp_set "" "" true
J=$(run_summary_json)
eq "summary: MODEL_MISMATCH в reasons" '["MODEL_MISMATCH"]' "$(printf '%s' "$J" | jq -c .reasons)"
eq "summary: только MODEL_MISMATCH снимает ready" false "$(printf '%s' "$J" | jq .ready)"
sum_set agy "$A_OK" ""; mexp_set "" "" false; J=$(run_summary_json)
eq "summary: без сверки пять ролей с null" "$MN" "$(printf '%s' "$J" | jq -c '[.models | to_entries[] | {key, value: .value.actual}] | from_entries')"
eq "summary: без сверки ready=true" true "$(printf '%s' "$J" | jq .ready)"

finish
