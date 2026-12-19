#!/usr/bin/env bash
# Unit-тесты живой строки ролей: KIT_ROLE_LINE в kit.env и KIT_LOAD_KEYS,
# run_role_active, run_role_line, фоновый опрос в run_progress_start / run_progress_stop (tty и non-tty).
# Без Docker и сети.
# shellcheck disable=SC2016,SC2034,SC2154
set -uo pipefail
# shellcheck source=tests/harness.sh
. "$(dirname "${BASH_SOURCE[0]}")/harness.sh"
REAL_ROOT="$T_ROOT"
# shellcheck source=run.sh
. "$REAL_ROOT/run.sh"
trap t_cleanup_tmps EXIT
kit_load

# ---------- B1: KIT_ROLE_LINE в kit.env и KIT_LOAD_KEYS ----------
case " $KIT_LOAD_KEYS " in
  *" KIT_ROLE_LINE "*) pass "KIT_ROLE_LINE в KIT_LOAD_KEYS" ;;
  *) fail "KIT_ROLE_LINE в KIT_LOAD_KEYS" ;;
esac
eq "kit.env: KIT_ROLE_LINE=on" "on" "$(kit_env_get "$REAL_ROOT/kit.env" KIT_ROLE_LINE)"
eq "kit_load: KIT_ROLE_LINE=on" "on" "${KIT_ROLE_LINE:-}"

D=$(t_mktmp)

# ---------- B2: run_role_active ----------
nok "active: opencode -> код 1" run_role_active opencode "$D/no-start.jsonl" "$D/no-done.jsonl"
nok "active: нет helpers-start.jsonl -> код 1" run_role_active agy "$D/no-start.jsonl" "$D/no-done.jsonl"

mkdir -p "$D/sym"
printf '{"n":1,"role":"analyst"}\n' >"$D/sym/real-start.jsonl"
ln -s "$D/sym/real-start.jsonl" "$D/sym/link-start.jsonl"
nok "active: симлинк helpers-start.jsonl -> код 1" run_role_active agy "$D/sym/link-start.jsonl" "$D/sym/no-done.jsonl"

printf '{"n":1,"role":"analyst"}\n' >"$D/sym/real-done.jsonl"
ln -s "$D/sym/real-done.jsonl" "$D/sym/link-done.jsonl"
r=$(run_role_active agy "$D/sym/real-start.jsonl" "$D/sym/link-done.jsonl"); rc=$?
eq "active: симлинк helpers.jsonl игнорируется (код 0)" 0 "$rc"
eq "active: симлинк helpers.jsonl игнорируется -> analyst" "analyst" "$r"

# гонка сторожа: .seen-helpers.jsonl есть, helpers.jsonl отсутствует
mkdir -p "$D/race/guard"
: >"$D/race/guard/.seen-helpers.jsonl"
printf '{"n":1,"role":"analyst"}\n' >"$D/race/guard/helpers-start.jsonl"
nok "active: гонка сторожа (.seen-helpers.jsonl без helpers.jsonl) -> код 1" \
  run_role_active agy "$D/race/guard/helpers-start.jsonl" "$D/race/guard/helpers.jsonl" "$D/race/guard"

# пустой файл старта -> код 1
: >"$D/empty-start.jsonl"
nok "active: пустой helpers-start.jsonl -> код 1" run_role_active agy "$D/empty-start.jsonl" "$D/no-done.jsonl"

# старт первого помощника
mkdir -p "$D/flow"
printf '{"n":1,"role":"analyst"}\n' >"$D/flow/helpers-start.jsonl"
r=$(run_role_active agy "$D/flow/helpers-start.jsonl" "$D/flow/helpers.jsonl"); rc=$?
eq "active: первый помощник -> код 0" 0 "$rc"
eq "active: первый помощник -> analyst" "analyst" "$r"

# смена роли: n:1 завершился, n:2 implementer стартовал
printf '{"n":1,"role":"analyst"}\n' >"$D/flow/helpers.jsonl"
printf '{"n":2,"role":"implementer"}\n' >>"$D/flow/helpers-start.jsonl"
r=$(run_role_active agy "$D/flow/helpers-start.jsonl" "$D/flow/helpers.jsonl"); rc=$?
eq "active: смена роли -> implementer" "implementer" "$r"

