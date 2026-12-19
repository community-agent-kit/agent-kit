#!/usr/bin/env bash
# Unit-тесты ./run.sh bench: разбор аргументов, отказ без --model и по модели до docker, запись bench.jsonl, отчёт,
# web_note из ветки, сравнение в --all. Без Docker и без живых агентов: bench_run_task, probe_quota_fetch и
# probe_images_ok подменены, образцы — tests/fixtures/probe/. Имена моделей — вымышленные (fixture-model-N) или из kit.env.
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
count_tmp() { find "$REAL_ROOT/.tmp" -maxdepth 1 -name 'bench-*' 2>/dev/null | wc -l | tr -d ' '; }

# ---------- bench_parse ----------
( bench_parse agy --model "$A_OK" && [ "$BN_MODE" = one ] && [ "$BN_AGENT" = agy ] && [ "$BN_MODEL" = "$A_OK" ] ) 2>/dev/null; eq "parse: агент с --model" 0 $?
( bench_parse opencode --model "$C_OK" && [ "$BN_MODEL" = "$C_OK" ] ) 2>/dev/null; eq "parse: --model" 0 $?
( bench_parse --model "$C_OK" opencode && [ "$BN_AGENT" = opencode ] ) 2>/dev/null; eq "parse: --model до агента" 0 $?
( bench_parse --all && [ "$BN_MODE" = all ] ) 2>/dev/null; eq "parse: --all" 0 $?
( bench_parse --report && [ "$BN_MODE" = report ] ) 2>/dev/null; eq "parse: --report" 0 $?
for args in "" "agy" "opencode" "zzz" "agy opencode" "--all agy" "--report agy" "--all --report" "agy --model" "agy --model -x" "agy --model a;b" "agy --bogus" "--all --model $A_OK" "--report --model $A_OK"; do
  # shellcheck disable=SC2086
  ( bench_parse $args ) >/dev/null 2>&1
  [ $? -ne 0 ] && pass "parse: отказ «${args}»" || fail "parse: отказ «${args}»"
done

# ---------- отказ по модели и без --model: до docker и без временных файлов ----------
FB=$(t_mktmp)
cat >"$FB/docker" <<EOF2
#!/bin/sh
echo called >>"$FB/marker"
exit 1
EOF2
chmod +x "$FB/docker"
new_state
before=$(count_tmp)
for args in "agy" "agy --model $BAD" "opencode --model $A_OK" "--all --model $A_OK" "--report --model $A_OK"; do
  # shellcheck disable=SC2086
  out=$( (PATH="$FB:$PATH"; cmd_bench $args) 2>&1 )
  rc=$?
  [ "$rc" -ne 0 ] && pass "cmd_bench: отказ «${args}»" || fail "cmd_bench: отказ «${args}»"
done
out=$( (PATH="$FB:$PATH"; cmd_bench agy --model "$BAD") 2>&1 )
has "cmd_bench: причина — список модели" "$out" "не разрешена для агента agy"
has "cmd_bench: подсказка — ключ kit.env" "$out" "AGY_MODELS"
[ ! -e "$FB/marker" ] && pass "cmd_bench: docker не вызывался" || fail "cmd_bench: docker не вызывался"
eq "cmd_bench: временных файлов нет" "$before" "$(count_tmp)"
[ ! -e "$KIT_STATE/bench.jsonl" ] && pass "cmd_bench: bench.jsonl не создан" || fail "cmd_bench: bench.jsonl не создан"
rm -f "$FB/marker"

