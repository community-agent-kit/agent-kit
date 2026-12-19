#!/usr/bin/env bash
# Unit-тесты запускателя тестов tests/run.sh (задача 008):
# таймауты, сигналы TERM/INT, добивание группы процессов без pgrep, регрессия нормального прогона.
set -uo pipefail
# shellcheck source=tests/harness.sh
. "$(dirname "${BASH_SOURCE[0]}")/harness.sh"

WORK=""
CUR_RPID=""
CUR_MINI_WD=""

kill_pid_force() {
  local p="$1"
  case "$p" in ''|*[!0-9]*|0|1) return 0 ;; esac
  if [ "$p" = "$$" ]; then return 0; fi
  kill -s KILL -- -"$p" 2>/dev/null || true
  kill -s KILL "$p" 2>/dev/null || true
}

cleanup_state_pids() {
  local dir="$1" f p
  [ -d "$dir" ] || return 0
  for f in "$dir"/*.pid; do
    [ -f "$f" ] || continue
    IFS= read -r p <"$f" || true
    kill_pid_force "$p"
  done
}

unit_cleanup() {
  local d
  trap - EXIT
  trap '' INT TERM HUP
  kill_pid_force "$CUR_MINI_WD"
  kill_pid_force "$CUR_RPID"
  if [ -n "$WORK" ] && [ -d "$WORK" ]; then
    for d in "$WORK"/s*; do
      cleanup_state_pids "$d"
    done
  fi
  t_cleanup_tmps
}

trap unit_cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

WORK=$(t_mktmp)
FAKE_ROOT="$WORK/repo"
PGREP_LOG="$WORK/pgrep.log"
PS_LOG="$WORK/ps.log"
mkdir -p "$FAKE_ROOT/tests" "$FAKE_ROOT/.tmp" "$WORK/bin"
cp "$T_ROOT/tests/run.sh" "$FAKE_ROOT/tests/run.sh"
chmod 755 "$FAKE_ROOT/tests/run.sh"

# Канарейка отсутствия pgrep: любая попытка вызвать pgrep пишется в лог и завершается с кодом 127.
cat >"$WORK/bin/pgrep" <<PG
#!/bin/sh
printf 'pgrep called: %s\n' "\$*" >>'$PGREP_LOG'
exit 127
PG
chmod 755 "$WORK/bin/pgrep"

# Канарейка отсутствия ps на Linux (где доступен /proc/self/stat): на macOS не создаётся.
if [ -r /proc/self/stat ]; then
  cat >"$WORK/bin/ps" <<PS
#!/bin/sh
printf 'ps called: %s\n' "\$*" >>'$PS_LOG'
exit 127
PS
  chmod 755 "$WORK/bin/ps"
fi

STUB="$FAKE_ROOT/tests/unit_stub.sh"

reset_env() {
  : >"$PGREP_LOG"
  : >"$PS_LOG"
  rm -rf "$FAKE_ROOT/.tmp"
  mkdir -p "$FAKE_ROOT/.tmp"
  rm -f "$STUB" "$FAKE_ROOT"/tests/unit_*.sh
}

pid_is_alive() {
  local p="$1" line="" rest="" state="" tab=$'\t'
  case "$p" in ''|*[!0-9]*|0) return 1 ;; esac
  kill -0 "$p" 2>/dev/null || return 1
  if [ -r /proc/self/stat ]; then
    { IFS= read -r line <"/proc/$p/stat"; } 2>/dev/null || return 1
    case "$line" in *') '*) ;; *) return 0 ;; esac
    rest="${line##*) }"
    state="${rest%% *}"
    case "$state" in ''|Z|X|x) return 1 ;; esac
    return 0
  fi
  if command -v ps >/dev/null 2>&1; then
    state=$(ps -o stat= -p "$p" 2>/dev/null) || return 1
    while :; do
      case "$state" in
        ' '*) state="${state# }" ;;
        "$tab"*) state="${state#"$tab"}" ;;
        *) break ;;
      esac
    done
    case "$state" in ''|Z*|X*) return 1 ;; esac
    return 0
  fi
  return 0
}

read_valid_pid() {
  local f="$1" p=""
  [ -f "$f" ] || return 1
  IFS= read -r p <"$f" || true
  case "$p" in ''|*[!0-9]*|0|1) return 1 ;; esac
  printf '%s\n' "$p"
}

check_pid_alive() {
  local label="$1" f="$2" p
  if ! p=$(read_valid_pid "$f"); then
    fail "$label: некорректный PID-файл $(basename "$f")"
    return 1
  fi
  if pid_is_alive "$p"; then
    pass "$label: процесс $p жив до сигнала"
  else
    fail "$label: процесс $p не жив до сигнала"
  fi
}

check_pid_dead() {
  local label="$1" f="$2" p line="" rest="" state="" extra=""
  if ! p=$(read_valid_pid "$f"); then
    fail "$label: некорректный PID-файл $(basename "$f")"
    return 1
  fi
  if pid_is_alive "$p"; then
    if [ -r "/proc/$p/stat" ]; then
      if { IFS= read -r line <"/proc/$p/stat"; } 2>/dev/null; then
        case "$line" in
          *') '*)
            rest="${line##*) }"
            state="${rest%% *}"
            if [ -n "$state" ]; then extra=" (state=$state)"; fi
            ;;
        esac
      fi
    fi
    fail "$label: процесс $p ещё жив$extra"
  else
    pass "$label: процесс $p завершён"
  fi
}

check_no_pgrep() {
  local label="$1"
  if [ -s "$PGREP_LOG" ]; then
    fail "$label: вызывался pgrep ($(head -n 1 "$PGREP_LOG"))"
  elif [ -r /proc/self/stat ] && [ -s "$PS_LOG" ]; then
    fail "$label: вызывался ps на Linux ($(head -n 1 "$PS_LOG"))"
  else
    pass "$label: pgrep не вызывался"
  fi
}

check_fake_tmp_empty() {
  local label="$1" leftover
  leftover=$(ls -A "$FAKE_ROOT/.tmp" 2>/dev/null || true)
  if [ -z "$leftover" ]; then
    pass "$label: .tmp пуст"
  else
    fail "$label: в .tmp остались файлы ($leftover)"
  fi
}

wait_for_ready() {
  local ready_file="$1" rpid="$2" i=0
  while [ "$i" -lt 60 ]; do
    if [ -f "$ready_file" ]; then
      return 0
    fi
    if ! pid_is_alive "$rpid"; then
      return 1
    fi
    LC_ALL=C sleep 0.05 2>/dev/null || sleep 1
    i=$((i + 1))
  done
  return 1
}

# === Сценарий 1а: таймаут (1 с) с обычным скриптом, прямым потомком, осиротевшим внуком и упрямым потомком ===
reset_env
S1A="$WORK/s1a"
mkdir -p "$S1A"
cat >"$STUB" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$$" >"$STUB_STATE/stub.pid"
sleep 60 </dev/null >/dev/null 2>&1 &
printf '%s\n' "$!" >"$STUB_STATE/child.pid"
( sleep 60 </dev/null >/dev/null 2>&1 & printf '%s\n' "$!" >"$STUB_STATE/orphan.pid" )
"$BASH" -c 'trap "" TERM; printf "%s\n" "$$" >"$1"; exec sleep 60' _ "$STUB_STATE/stubborn.pid" </dev/null >/dev/null 2>&1 &
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
  if [ -s "$STUB_STATE/orphan.pid" ] && [ -s "$STUB_STATE/stubborn.pid" ]; then
    break
  fi
  LC_ALL=C sleep 0.05 2>/dev/null || sleep 1
done
: >"$STUB_STATE/ready"
sleep 60
EOF
chmod 755 "$STUB"

OUT1A="$S1A/out.txt"
if STUB_STATE="$S1A" PATH="$WORK/bin:$PATH" KIT_TEST_TIMEOUT=1 "$BASH" "$FAKE_ROOT/tests/run.sh" unit </dev/null >"$OUT1A" 2>&1; then
  RC1A=0
else
  RC1A=$?
fi
TXT1A=$(cat "$OUT1A")
if [ "$RC1A" -ne 0 ]; then pass "1а: ненулевой код возврата ($RC1A)"; else fail "1а: ожидался ненулевой код возврата, получено 0"; fi
has "1а: сообщение о таймауте в выводе" "$TXT1A" "FAIL: unit_stub.sh не завершился за 1 с (KIT_TEST_TIMEOUT), прерван"
check_pid_dead "1а stub" "$S1A/stub.pid"
check_pid_dead "1а child" "$S1A/child.pid"
check_pid_dead "1а orphan" "$S1A/orphan.pid"
check_pid_dead "1а stubborn" "$S1A/stubborn.pid"
check_no_pgrep "1а"
check_fake_tmp_empty "1а"
cleanup_state_pids "$S1A"

# === Сценарий 1б: таймаут (1 с) с упрямым скриптом (trap '' TERM) и прямым потомком ===
reset_env
S1B="$WORK/s1b"
mkdir -p "$S1B"
cat >"$STUB" <<'EOF'
#!/usr/bin/env bash
trap '' TERM
printf '%s\n' "$$" >"$STUB_STATE/stub.pid"
sleep 60 </dev/null >/dev/null 2>&1 &
printf '%s\n' "$!" >"$STUB_STATE/child.pid"
: >"$STUB_STATE/ready"
sleep 60
EOF
chmod 755 "$STUB"

OUT1B="$S1B/out.txt"
if STUB_STATE="$S1B" PATH="$WORK/bin:$PATH" KIT_TEST_TIMEOUT=1 "$BASH" "$FAKE_ROOT/tests/run.sh" unit </dev/null >"$OUT1B" 2>&1; then
  RC1B=0
else
  RC1B=$?
fi
TXT1B=$(cat "$OUT1B")
if [ "$RC1B" -ne 0 ]; then pass "1б: ненулевой код возврата ($RC1B)"; else fail "1б: ожидался ненулевой код возврата, получено 0"; fi
has "1б: сообщение о таймауте в выводе" "$TXT1B" "FAIL: unit_stub.sh не завершился за 1 с (KIT_TEST_TIMEOUT), прерван"
check_pid_dead "1б stub" "$S1B/stub.pid"
check_pid_dead "1б child" "$S1B/child.pid"
check_no_pgrep "1б"
check_fake_tmp_empty "1б"
cleanup_state_pids "$S1B"

# === Сценарий 2: сигнал TERM (KIT_TEST_TIMEOUT=60) с упрямым скриптом, потомком и осиротевшим внуком ===
reset_env
S2="$WORK/s2"
mkdir -p "$S2"
cat >"$STUB" <<'EOF'
#!/usr/bin/env bash
trap '' TERM
printf '%s\n' "$$" >"$STUB_STATE/stub.pid"
sleep 60 </dev/null >/dev/null 2>&1 &
printf '%s\n' "$!" >"$STUB_STATE/child.pid"
( sleep 60 </dev/null >/dev/null 2>&1 & printf '%s\n' "$!" >"$STUB_STATE/orphan.pid" )
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
  if [ -s "$STUB_STATE/orphan.pid" ]; then
    break
  fi
  LC_ALL=C sleep 0.05 2>/dev/null || sleep 1
done
: >"$STUB_STATE/ready"
sleep 60
EOF
chmod 755 "$STUB"

OUT2="$S2/out.txt"
WD2_FLAG="$S2/wd.flag"
set -m
STUB_STATE="$S2" PATH="$WORK/bin:$PATH" KIT_TEST_TIMEOUT=60 "$BASH" "$FAKE_ROOT/tests/run.sh" unit </dev/null >"$OUT2" 2>&1 &
RPID2=$!
CUR_RPID="$RPID2"
set +m

if wait_for_ready "$S2/ready" "$RPID2"; then
  pass "2: заглушка готова до сигнала TERM"
else
  fail "2: заглушка не дошла до ready"
fi
check_pid_alive "2 stub" "$S2/stub.pid"
check_pid_alive "2 child" "$S2/child.pid"
check_pid_alive "2 orphan" "$S2/orphan.pid"

set -m
( set +m; sleep 5 || exit 0; : >"$WD2_FLAG"; kill -s KILL -- -"$RPID2" "$RPID2" 2>/dev/null || true ) </dev/null >/dev/null 2>&1 &
MWD2=$!
CUR_MINI_WD="$MWD2"
set +m

kill -s TERM "$RPID2" 2>/dev/null || true
if wait "$RPID2" 2>/dev/null; then RC2=0; else RC2=$?; fi
kill_pid_force "$MWD2"
wait "$MWD2" 2>/dev/null || true
CUR_MINI_WD=""
CUR_RPID=""

eq "2: код возврата 143 после TERM" "143" "$RC2"
if [ ! -f "$WD2_FLAG" ]; then pass "2: завершился быстрее лимита 5 с"; else fail "2: сработал мини-сторож 5 с"; fi
check_pid_dead "2 stub" "$S2/stub.pid"
check_pid_dead "2 child" "$S2/child.pid"
check_pid_dead "2 orphan" "$S2/orphan.pid"
check_no_pgrep "2"
check_fake_tmp_empty "2"
cleanup_state_pids "$S2"

# === Сценарий 3: сигнал INT / Ctrl-C (KIT_TEST_TIMEOUT=60) ===
reset_env
S3="$WORK/s3"
mkdir -p "$S3"
cat >"$STUB" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$$" >"$STUB_STATE/stub.pid"
sleep 60 </dev/null >/dev/null 2>&1 &
printf '%s\n' "$!" >"$STUB_STATE/child.pid"
( sleep 60 </dev/null >/dev/null 2>&1 & printf '%s\n' "$!" >"$STUB_STATE/orphan.pid" )
"$BASH" -c 'trap "" TERM; printf "%s\n" "$$" >"$1"; exec sleep 60' _ "$STUB_STATE/stubborn.pid" </dev/null >/dev/null 2>&1 &
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
  if [ -s "$STUB_STATE/orphan.pid" ] && [ -s "$STUB_STATE/stubborn.pid" ]; then
    break
  fi
  LC_ALL=C sleep 0.05 2>/dev/null || sleep 1
done
: >"$STUB_STATE/ready"
sleep 60
EOF
chmod 755 "$STUB"

OUT3="$S3/out.txt"
WD3_FLAG="$S3/wd.flag"
set -m
STUB_STATE="$S3" PATH="$WORK/bin:$PATH" KIT_TEST_TIMEOUT=60 "$BASH" "$FAKE_ROOT/tests/run.sh" unit </dev/null >"$OUT3" 2>&1 &
RPID3=$!
CUR_RPID="$RPID3"
set +m

if wait_for_ready "$S3/ready" "$RPID3"; then
  pass "3: заглушка готова до сигнала INT"
else
  fail "3: заглушка не дошла до ready"
fi
check_pid_alive "3 stub" "$S3/stub.pid"
check_pid_alive "3 child" "$S3/child.pid"
check_pid_alive "3 orphan" "$S3/orphan.pid"
check_pid_alive "3 stubborn" "$S3/stubborn.pid"

set -m
( set +m; sleep 5 || exit 0; : >"$WD3_FLAG"; kill -s KILL -- -"$RPID3" "$RPID3" 2>/dev/null || true ) </dev/null >/dev/null 2>&1 &
MWD3=$!
CUR_MINI_WD="$MWD3"
set +m

kill -s INT "$RPID3" 2>/dev/null || true
if wait "$RPID3" 2>/dev/null; then RC3=0; else RC3=$?; fi
kill_pid_force "$MWD3"
wait "$MWD3" 2>/dev/null || true
CUR_MINI_WD=""
CUR_RPID=""

eq "3: код возврата 130 после INT" "130" "$RC3"
if [ ! -f "$WD3_FLAG" ]; then pass "3: завершился быстрее лимита 5 с"; else fail "3: сработал мини-сторож 5 с"; fi
check_pid_dead "3 stub" "$S3/stub.pid"
check_pid_dead "3 child" "$S3/child.pid"
check_pid_dead "3 orphan" "$S3/orphan.pid"
check_pid_dead "3 stubborn" "$S3/stubborn.pid"
check_no_pgrep "3"
check_fake_tmp_empty "3"
cleanup_state_pids "$S3"

# === Сценарий 4: регрессия нормального прогона (KIT_TEST_TIMEOUT=30) ===
reset_env
S4="$WORK/s4"
mkdir -p "$S4"
cat >"$STUB" <<'EOF'
#!/usr/bin/env bash
for i in 1 2 3 4 5 6 7 8; do
  printf 'PASS: ok %s\n' "$i"
done
exit 0
EOF
chmod 755 "$STUB"

OUT4="$S4/out.txt"
T4_START=$SECONDS
if PATH="$WORK/bin:$PATH" KIT_TEST_TIMEOUT=30 "$BASH" "$FAKE_ROOT/tests/run.sh" unit </dev/null >"$OUT4" 2>&1; then
  RC4=0
else
  RC4=$?
fi
T4_ELAPSED=$((SECONDS - T4_START))
TXT4=$(cat "$OUT4")

eq "4: код возврата 0" "0" "$RC4"
has "4: итог 11 passed, 0 failed" "$TXT4" "11 passed, 0 failed"
if [ "$T4_ELAPSED" -le 5 ]; then
  pass "4: нормальный прогон быстрый (${T4_ELAPSED} с <= 5 с)"
else
  fail "4: нормальный прогон слишком долгий (${T4_ELAPSED} с > 5 с)"
fi
check_no_pgrep "4"
check_fake_tmp_empty "4"

# === Сценарий 5а: прямая проверка pid_is_alive на настоящем зомби ===
S5="$WORK/s5"
mkdir -p "$S5"
set -m
# shellcheck disable=SC2016  # $! и $1 раскрывает вложенный bash -c
"$BASH" -c 'set -m; ( LC_ALL=C sleep 0.2 2>/dev/null || sleep 1 ) </dev/null >/dev/null 2>&1 & printf "%s\n" "$!" >"$1.tmp" && mv "$1.tmp" "$1"; exec sleep 10' _ "$S5/zombie.pid" </dev/null >/dev/null 2>&1 &
HPID5=$!
set +m
printf '%s\n' "$HPID5" >"$S5/holder.pid"

ZPID5=""
i5=0
while [ "$i5" -lt 40 ]; do
  if ZPID5=$(read_valid_pid "$S5/zombie.pid"); then
    break
  fi
  LC_ALL=C sleep 0.05 2>/dev/null || sleep 1
  i5=$((i5 + 1))
done
if [ -n "$ZPID5" ]; then
  pass "5а: получен PID зомби ($ZPID5)"
  i5=0
  while [ "$i5" -lt 40 ]; do
    if ! pid_is_alive "$ZPID5"; then
      break
    fi
    LC_ALL=C sleep 0.05 2>/dev/null || sleep 1
    i5=$((i5 + 1))
  done
  if kill -0 "$ZPID5" 2>/dev/null; then
    pass "5а: зомби $ZPID5 виден через kill -0 (не собран раньше времени)"
  else
    fail "5а: зомби $ZPID5 не виден через kill -0"
  fi
  if ! pid_is_alive "$ZPID5"; then
    pass "5а: pid_is_alive считает зомби $ZPID5 завершённым"
  else
    fail "5а: pid_is_alive считает зомби $ZPID5 живым"
  fi
else
  fail "5а: не получен PID зомби"
  fail "5а: проверка kill -0 на зомби не выполнена"
  fail "5а: проверка pid_is_alive на зомби не выполнена"
fi
kill_pid_force "$HPID5"
wait "$HPID5" 2>/dev/null || true
cleanup_state_pids "$S5"

# === Сценарий 5б: сигнал TERM по обычному stub без trap '' TERM (stub становится зомби до wait) ===
reset_env
S5B="$WORK/s5b"
mkdir -p "$S5B"
cat >"$STUB" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' "$$" >"$STUB_STATE/stub.pid"
sleep 60 </dev/null >/dev/null 2>&1 &
printf '%s\n' "$!" >"$STUB_STATE/child.pid"
: >"$STUB_STATE/ready"
sleep 60
EOF
chmod 755 "$STUB"

OUT5B="$S5B/out.txt"
WD5B_FLAG="$S5B/wd.flag"
set -m
STUB_STATE="$S5B" PATH="$WORK/bin:$PATH" KIT_TEST_TIMEOUT=60 "$BASH" "$FAKE_ROOT/tests/run.sh" unit </dev/null >"$OUT5B" 2>&1 &
RPID5B=$!
CUR_RPID="$RPID5B"
set +m

if wait_for_ready "$S5B/ready" "$RPID5B"; then
  pass "5б: заглушка готова до сигнала TERM"
else
  fail "5б: заглушка не дошла до ready"
fi
check_pid_alive "5б stub" "$S5B/stub.pid"
check_pid_alive "5б child" "$S5B/child.pid"

set -m
( set +m; sleep 5 || exit 0; : >"$WD5B_FLAG"; kill -s KILL -- -"$RPID5B" "$RPID5B" 2>/dev/null || true ) </dev/null >/dev/null 2>&1 &
MWD5B=$!
CUR_MINI_WD="$MWD5B"
set +m

kill -s TERM "$RPID5B" 2>/dev/null || true
if wait "$RPID5B" 2>/dev/null; then RC5B=0; else RC5B=$?; fi
kill_pid_force "$MWD5B"
wait "$MWD5B" 2>/dev/null || true
CUR_MINI_WD=""
CUR_RPID=""

eq "5б: код возврата 143 после TERM" "143" "$RC5B"
if [ ! -f "$WD5B_FLAG" ]; then pass "5б: завершился быстрее лимита 5 с"; else fail "5б: сработал мини-сторож 5 с"; fi
check_pid_dead "5б stub" "$S5B/stub.pid"
check_pid_dead "5б child" "$S5B/child.pid"
check_no_pgrep "5б"
check_fake_tmp_empty "5б"
cleanup_state_pids "$S5B"

# === Сценарий 6: параллельный запуск (KIT_TEST_JOBS=2): время, вывод одним куском по порядку имён ===
reset_env
S6="$WORK/s6"
mkdir -p "$S6"
for n in a b; do
  cat >"$FAKE_ROOT/tests/unit_$n.sh" <<STUBEOF
#!/usr/bin/env bash
printf 'PASS: ${n}1\n'
sleep 1
printf 'PASS: ${n}2\n'
sleep 1
printf 'PASS: ${n}3\n'
STUBEOF
  chmod 755 "$FAKE_ROOT/tests/unit_$n.sh"
done
OUT6="$S6/out.txt"
T6=$SECONDS
KIT_TEST_JOBS=2 PATH="$WORK/bin:$PATH" "$BASH" "$FAKE_ROOT/tests/run.sh" unit </dev/null >"$OUT6" 2>&1 || true
T6=$((SECONDS - T6))
if [ "$T6" -lt 4 ]; then pass "6: два скрипта по 2 с при KIT_TEST_JOBS=2 заняли ${T6} с < 4 с"; else fail "6: два скрипта по 2 с заняли ${T6} с (>= 4 с)"; fi
EXP6=$(printf '== unit_a.sh\nPASS: a1\nPASS: a2\nPASS: a3\n== unit_b.sh\nPASS: b1\nPASS: b2\nPASS: b3')
GOT6=$(head -n 8 "$OUT6")
eq "6: вывод каждого скрипта одним куском, по порядку имён" "$EXP6" "$GOT6"
has "6: итог 0 failed" "$(cat "$OUT6")" "0 failed"
check_no_pgrep "6"
check_fake_tmp_empty "6"

# === Сценарий 6б: упавший скрипт при параллели — «1 failed» и код 1 ===
reset_env
printf '#!/usr/bin/env bash\nsleep 1\nprintf "FAIL: boom\\n"\nexit 1\n' >"$FAKE_ROOT/tests/unit_a.sh"
printf '#!/usr/bin/env bash\nprintf "PASS: fine\\n"\n' >"$FAKE_ROOT/tests/unit_b.sh"
chmod 755 "$FAKE_ROOT/tests/unit_a.sh" "$FAKE_ROOT/tests/unit_b.sh"
OUT6B="$S6/outb.txt"
if KIT_TEST_JOBS=2 PATH="$WORK/bin:$PATH" "$BASH" "$FAKE_ROOT/tests/run.sh" unit </dev/null >"$OUT6B" 2>&1; then RC6B=0; else RC6B=$?; fi
eq "6б: код возврата 1 при упавшем скрипте" "1" "$RC6B"
TXT6B=$(cat "$OUT6B")
has "6б: итог 1 failed" "$TXT6B" "1 failed"
has "6б: строка FAIL упавшего скрипта" "$TXT6B" "FAIL: boom"
eq "6б: порядок: упавший a раньше b" "== unit_a.sh" "$(head -n 1 "$OUT6B")"
check_fake_tmp_empty "6б"

# === Сценарий 6в: неверный KIT_TEST_JOBS — код 2 и сообщение в stderr ===
reset_env
printf '#!/usr/bin/env bash\nprintf "PASS: x\\n"\n' >"$FAKE_ROOT/tests/unit_a.sh"
for v in abc 0 -1 '' 99999999999999999999 10000 00000000001x; do
  ERR6C="$S6/err6c.txt"
  if KIT_TEST_JOBS="$v" PATH="$WORK/bin:$PATH" "$BASH" "$FAKE_ROOT/tests/run.sh" unit </dev/null >"$S6/out6c.txt" 2>"$ERR6C"; then RC6C=0; else RC6C=$?; fi
  eq "6в: KIT_TEST_JOBS='$v' — код 2" "2" "$RC6C"
  if [ -s "$ERR6C" ]; then pass "6в: KIT_TEST_JOBS='$v' — сообщение в stderr"; else fail "6в: KIT_TEST_JOBS='$v' — stderr пуст"; fi
  if [ ! -s "$S6/out6c.txt" ]; then pass "6в: KIT_TEST_JOBS='$v' — скрипты не запускались"; else fail "6в: KIT_TEST_JOBS='$v' — вывод не пуст"; fi
done
check_fake_tmp_empty "6в"

# === Сценарий 6д: KIT_TEST_EXCLUDE — исключённый скрипт не запускается, строка SKIP, счётчики ===
S6D="$WORK/s6d"
mkdir -p "$S6D"
mk_stubs_6d() {
  local n
  reset_env
  for n in a b; do
    # shellcheck disable=SC2016  # $MARK_6D и $i раскрывает заглушка
    printf '#!/usr/bin/env bash\n: >"$MARK_6D/%s.ran"\nfor i in 1 2 3 4 5 6 7; do printf "PASS: s%s-$i\\n"; done\n' "$n" "$n" >"$FAKE_ROOT/tests/unit_$n.sh"
    chmod 755 "$FAKE_ROOT/tests/unit_$n.sh"
  done
}
run_6d() { # <метка> [значение KIT_TEST_EXCLUDE; без аргумента — переменная не задана]
  local tag="$1" rc
  rm -rf "$S6D/m"
  mkdir -p "$S6D/m"
  if [ "$#" -ge 2 ]; then
    if MARK_6D="$S6D/m" KIT_TEST_EXCLUDE="$2" KIT_TEST_JOBS=2 PATH="$WORK/bin:$PATH" "$BASH" "$FAKE_ROOT/tests/run.sh" unit </dev/null >"$S6D/out.txt" 2>&1; then rc=0; else rc=$?; fi
  else
    if env -u KIT_TEST_EXCLUDE MARK_6D="$S6D/m" KIT_TEST_JOBS=2 PATH="$WORK/bin:$PATH" "$BASH" "$FAKE_ROOT/tests/run.sh" unit </dev/null >"$S6D/out.txt" 2>&1; then rc=0; else rc=$?; fi
  fi
  RC6D="$rc"
  TXT6D=$(cat "$S6D/out.txt")
  eq "$tag: код возврата 0" "0" "$RC6D"
}
for f6d in "tests/unit_a.sh" "unit_a.sh"; do
  mk_stubs_6d
  run_6d "6д ($f6d)" "$f6d"
  if [ ! -e "$S6D/m/a.ran" ]; then pass "6д ($f6d): исключённый unit_a.sh не запускался"; else fail "6д ($f6d): unit_a.sh запускался"; fi
  if [ -e "$S6D/m/b.ran" ]; then pass "6д ($f6d): unit_b.sh запускался"; else fail "6д ($f6d): unit_b.sh не запускался"; fi
  has "6д ($f6d): строка SKIP" "$TXT6D" "SKIP (карантин): unit_a.sh"
  has "6д ($f6d): итог 10 passed, 0 failed" "$TXT6D" "10 passed, 0 failed"
  hasnt "6д ($f6d): нет WARN" "$TXT6D" "WARN:"
done
mk_stubs_6d
run_6d "6д (без переменной)"
if [ -e "$S6D/m/a.ran" ] && [ -e "$S6D/m/b.ran" ]; then pass "6д (без переменной): оба скрипта запускались"; else fail "6д (без переменной): запущены не оба"; fi
hasnt "6д (без переменной): нет SKIP" "$TXT6D" "SKIP"
has "6д (без переменной): итог 17 passed, 0 failed" "$TXT6D" "17 passed, 0 failed"
mk_stubs_6d
run_6d "6д (неизвестное имя)" "tests/unit_zz.sh"
if [ -e "$S6D/m/a.ran" ] && [ -e "$S6D/m/b.ran" ]; then pass "6д (неизвестное имя): оба скрипта запускались"; else fail "6д (неизвестное имя): запущены не оба"; fi
has "6д (неизвестное имя): строка WARN" "$TXT6D" "WARN: KIT_TEST_EXCLUDE: нет скрипта tests/unit_zz.sh"
hasnt "6д (неизвестное имя): нет SKIP" "$TXT6D" "SKIP"
has "6д (неизвестное имя): итог 17 passed, 0 failed" "$TXT6D" "17 passed, 0 failed"
check_fake_tmp_empty "6д"

# === Сценарий 6г: таймаут (1 с) при параллели: оба зависших скрипта прерваны, группы сняты ===
reset_env
S6G="$WORK/s6g"
mkdir -p "$S6G"
for n in a b; do
  cat >"$FAKE_ROOT/tests/unit_$n.sh" <<'STUBEOF'
#!/usr/bin/env bash
n=$(basename "$0" .sh)
printf '%s\n' "$$" >"$STUB_STATE/$n.pid"
sleep 60 </dev/null >/dev/null 2>&1 &
printf '%s\n' "$!" >"$STUB_STATE/$n.child"
sleep 60
STUBEOF
  chmod 755 "$FAKE_ROOT/tests/unit_$n.sh"
done
OUT6G="$S6G/out.txt"
T6G=$SECONDS
if STUB_STATE="$S6G" KIT_TEST_JOBS=2 KIT_TEST_TIMEOUT=1 PATH="$WORK/bin:$PATH" "$BASH" "$FAKE_ROOT/tests/run.sh" unit </dev/null >"$OUT6G" 2>&1; then RC6G=0; else RC6G=$?; fi
T6G=$((SECONDS - T6G))
TXT6G=$(cat "$OUT6G")
if [ "$RC6G" -ne 0 ]; then pass "6г: ненулевой код возврата ($RC6G)"; else fail "6г: ожидался ненулевой код возврата"; fi
has "6г: таймаут unit_a.sh" "$TXT6G" "FAIL: unit_a.sh не завершился за 1 с (KIT_TEST_TIMEOUT), прерван"
has "6г: таймаут unit_b.sh" "$TXT6G" "FAIL: unit_b.sh не завершился за 1 с (KIT_TEST_TIMEOUT), прерван"
has "6г: итог 2 failed" "$TXT6G" "2 failed"
check_pid_dead "6г a" "$S6G/unit_a.pid"
check_pid_dead "6г a child" "$S6G/unit_a.child"
check_pid_dead "6г b" "$S6G/unit_b.pid"
check_pid_dead "6г b child" "$S6G/unit_b.child"
if [ "$T6G" -lt 4 ]; then pass "6г: оба зависших прерваны параллельно за ${T6G} с < 4 с"; else fail "6г: прерывание заняло ${T6G} с (>= 4 с)"; fi
check_no_pgrep "6г"
check_fake_tmp_empty "6г"
cleanup_state_pids "$S6G"

if [ "$SECONDS" -le 20 ]; then
  pass "общее время теста ${SECONDS} с <= 20 с"
else
  fail "общее время теста ${SECONDS} с > 20 с"
fi

finish