# завершение всех -> manager
printf '{"n":2,"role":"implementer"}\n' >>"$D/flow/helpers.jsonl"
r=$(run_role_active agy "$D/flow/helpers-start.jsonl" "$D/flow/helpers.jsonl"); rc=$?
eq "active: все завершены -> manager" "manager" "$r"

# параллельные помощники: n:3 analyst, n:4 implementer, завершение n:4 -> analyst
mkdir -p "$D/par"
printf '{"n":1,"role":"analyst"}\n{"n":2,"role":"implementer"}\n' >"$D/par/helpers-start.jsonl"
printf '{"n":2,"role":"implementer"}\n' >"$D/par/helpers.jsonl"
r=$(run_role_active agy "$D/par/helpers-start.jsonl" "$D/par/helpers.jsonl"); rc=$?
eq "active: параллельные, завершён последний -> analyst" "analyst" "$r"

# мусор, не-JSON, неизвестная роль, инъекции -> отбрасываются
mkdir -p "$D/junk"
printf 'не json\n[1,2]\n{"n":1,"role":"evil$(id)"}\n{"n":2,"role":"`uname`"}\n{"n":"x","role":"analyst"}\n{"n":3,"role":"verifier\r\033[31m"}\n' >"$D/junk/helpers-start.jsonl"
nok "active: только мусор и чужие роли -> код 1" run_role_active agy "$D/junk/helpers-start.jsonl" "$D/junk/helpers.jsonl"

printf '{"n":4,"role":"verifier"}\n' >>"$D/junk/helpers-start.jsonl"
printf 'bad json\n{"n":"bad"}\n' >"$D/junk/helpers.jsonl"
r=$(run_role_active agy "$D/junk/helpers-start.jsonl" "$D/junk/helpers.jsonl"); rc=$?
eq "active: среди мусора валидный verifier -> код 0" 0 "$rc"
eq "active: среди мусора валидный verifier" "verifier" "$r"
hasnt "active: нет \$(" "$r" '$('
hasnt "active: нет обратной кавычки" "$r" '`'

# ---------- B2: run_role_line ----------
r=$(run_role_line "" analyst 0 1); rc=$?
eq "line: первый помощник -> код 0" 0 "$rc"
eq "line: первый помощник без стрелки" "роль: analyst · круг 1 · 0 мин" "$r"

r=$(run_role_line analyst implementer 3 1); rc=$?
eq "line: смена роли -> код 0" 0 "$rc"
eq "line: смена роли со стрелкой" "роль: analyst → implementer · круг 1 · 3 мин" "$r"

r=$(run_role_line implementer manager 4 2); rc=$?
eq "line: возврат к manager" "роль: implementer → manager · круг 2 · 4 мин" "$r"

nok "line: повтор той же роли -> код 1" run_role_line implementer implementer 2 1
nok "line: неизвестная cur_role -> код 1" run_role_line analyst evil 1 1
nok "line: пустая cur_role -> код 1" run_role_line analyst "" 1 1
nok "line: неизвестная prev_role -> код 1" run_role_line evil analyst 1 1

r=$(run_role_line "" auditor "abc" "9999999999")
eq "line: санитизация нечисловых min и длинных rnd -> 0" "роль: auditor · круг 0 · 0 мин" "$r"

# ---------- B3: run_progress_start / run_progress_stop ----------
# non-tty: каждая смена роли — отдельная строка с \n, без \r и \033; повтор той же роли не даёт строки
_run_is_tty() { return 1; }
KIT_MODEL_GUARD_EVERY=1s
KIT_PROGRESS_EVERY=120s
KIT_ROLE_LINE=on