# ---------- запись bench ----------
probe_images_ok() { return 0; }
BENCH_SUM=""
bench_run_task() { # <агент> <репо> <задача> <модель> <файл>
  local br
  printf '%s|%s\n' "$1" "$4" >"$T_BASE/run-args"
  cp "$BENCH_SUM" "$5"
  br=$(jq -r '.branch // ""' "$5")
  if [ -n "$br" ] && [ -n "${BENCH_WEBTXT:-}" ]; then
    git -C "$2" checkout -q -b "$br" && printf '%s\n' "$BENCH_WEBTXT" >"$2/probe-web.txt" &&
      git -C "$2" add probe-web.txt && git -C "$2" -c user.name=a -c user.email=a@a commit -q -m web
  fi
  return "${BENCH_RC:-0}"
}
probe_quota_fetch() { # <агент> <id>: суффикс id a — до, b — после
  if [ "$1" = agy ]; then
    case "$2" in *a) probe_quota_parse "$FX/usage-agy.jsonl" ;; *) printf '[{"window":"5h","remaining_fraction":0.75}]\n' ;; esac
  else
    printf 'null\n'
  fi
}
new_state
BENCH_SUM="$FX/summary-ok.json"
BENCH_WEBTXT=$'Инструмент: нет\x01\tstep'
nb=$(count_tmp)
out=$(bench_one agy fixture-model-1 2>"$T_BASE/err"); rc=$?
eq "bench_one: код 0" 0 "$rc"
printf '%s' "$out" | jq -e . >/dev/null 2>&1; eq "bench_one: stdout — одна строка JSON" 0 $?
eq "bench_one: одна строка" 1 "$(printf '%s\n' "$out" | wc -l | tr -d ' ')"
eq "bench_one: агент и модель переданы run" "agy|fixture-model-1" "$(cat "$T_BASE/run-args")"
eq "bench_one: agent" agy "$(printf '%s' "$out" | jq -r .agent)"
eq "bench_one: model" fixture-model-1 "$(printf '%s' "$out" | jq -r .model)"
eq "bench_one: model_reported" fixture-model-1 "$(printf '%s' "$out" | jq -r .model_reported)"
eq "bench_one: image_tag" newtag1 "$(printf '%s' "$out" | jq -r .image_tag)"
eq "bench_one: copy" "$(kit_copy_path)" "$(printf '%s' "$out" | jq -r .copy)"
eq "bench_one: passed" true "$(printf '%s' "$out" | jq -r .passed)"
eq "bench_one: seconds" 40 "$(printf '%s' "$out" | jq -r .seconds)"
eq "bench_one: usage" '{"input_tokens":1200,"output_tokens":340,"cache_tokens":50,"reasoning_tokens":7,"cost_usd":0.0123}' "$(printf '%s' "$out" | jq -c .usage)"
eq "bench_one: квота до — окна" 3 "$(printf '%s' "$out" | jq -r '.quota.before | length')"
eq "bench_one: квота после" '[{"window":"5h","remaining_fraction":0.75}]' "$(printf '%s' "$out" | jq -c .quota.after)"
eq "bench_one: egress.denied" '[{"host":"example.com","count":3},{"host":"search.example.org","count":1}]' "$(printf '%s' "$out" | jq -c .egress.denied)"
eq "bench_one: egress.hosts" '["api.example.com"]' "$(printf '%s' "$out" | jq -c .egress.hosts)"
eq "bench_one: web_note из ветки" "Инструмент: нет? step" "$(printf '%s' "$out" | jq -r .web_note)"
eq "bench_one: ts — UTC" 1 "$(printf '%s' "$out" | jq -r '.ts | test("^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9:]{8}Z$") | if . then 1 else 0 end')"
eq "bench_one: reasons" '[]' "$(printf '%s' "$out" | jq -c .reasons)"
err=$(cat "$T_BASE/err")
has "bench_one: строка для чтения — сдана" "$err" "agy fixture-model-1: сдана, 40 с"
has "bench_one: строка — токены" "$err" "1200/340/50/7"
has "bench_one: строка — квота" "$err" "квота 30%→75%"
has "bench_one: строка — отказы egress" "$err" "example.com×3 search.example.org×1"
F="$KIT_STATE/bench.jsonl"
eq "bench.jsonl: права 600" 600 "$(file_mode "$F")"
eq "KIT_STATE: права 700" 700 "$(file_mode "$KIT_STATE")"
eq "bench.jsonl: одна строка" 1 "$(wc -l <"$F" | tr -d ' ')"
eq "bench.jsonl: совпадает со stdout" "$out" "$(cat "$F")"
eq "bench_one: временная папка убрана" "$nb" "$(count_tmp)"
BENCH_WEBTXT=""
BENCH_SUM="$FX/summary-bad.json"
out2=$(bench_one agy "" 2>/dev/null)
eq "bench.jsonl: дозапись, не затирание" 2 "$(wc -l <"$F" | tr -d ' ')"
eq "bench.jsonl: первая строка цела" "$out" "$(head -n 1 "$F")"
eq "bench_one: модель по умолчанию" "по умолчанию агента" "$(printf '%s' "$out2" | jq -r .model)"
eq "bench_one: не сдана" false "$(printf '%s' "$out2" | jq -r .passed)"
eq "bench_one: reasons — белый набор" '["TRY_RED","NO_COMMITS"]' "$(printf '%s' "$out2" | jq -c .reasons)"
eq "bench_one: model_reported — белый набор" "badnamerm-rf" "$(printf '%s' "$out2" | jq -r .model_reported)"
eq "bench_one: токены вне набора — null" '{"input_tokens":null,"output_tokens":null,"cache_tokens":null,"reasoning_tokens":null,"cost_usd":null}' "$(printf '%s' "$out2" | jq -c .usage)"
eq "bench_one: hosts — белый набор" '["ok.example.com"]' "$(printf '%s' "$out2" | jq -c .egress.hosts)"
eq "bench_one: denied — белый набор" '[{"host":"e.example.com","count":4}]' "$(printf '%s' "$out2" | jq -c .egress.denied)"
eq "bench_one: web_note нет — null" null "$(printf '%s' "$out2" | jq -c .web_note)"
BENCH_SUM="$FX/summary-ok.json"
out3=$(bench_one opencode "$C_OK" 2>/dev/null)
eq "bench_one: opencode — квота null" null "$(printf '%s' "$out3" | jq -c .quota.before)"
# сводка пустая или не объект (run упал до сводки): записи нет, код 1, причина в stderr
nbrec=$(wc -l <"$KIT_STATE/bench.jsonl" | tr -d ' ')
nb=$(count_tmp)
BENCH_SUM="$T_BASE/empty.json"; : >"$BENCH_SUM"
out3=$(bench_one opencode "$C_OK" 2>"$T_BASE/err"); rc=$?
eq "bench_one: пустая сводка — код 1" 1 $rc
eq "bench_one: пустая сводка — stdout пуст" "" "$out3"
has "bench_one: пустая сводка — причина в stderr" "$(cat "$T_BASE/err")" "не вернул сводку"
eq "bench_one: пустая сводка — записи нет" "$nbrec" "$(wc -l <"$KIT_STATE/bench.jsonl" | tr -d ' ')"
eq "bench_one: пустая сводка — временная папка убрана" "$nb" "$(count_tmp)"
for bad in '[1,2]' '"текст"' 'не json' 'null'; do
  printf '%s\n' "$bad" >"$BENCH_SUM"
  bench_one opencode "$C_OK" >/dev/null 2>&1; rc=$?
  eq "bench_one: сводка «${bad}» — код 1" 1 $rc