mkdir -p "$D/it-nontty/work"
TICK_FILE="$D/it-nontty/tick"
printf '0\n' >"$TICK_FILE"
run_fetch_file() {
  local src_path="$2" dst_dir="$3" t
  t=$(cat "$TICK_FILE" 2>/dev/null || printf '0')
  case "$src_path" in
    /work/out/helpers-start.jsonl)
      t=$((t + 1))
      printf '%s\n' "$t" >"$TICK_FILE"
      case "$t" in
        1) printf '{"n":1,"role":"analyst"}\n' >"$dst_dir/helpers-start.jsonl" ;;
        2) printf '{"n":1,"role":"analyst"}\n{"n":2,"role":"analyst"}\n' >"$dst_dir/helpers-start.jsonl" ;;
        3) printf '{"n":1,"role":"analyst"}\n{"n":2,"role":"analyst"}\n{"n":3,"role":"implementer"}\n' >"$dst_dir/helpers-start.jsonl" ;;
        *) printf '{"n":1,"role":"analyst"}\n{"n":2,"role":"analyst"}\n{"n":3,"role":"implementer"}\n' >"$dst_dir/helpers-start.jsonl" ;;
      esac
      return 0 ;;
    /work/out/helpers.jsonl)
      case "$t" in
        1) : >"$dst_dir/helpers.jsonl" ;;
        2) printf '{"n":1,"role":"analyst"}\n' >"$dst_dir/helpers.jsonl" ;;
        3) printf '{"n":1,"role":"analyst"}\n{"n":2,"role":"analyst"}\n' >"$dst_dir/helpers.jsonl" ;;
        *) printf '{"n":1,"role":"analyst"}\n{"n":2,"role":"analyst"}\n{"n":3,"role":"implementer"}\n' >"$dst_dir/helpers.jsonl" ;;
      esac
      return 0 ;;
    /work/out/events.jsonl)
      : >"$dst_dir/events.jsonl"
      return 0 ;;
  esac
  return 1
}

t0=$(date +%s)
run_progress_start CID agy 1 "$t0" "$D/it-nontty/work" 2>"$D/it-nontty/err.log"
sleep 5
run_progress_stop 2>>"$D/it-nontty/err.log"

err=$(cat "$D/it-nontty/err.log")
has "non-tty: есть старт analyst" "$err" "роль: analyst · круг 1 ·"
has "non-tty: есть смена analyst → implementer" "$err" "роль: analyst → implementer · круг 1 ·"
has "non-tty: есть возврат implementer → manager" "$err" "роль: implementer → manager · круг 1 ·"
hasnt "non-tty: нет дубля analyst → analyst" "$err" "analyst → analyst"
if printf '%s' "$err" | LC_ALL=C grep -q $'[\r\033]'; then
  fail "non-tty: без \\r и \\033"
else
  pass "non-tty: без \\r и \\033"
fi

# tty: \r\033[K, закрытие \n перед «ход: ...» и при run_progress_stop
_run_is_tty() { return 0; }
KIT_MODEL_GUARD_EVERY=1s
KIT_PROGRESS_EVERY=2s
KIT_ROLE_LINE=on

mkdir -p "$D/it-tty/work"
printf '0\n' >"$D/it-tty/tick"
run_fetch_file() {
  local src_path="$2" dst_dir="$3" t
  t=$(cat "$D/it-tty/tick" 2>/dev/null || printf '0')
  case "$src_path" in
    /work/out/helpers-start.jsonl)
      t=$((t + 1))
      printf '%s\n' "$t" >"$D/it-tty/tick"
      if [ "$t" -le 1 ]; then
        printf '{"n":1,"role":"analyst"}\n' >"$dst_dir/helpers-start.jsonl"
      else
        printf '{"n":1,"role":"analyst"}\n{"n":2,"role":"implementer"}\n' >"$dst_dir/helpers-start.jsonl"
      fi
      return 0 ;;
    /work/out/helpers.jsonl)
      if [ "$t" -le 1 ]; then
        : >"$dst_dir/helpers.jsonl"
      else
        printf '{"n":1,"role":"analyst"}\n' >"$dst_dir/helpers.jsonl"
      fi
      return 0 ;;
    /work/out/events.jsonl)
      : >"$dst_dir/events.jsonl"
      return 0 ;;
  esac
  return 1
}

t0=$(date +%s)
run_progress_start CID agy 1 "$t0" "$D/it-tty/work" 2>"$D/it-tty/err.log"
sleep 4
run_progress_stop 2>>"$D/it-tty/err.log"

if LC_ALL=C grep -q $'\r\033\\[Kроль: analyst' "$D/it-tty/err.log"; then
  pass "tty: есть \\r\\033[K перед живой строкой"
else
  fail "tty: нет \\r\\033[K перед живой строкой"
fi
if LC_ALL=C grep -q $'\nход: ' "$D/it-tty/err.log"; then
  pass "tty: живая строка закрыта \\n перед «ход: »"
else
  fail "tty: живая строка не закрыта \\n перед «ход: »"
fi
if [ "$(tail -c 1 "$D/it-tty/err.log" | wc -l)" -eq 1 ]; then
  pass "tty: вывод завершается переводом строки после run_progress_stop"
else
  fail "tty: вывод не завершается переводом строки после run_progress_stop"
fi

# KIT_ROLE_LINE=off: живых строк нет
_run_is_tty() { return 1; }
KIT_PROGRESS_EVERY=1s
KIT_ROLE_LINE=off
mkdir -p "$D/it-off/work"
run_fetch_file() {
  case "$2" in
    /work/out/helpers-start.jsonl) printf '{"n":1,"role":"analyst"}\n' >"$3/helpers-start.jsonl" ;;
    /work/out/helpers.jsonl) : >"$3/helpers.jsonl" ;;
    /work/out/events.jsonl) : >"$3/events.jsonl" ;;
  esac
  return 0
}
t0=$(date +%s)
run_progress_start CID agy 1 "$t0" "$D/it-off/work" 2>"$D/it-off/err.log"
sleep 2
run_progress_stop 2>>"$D/it-off/err.log"
err_off=$(cat "$D/it-off/err.log")
has "KIT_ROLE_LINE=off: печатается ход" "$err_off" "ход:"
hasnt "KIT_ROLE_LINE=off: нет живых строк роль:" "$err_off" "роль:"

# agent=opencode при KIT_ROLE_LINE=on: живых строк нет
KIT_ROLE_LINE=on
mkdir -p "$D/it-oc/work"
t0=$(date +%s)
run_progress_start CID opencode 1 "$t0" "$D/it-oc/work" 2>"$D/it-oc/err.log"
sleep 2
run_progress_stop 2>>"$D/it-oc/err.log"
err_oc=$(cat "$D/it-oc/err.log")
has "opencode: печатается ход" "$err_oc" "ход:"
hasnt "opencode: нет живых строк роль:" "$err_oc" "роль:"

# переиспользование $dir/guard: run_fetch_file не вызывается
KIT_PROGRESS_EVERY=120s
KIT_MODEL_GUARD_EVERY=1s
KIT_ROLE_LINE=on
mkdir -p "$D/it-guard/work/guard"
printf '{"n":1,"role":"auditor"}\n' >"$D/it-guard/work/guard/helpers-start.jsonl"
: >"$D/it-guard/work/guard/helpers.jsonl"
: >"$D/it-guard/work/guard/events.jsonl"
FETCH_CALLED="$D/it-guard/fetch-called"
run_fetch_file() {
  : >"$FETCH_CALLED"
  return 0
}
t0=$(date +%s)
run_progress_start CID agy 1 "$t0" "$D/it-guard/work" 2>"$D/it-guard/err.log"
sleep 2
run_progress_stop 2>>"$D/it-guard/err.log"
err_g=$(cat "$D/it-guard/err.log")
has "guard-reuse: живая строка напечатана из \$dir/guard" "$err_g" "роль: auditor · круг 1 ·"
if [ ! -e "$FETCH_CALLED" ]; then
  pass "guard-reuse: run_fetch_file не вызывался"
else
  fail "guard-reuse: run_fetch_file был вызван"
fi