done
eq "bench_one: не-объект — записи нет" "$nbrec" "$(wc -l <"$KIT_STATE/bench.jsonl" | tr -d ' ')"
BENCH_SUM="$FX/summary-ok.json"
BENCH_RC=3
out4=$(bench_one agy "" 2>/dev/null); rc=$?
eq "bench_one: код выхода run не прерывает bench" 0 $rc
eq "bench_one: запись есть" true "$(printf '%s' "$out4" | jq -r .passed)"
BENCH_RC=0
probe_images_ok() { return 1; }
nok "bench_one: нет образов — код 1" bench_one agy ""
probe_images_ok() { return 0; }

# ---------- отчёт ----------
new_state
out=$(bench_report); rc=$?
eq "report: нет файла — код 0" 0 $rc
eq "report: нет файла — текст" "проб нет" "$out"
mkdir -p "$KIT_STATE"; : >"$KIT_STATE/bench.jsonl"
eq "report: пустой файл" "проб нет" "$(bench_report)"
mkrec() { # <агент> <модель> <метка> <сдана> <секунды> [отказы]
  jq -n -c --arg a "$1" --arg m "$2" --arg t "$3" --argjson p "$4" --argjson s "$5" --argjson d "${6:-0}" \
    '{ts:"2026-11-20T10:00:00Z",agent:$a,model:$m,image_tag:$t,passed:$p,seconds:$s,
      usage:{input_tokens:100,output_tokens:20,cache_tokens:null,reasoning_tokens:null,cost_usd:0.5},
      quota:{before:[{window:"a",remaining_fraction:0.9}],after:[{window:"a",remaining_fraction:0.8}]},
      egress:{hosts:[],denied:(if $d > 0 then [{host:"example.com",count:$d}] else [] end)}}'
}
{
  mkrec agy fixture-model-1 old1 false 10 2
  printf 'битая строка {\n'
  mkrec opencode fixture-model-2 old1 true 30
  mkrec agy fixture-model-1 new2 true 20 5
  printf '{"agent":1}\n'
} >"$KIT_STATE/bench.jsonl"
rep=$(bench_report)
eq "report: заголовок + две комбинации" 3 "$(printf '%s\n' "$rep" | wc -l | tr -d ' ')"
agyrow=$(printf '%s\n' "$rep" | grep 'fixture-model-1')
has "report: последняя запись комбинации (метка)" "$agyrow" "new2"
hasnt "report: старая запись комбинации не показана" "$rep" "old1 "$'\n'"agy"
case "$agyrow" in *old1*) fail "report: agy — не старая запись" ;; *) pass "report: agy — не старая запись" ;; esac
has "report: сдана да" "$agyrow" "да"
has "report: токены" "$agyrow" "100/20"
has "report: квота до→после" "$agyrow" "90%→80%"
has "report: стоимость" "$agyrow" "0.5"
has "report: заголовок" "$rep" "метка образов"
has "report: opencode строка" "$rep" "fixture-model-2"