# ---------- синхронизация роли в строке хода ----------
# 1. Прямая проверка run_progress_line с 6-м аргументом role_override
mkdir -p "$D/pl"
printf '{"n":1,"role":"analyst"}\n{"n":2,"role":"analyst"}\n' >"$D/pl/helpers.jsonl"
r=$(run_progress_line agy "" 3 1 "$D/pl/helpers.jsonl" "implementer")
eq "progress_line: role_override перекрывает роль при сохранении cnt" \
  "ход: 3 мин · круг 1 · роль implementer · помощников 2" "$r"
r=$(run_progress_line agy "" 3 1 "$D/pl/helpers.jsonl" "evil")
eq "progress_line: невалидный role_override сбрасывается в manager" \
  "ход: 3 мин · круг 1 · роль manager · помощников 2" "$r"
r=$(run_progress_line agy "" 3 1 "$D/pl/helpers.jsonl")
eq "progress_line: без role_override берётся роль из helpers.jsonl" \
  "ход: 3 мин · круг 1 · роль analyst · помощников 2" "$r"

# 2a. run_progress_start (KIT_ROLE_LINE=on, agy): активный помощник implementer, завершён analyst
_run_is_tty() { return 1; }
KIT_MODEL_GUARD_EVERY=1s
KIT_PROGRESS_EVERY=1s
KIT_ROLE_LINE=on
mkdir -p "$D/it-sync-act/work"
run_fetch_file() {
  case "$2" in
    /work/out/helpers-start.jsonl)
      printf '{"n":1,"role":"analyst"}\n{"n":2,"role":"implementer"}\n' >"$3/helpers-start.jsonl" ;;
    /work/out/helpers.jsonl)
      printf '{"n":1,"role":"analyst"}\n' >"$3/helpers.jsonl" ;;
    /work/out/events.jsonl) : >"$3/events.jsonl" ;;
  esac
  return 0
}
t0=$(date +%s)
run_progress_start CID agy 1 "$t0" "$D/it-sync-act/work" 2>"$D/it-sync-act/err.log"
sleep 2
run_progress_stop 2>>"$D/it-sync-act/err.log"
err_sa=$(cat "$D/it-sync-act/err.log")
has "sync-active: живая строка показывает implementer" "$err_sa" "роль: implementer · круг 1 ·"
has "sync-active: строка ход содержит роль implementer · помощников 1" "$err_sa" "роль implementer · помощников 1"

# 2b. run_progress_start (KIT_ROLE_LINE=on, agy): завершение всех помощников -> manager · помощников 2
mkdir -p "$D/it-sync-done/work"
printf '0\n' >"$D/it-sync-done/tick"
run_fetch_file() {
  local src_path="$2" dst_dir="$3" t
  t=$(cat "$D/it-sync-done/tick" 2>/dev/null || printf '0')
  case "$src_path" in
    /work/out/helpers-start.jsonl)
      t=$((t + 1))
      printf '%s\n' "$t" >"$D/it-sync-done/tick"
      printf '{"n":1,"role":"analyst"}\n{"n":2,"role":"implementer"}\n' >"$dst_dir/helpers-start.jsonl" ;;
    /work/out/helpers.jsonl)
      if [ "$t" -le 1 ]; then
        printf '{"n":1,"role":"analyst"}\n' >"$dst_dir/helpers.jsonl"
      else
        printf '{"n":1,"role":"analyst"}\n{"n":2,"role":"implementer"}\n' >"$dst_dir/helpers.jsonl"
      fi ;;
    /work/out/events.jsonl) : >"$dst_dir/events.jsonl" ;;
  esac
  return 0
}
t0=$(date +%s)
run_progress_start CID agy 1 "$t0" "$D/it-sync-done/work" 2>"$D/it-sync-done/err.log"
sleep 3
run_progress_stop 2>>"$D/it-sync-done/err.log"
err_sd=$(cat "$D/it-sync-done/err.log")
has "sync-done: живая строка переходит в manager" "$err_sd" "роль: implementer → manager · круг 1 ·"
has "sync-done: строка ход содержит роль manager · помощников 2" "$err_sd" "роль manager · помощников 2"

# 2c. run_progress_start (KIT_ROLE_LINE=on, agy): до первого помощника -> manager · помощников 0
mkdir -p "$D/it-sync-empty/work"
run_fetch_file() {
  case "$2" in
    /work/out/helpers-start.jsonl) : >"$3/helpers-start.jsonl" ;;
    /work/out/helpers.jsonl) : >"$3/helpers.jsonl" ;;
    /work/out/events.jsonl) : >"$3/events.jsonl" ;;
  esac
  return 0
}
t0=$(date +%s)
run_progress_start CID agy 1 "$t0" "$D/it-sync-empty/work" 2>"$D/it-sync-empty/err.log"
sleep 2
run_progress_stop 2>>"$D/it-sync-empty/err.log"
err_se=$(cat "$D/it-sync-empty/err.log")
has "sync-empty: строка ход содержит роль manager · помощников 0" "$err_se" "роль manager · помощников 0"

# 3. Переиспользование $dir/guard с тиком KIT_PROGRESS_EVERY=1s и имитацией гонки сторожа
mkdir -p "$D/it-guard-race/work/guard"
printf '{"n":1,"role":"implementer"}\n' >"$D/it-guard-race/work/guard/helpers-start.jsonl"
: >"$D/it-guard-race/work/guard/helpers.jsonl"
: >"$D/it-guard-race/work/guard/events.jsonl"
run_fetch_file() { return 0; }
t0=$(date +%s)
run_progress_start CID agy 1 "$t0" "$D/it-guard-race/work" 2>"$D/it-guard-race/err.log"
sleep 2
rm -f "$D/it-guard-race/work/guard/helpers.jsonl"
: >"$D/it-guard-race/work/guard/.seen-helpers.jsonl"
sleep 2
run_progress_stop 2>>"$D/it-guard-race/err.log"
err_gr=$(cat "$D/it-guard-race/err.log")
has "guard-race: живая строка зафиксировала implementer" "$err_gr" "роль: implementer · круг 1 ·"
has "guard-race: строка ход содержит роль implementer · помощников 0" "$err_gr" "роль implementer · помощников 0"
hasnt "guard-race: строка ход не сбрасывает роль в manager" "$err_gr" "роль manager"

# 4. KIT_ROLE_LINE=off (agy) с helpers-start (implementer) и helpers (analyst)
KIT_ROLE_LINE=off
KIT_PROGRESS_EVERY=1s
mkdir -p "$D/it-off-sync/work"
run_fetch_file() {
  case "$2" in
    /work/out/helpers-start.jsonl)
      printf '{"n":1,"role":"analyst"}\n{"n":2,"role":"implementer"}\n' >"$3/helpers-start.jsonl" ;;
    /work/out/helpers.jsonl)
      printf '{"n":1,"role":"analyst"}\n' >"$3/helpers.jsonl" ;;
    /work/out/events.jsonl) : >"$3/events.jsonl" ;;
  esac
  return 0
}
t0=$(date +%s)
run_progress_start CID agy 1 "$t0" "$D/it-off-sync/work" 2>"$D/it-off-sync/err.log"
sleep 2
run_progress_stop 2>>"$D/it-off-sync/err.log"
err_os=$(cat "$D/it-off-sync/err.log")
hasnt "off-sync: нет живых строк роль:" "$err_os" "роль:"
has "off-sync: строка ход показывает прежнюю роль analyst · помощников 1" "$err_os" "роль analyst · помощников 1"

# 5. opencode при KIT_ROLE_LINE=on: короткая строка хода без роль и помощников
KIT_ROLE_LINE=on
KIT_PROGRESS_EVERY=1s
mkdir -p "$D/it-oc-short/work"
t0=$(date +%s)
run_progress_start CID opencode 1 "$t0" "$D/it-oc-short/work" 2>"$D/it-oc-short/err.log"
sleep 2
run_progress_stop 2>>"$D/it-oc-short/err.log"
err_ocs=$(cat "$D/it-oc-short/err.log")
has "opencode-short: строка ход короткая (ход: 0 мин · круг 1)" "$err_ocs" "ход: 0 мин · круг 1"
hasnt "opencode-short: нет слова роль" "$err_ocs" "роль"
hasnt "opencode-short: нет слова помощников" "$err_ocs" "помощников"

finish