# ---------- web_note ----------
WR=$(t_mktmp)
git init -q "$WR/r" && printf 'x\n' >"$WR/r/x" && git -C "$WR/r" add x && git -C "$WR/r" -c user.name=a -c user.email=a@a commit -q -m i
git -C "$WR/r" checkout -q -b agent/r42 && printf '%s\n' "$(printf 'я%.0s' $(seq 1 400))" >"$WR/r/probe-web.txt" &&
  git -C "$WR/r" add probe-web.txt && git -C "$WR/r" -c user.name=a -c user.email=a@a commit -q -m w
printf '{"branch":"agent/r42"}\n' >"$WR/s1.json"
n=$(bench_web_note "$WR/r" "$WR/s1.json")
eq "web_note: не длиннее 300 символов" 300 "$(printf '%s' "$n" | jq -Rrs 'length')"
printf '{"branch":"agent/r43"}\n' >"$WR/s2.json"
eq "web_note: нет ветки — пусто" "" "$(bench_web_note "$WR/r" "$WR/s2.json")"
printf '{"branch":"../x"}\n' >"$WR/s3.json"
eq "web_note: ветка вне набора — пусто" "" "$(bench_web_note "$WR/r" "$WR/s3.json")"
printf '{"branch":""}\n' >"$WR/s4.json"
eq "web_note: пустая ветка — пусто" "" "$(bench_web_note "$WR/r" "$WR/s4.json")"

# ---------- bench_make_repo и задача ----------
PB_TMP=$(t_mktmp)
bench_make_repo "$PB_TMP/repo"; eq "make_repo: собран" 0 $?
t=$(cat "$PB_TMP/repo/task.md")
has "make_repo: задача demo" "$t" "функция bye"
has "make_repo: шаг про интернет" "$t" "https://example.com"
has "make_repo: файл probe-web.txt" "$t" "probe-web.txt"
eq "make_repo: чистое дерево" "" "$(git -C "$PB_TMP/repo" status --porcelain)"
eq "make_repo: PB_BASE — HEAD" "$(git -C "$PB_TMP/repo" rev-parse HEAD)" "$PB_BASE"
[ -s "$PB_TMP/base.bundle" ] && pass "make_repo: bundle базы" || fail "make_repo: bundle базы"
PB_TMP=""

# ---------- --all ----------
mkfile() { # <агент>
  local f
  f=$(agent_login_host_path "$1")
  mkdir -p "$(dirname "$f")"
  printf '{"t":"fixture"}' >"$f"
  chmod 600 "$f"
}
SUMS=$(t_mktmp)
mk_sum() { # <имя> <ready> <секунды>
  jq -n -c --argjson r "$2" --argjson s "$3" '{ready:$r,seconds:$s,branch:"",reasons:(if $r then [] else ["TRY_RED"] end),usage:{input_tokens:10,output_tokens:5},egress:{hosts:[],denied:[]}}' >"$SUMS/$1.json"
}
bench_run_task() { cp "$SUMS/$1.json" "$5"; }
probe_quota_fetch() { printf 'null\n'; }
run_all() { # печатает вывод; код — в ALL_RC
  ALL_OUT=$(bench_all 2>"$T_BASE/all.err"); ALL_RC=$?
}
new_state; mkfile agy
mk_sum agy true 20
run_all
eq "all: нет базовой — код 0" 0 $ALL_RC
has "all: нет базовой — «сравнивать не с чем»" "$ALL_OUT" "сравнивать не с чем"
has "all: агент без входа пропущен" "$ALL_OUT" "opencode: нет входа (пропущен)"
has "all: opencode пропущен" "$ALL_OUT" "opencode: нет входа (пропущен)"
eq "all: в jsonl одна запись (только агент со входом)" 1 "$(wc -l <"$KIT_STATE/bench.jsonl" | tr -d ' ')"
M="$AGY_MODEL"; MC="$OPENCODE_MODEL"
# базовая из рабочей копии: сдана, 20 секунд
mkrec agy "$M" base1 true 20 >>"$KIT_STATE/bench.jsonl"
run_all
eq "all: не хуже — код 0" 0 $ALL_RC
has "all: не хуже — строка" "$ALL_OUT" "не хуже рабочей копии"
has "all: токены в сравнении" "$ALL_OUT" "токены вх/вых 10/5 против базовых 100/20"
hasnt "all: нет «хуже»" "$ALL_OUT" "новая версия хуже"
mk_sum agy false 20
run_all
eq "all: не сдана — код 3" 3 $ALL_RC
has "all: не сдана — строка" "$ALL_OUT" "новая версия хуже: agy $M: не сдана"
mk_sum agy true 41
run_all
eq "all: секунды вдвое — код 3" 3 $ALL_RC
has "all: секунды — строка" "$ALL_OUT" "новая версия хуже: agy $M: секунды 41 против 20"
mk_sum agy true 40
run_all
eq "all: ровно вдвое — не хуже, код 0" 0 $ALL_RC
# базовая не сдана: по «сдана» хуже быть не может
new_state; mkfile agy
mkrec agy "$M" base1 false 5 >"$KIT_STATE/bench.jsonl"
mk_sum agy false 100
run_all
eq "all: базовая не сдана — не хуже, код 0" 0 $ALL_RC
# метки: совпадающая и wip не считаются базовыми
new_state; mkfile agy
{ mkrec agy "$M" newtag1 true 1; mkrec agy "$M" wip true 1; } >"$KIT_STATE/bench.jsonl"
mk_sum agy false 100
run_all
eq "all: метка копии и wip — не базовые, код 0" 0 $ALL_RC
has "all: нет базовой при совпадающей метке" "$ALL_OUT" "сравнивать не с чем"
eq "bench_baseline: пусто" "" "$(bench_baseline agy "$M")"
{ mkrec agy "$M" base1 true 7; mkrec agy "$M" base2 true 9; mkrec agy "$M" newtag1 true 1; mkrec opencode "$M" base3 true 1; } >"$KIT_STATE/bench.jsonl"
eq "bench_baseline: последняя из рабочей копии" 9 "$(bench_baseline agy "$M" | jq -r .seconds)"
eq "bench_baseline: другая комбинация" "" "$(bench_baseline agy fixture-model-1)"
eq "bench_baseline: при метке wip — последняя не wip (в т. ч. чужая метка)" 1 "$(KIT_IMAGE_TAG=wip bench_baseline agy "$M" | jq -r .seconds)"
# два агента: один хуже — код 3 после всех проб
new_state; mkfile agy; mkfile opencode
{ mkrec agy "$M" base1 true 20; mkrec opencode "$MC" base1 true 20; } >"$KIT_STATE/bench.jsonl"
mk_sum agy false 20
mk_sum opencode true 20
run_all
eq "all: два агента, один хуже — код 3" 3 $ALL_RC
has "all: хуже agy" "$ALL_OUT" "новая версия хуже: agy"
has "all: opencode не хуже" "$ALL_OUT" "opencode $MC: не хуже"
eq "all: обе записи добавлены" 4 "$(wc -l <"$KIT_STATE/bench.jsonl" | tr -d ' ')"
# ни одного входа
new_state
run_all
eq "all: нет входов — код 1" 1 $ALL_RC
has "all: нет входов — пояснение" "$ALL_OUT" "нет агента с сохранённым входом"
[ ! -e "$KIT_STATE/bench.jsonl" ] && pass "all: нет входов — bench.jsonl не создан" || fail "all: нет входов — bench.jsonl не создан"
# run упал до сводки (пустая / не объект): не «хуже», код 1, записи нет
new_state; mkfile agy
mkrec agy "$M" base1 true 20 >"$KIT_STATE/bench.jsonl"
: >"$SUMS/agy.json"
run_all
eq "all: пустая сводка — код 1" 1 $ALL_RC
hasnt "all: пустая сводка — не «хуже»" "$ALL_OUT" "новая версия хуже"
has "all: пустая сводка — проба не выполнена" "$ALL_OUT" "agy: проба не выполнена"
eq "all: пустая сводка — записи нет" 1 "$(wc -l <"$KIT_STATE/bench.jsonl" | tr -d ' ')"
printf '[1]\n' >"$SUMS/agy.json"
run_all
eq "all: сводка не объект — код 1" 1 $ALL_RC
# код 3 приоритетнее инфраструктурного сбоя
new_state; mkfile agy; mkfile opencode
{ mkrec agy "$M" base1 true 20; mkrec opencode "$MC" base1 true 20; } >"$KIT_STATE/bench.jsonl"
mk_sum agy false 20
: >"$SUMS/opencode.json"
run_all
eq "all: хуже и сбой — код 3" 3 $ALL_RC
has "all: хуже и сбой — сбой отмечен" "$ALL_OUT" "opencode: проба не выполнена"
# проба не выполнена (нет образов) — код 1
new_state; mkfile agy
probe_images_ok() { return 1; }
run_all
eq "all: проба не выполнена — код 1" 1 $ALL_RC
probe_images_ok() { return 0; }

finish
