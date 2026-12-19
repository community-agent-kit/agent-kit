#!/usr/bin/env bash
# Запуск тестов: tests/run.sh [unit|docker|all] (по умолчанию all). Без внешней сети и без живых агентов.
#   unit   — без Docker (tests/unit_*.sh)
#   docker — образы, сети, kit-egress, копирование (tests/docker_*.sh; нужны образы после ./run.sh build)
# Unit-скрипты идут параллельно (до KIT_TEST_JOBS одновременно, по умолчанию 2; целое >= 1, иначе код 2); вывод каждого
# скрипта печатается одним куском строго по порядку имён. docker-скрипты — всегда последовательно (по одному);
# в режиме all сначала unit, потом docker. Предел времени одного скрипта — KIT_TEST_TIMEOUT (с, по умолчанию 1200).
# Каждый скрипт печатает строки «PASS: …» / «FAIL: …»; в конце общий итог «N passed, M failed».
# KIT_TEST_EXCLUDE — список unit-скриптов через пробел (tests/unit_x.sh или unit_x.sh): они не запускаются, печатается «SKIP (карантин): …»;
# неизвестное имя — предупреждение «WARN: KIT_TEST_EXCLUDE: нет скрипта …» (в счётчики не входит). На docker-скрипты не влияет.
set -uo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
MODE="${1:-all}"
case "$MODE" in unit | docker | all) ;; *) printf 'использование: tests/run.sh [unit|docker|all]\n' >&2; exit 2 ;; esac

JOBS="${KIT_TEST_JOBS-2}"
case "$JOBS" in
  '' | *[!0-9]* | ?????*) printf 'KIT_TEST_JOBS должен быть целым числом от 1 до 9999 (получено: «%s»)\n' "$JOBS" >&2; exit 2 ;;
esac
if [ "$JOBS" -lt 1 ]; then
  printf 'KIT_TEST_JOBS должен быть целым числом от 1 до 9999 (получено: «%s»)\n' "$JOBS" >&2
  exit 2
fi

PASSES=0
FAILS=0
LOG=""
CANARY=""
CANARY_LOG=""
KIT_HOME_MARK=""
# Учёт запущенных скриптов (индексные массивы по номеру скрипта в текущей группе; N — их число).
# Состояние: 0 ждёт запуска, 1 идёт, 2 завершён (ждёт очереди на печать), 3 напечатан.
N=0
S_STATE=()
S_PID=()
S_WD=()
S_NAME=()
S_PATH=()
S_RC=()

# Предел времени одного тестового скрипта (с): зависший скрипт и его потомки убиваются по группе процессов (без pgrep).
TEST_TIMEOUT="${KIT_TEST_TIMEOUT:-1200}"

kill_group() { # <pgid> [sig]
  local pgid="$1" sig="${2:-TERM}"
  case "$pgid" in ''|*[!0-9]*|0|1) return 0 ;; esac
  kill -s "$sig" -- -"$pgid" 2>/dev/null || true
  kill -s "$sig" "$pgid" 2>/dev/null || true
}

group_alive() { # <pgid>: есть ли в группе живые процессы (не зомби Z/X)
  local pgid="$1" f line rest state pgrp out
  case "$pgid" in ''|*[!0-9]*|0|1) return 1 ;; esac
  kill -0 -- -"$pgid" 2>/dev/null || return 1
  if [ -r /proc/self/stat ]; then
    for f in /proc/[0-9]*/stat; do
      line=""
      { IFS= read -r line <"$f"; } 2>/dev/null || continue
      case "$line" in *') '*) ;; *) continue ;; esac
      rest="${line##*) }"
      state="${rest%% *}"
      case "$state" in ''|Z|X|x) continue ;; esac
      rest="${rest#* }"   # убираем state (поле 3)
      rest="${rest#* }"   # убираем ppid  (поле 4)
      pgrp="${rest%% *}"  # берём pgrp    (поле 5)
      if [ "$pgrp" = "$pgid" ]; then
        return 0
      fi
    done
    return 1
  fi
  if command -v ps >/dev/null 2>&1; then
    out=$(ps -e -o pgid=,stat= 2>/dev/null) || return 0
    printf '%s\n' "$out" | LC_ALL=C awk -v g="$pgid" '
      $1 == g && $2 !~ /^[ZX]/ { found = 1 }
      END { exit(found ? 0 : 1) }
    '
    return
  fi
  return 0
}

reap_group() { # <pgid>: зачистка оставшихся в группе потомков после wait "$pid" (только по PGID)
  local pgid="$1"
  case "$pgid" in ''|*[!0-9]*|0|1) return 0 ;; esac
  group_alive "$pgid" || return 0
  kill -s TERM -- -"$pgid" 2>/dev/null || true
  for _ in 1 2 3 4 5; do
    group_alive "$pgid" || return 0
    LC_ALL=C sleep 0.1 2>/dev/null || { sleep 1; break; }
  done
  kill -s KILL -- -"$pgid" 2>/dev/null || true
  for _ in 1 2 3 4 5; do
    group_alive "$pgid" || return 0
    LC_ALL=C sleep 0.1 2>/dev/null || { sleep 1; break; }
  done
}

stop_active() { # снять сторожей и группы всех идущих скриптов: сначала TERM всем, пауза, KILL всем
  local i k=0
  set +m
  i=0
  while [ "$i" -lt "$N" ]; do
    if [ -n "${S_WD[$i]:-}" ]; then
      kill_group "${S_WD[$i]}" KILL
      wait "${S_WD[$i]}" 2>/dev/null || true
      S_WD[i]=""
    fi
    i=$((i + 1))
  done
  i=0
  while [ "$i" -lt "$N" ]; do
    if [ "${S_STATE[$i]}" = 1 ]; then kill_group "${S_PID[$i]}" TERM; fi
    i=$((i + 1))
  done
  while [ "$k" -lt 5 ] && any_running_alive; do
    LC_ALL=C sleep 0.1 2>/dev/null || { sleep 1; break; }
    k=$((k + 1))
  done
  i=0
  while [ "$i" -lt "$N" ]; do
    if [ "${S_STATE[$i]}" = 1 ]; then
      kill_group "${S_PID[$i]}" KILL
      wait "${S_PID[$i]}" 2>/dev/null || true
      S_STATE[i]=2
    fi
    i=$((i + 1))
  done
  k=0
  while [ "$k" -lt 5 ]; do
    LC_ALL=C sleep 0.05 2>/dev/null || { sleep 1; break; }
    k=$((k + 1))
    any_group_alive || break
  done
  for i in $(jobs -p 2>/dev/null); do
    kill_group "$i" TERM
    kill_group "$i" KILL
    wait "$i" 2>/dev/null || true
  done
}

any_running_alive() { # есть ли живая группа у идущего (state 1) скрипта
  local i=0
  while [ "$i" -lt "$N" ]; do
    if [ "${S_STATE[$i]}" = 1 ] && group_alive "${S_PID[$i]}"; then return 0; fi
    i=$((i + 1))
  done
  return 1
}

any_group_alive() { # есть ли живая группа у любого запущенного скрипта (после KILL)
  local i=0
  while [ "$i" -lt "$N" ]; do
    if [ "${S_STATE[$i]}" -ge 1 ] && [ "${S_STATE[$i]}" -le 2 ] && [ -n "${S_PID[$i]:-}" ] && group_alive "${S_PID[$i]}"; then return 0; fi
    i=$((i + 1))
  done
  return 1
}

cleanup() {
  local f
  trap - EXIT
  trap '' INT TERM HUP
  stop_active
  if [ -n "$LOG" ]; then rm -f "$LOG".*; fi
  for f in "$LOG" "$CANARY" "$CANARY_LOG" "$KIT_HOME_MARK"; do
    if [ -n "$f" ]; then rm -f "$f"; fi
  done
}

on_signal() { # <code>
  local code="$1"
  trap '' INT TERM HUP
  stop_active
  exit "$code"
}

trap cleanup EXIT
trap 'on_signal 130' INT
trap 'on_signal 143' TERM
trap 'on_signal 129' HUP

LOG=$(mktemp "$ROOT/.tmp/run.XXXXXX" 2>/dev/null || { mkdir -p "$ROOT/.tmp" && mktemp "$ROOT/.tmp/run.XXXXXX"; })
# Канарейка помощника паролей: если какой-то вызов git/ssh kit или тестов унаследует GIT_ASKPASS/SSH_ASKPASS хоста,
# git позовёт этот скрипт; вызов пишется в журнал, и прогон тестов получает FAIL (на хосте в этот момент всплывает окно IDE).
CANARY=$(mktemp "$ROOT/.tmp/askpass-canary.XXXXXX")
CANARY_LOG="$CANARY.log"
: >"$CANARY_LOG"
printf '#!/bin/sh\necho "askpass вызван: $*" >>%s\nexit 1\n' "'$CANARY_LOG'" >"$CANARY"
chmod 700 "$CANARY"
export GIT_ASKPASS="$CANARY" SSH_ASKPASS="$CANARY"
# Страж настоящего ~/.agent-kit: метка времени до прогона; после — ничего новее метки в каталоге быть не должно.
KIT_HOME_MARK=$(mktemp "$ROOT/.tmp/home-mark.XXXXXX")

# Пары unit-скриптов, которые не идут одновременно: они считают общие файлы .tmp/probe-* и ломают друг друга.
# Новый тест, считающий общий .tmp, добавляется сюда.
conflicts() { # <имя1> <имя2>: 0, если скрипты не должны идти одновременно
  case "$1 $2" in
    'unit_compare.sh unit_probe.sh' | 'unit_probe.sh unit_compare.sh' | \
    'unit_compare.sh unit_bench.sh' | 'unit_bench.sh unit_compare.sh' | \
    'unit_probe.sh unit_bench.sh' | 'unit_bench.sh unit_probe.sh') return 0 ;;
  esac
  return 1
}

start_script() { # <n>: запуск S_PATH[n] в своей группе процессов, лог $LOG.<n>, сторож со своим сроком
  local n="$1" s="${S_PATH[$1]}" pid
  rm -f "$LOG.$n.timeout" "$LOG.$n.rc"
  set -m
  (
    "$BASH" "$s" </dev/null >"$LOG.$n" 2>&1
    printf '%s\n' "$?" >"$LOG.$n.rc.w" && mv -f "$LOG.$n.rc.w" "$LOG.$n.rc"
  ) </dev/null >/dev/null 2>&1 &
  pid=$!
  S_PID[n]=$pid
  ( set +m; sleep "$TEST_TIMEOUT" || exit 0; : >"$LOG.$n.timeout"; kill_group "$pid" TERM; sleep 1 || exit 0; kill_group "$pid" KILL ) </dev/null >/dev/null 2>&1 &
  S_WD[n]=$!
  set +m
  S_STATE[n]=1
}

pid_done() { # <n>: скрипт завершился (код записан, либо процесса нет, либо зомби)
  local n="$1" pid line rest state
  pid="${S_PID[$n]}"
  if [ -f "$LOG.$n.rc" ]; then return 0; fi
  kill -0 "$pid" 2>/dev/null || return 0
  if [ -r "/proc/$pid/stat" ]; then
    line=""
    { IFS= read -r line <"/proc/$pid/stat"; } 2>/dev/null || return 0
    case "$line" in
      *') '*)
        rest="${line##*) }"
        state="${rest%% *}"
        case "$state" in Z | X | x) return 0 ;; esac
        ;;
    esac
  fi
  if [ -f "$LOG.$n.timeout" ] && ! group_alive "$pid"; then return 0; fi
  return 1
}

finish_script() { # <n>: wait, остановка сторожа, снятие группы, пометка таймаута; код — в S_RC
  local n="$1" pid rc wrc
  pid="${S_PID[$n]}"
  if wait "$pid" 2>/dev/null; then wrc=0; else wrc=$?; fi
  if [ -n "${S_WD[$n]:-}" ]; then
    kill_group "${S_WD[$n]}" KILL
    wait "${S_WD[$n]}" 2>/dev/null || true
    S_WD[n]=""
  fi
  reap_group "$pid"
  rc="$wrc"
  if [ -f "$LOG.$n.rc" ]; then
    IFS= read -r rc <"$LOG.$n.rc" || rc="$wrc"
    case "$rc" in '' | *[!0-9]*) rc="$wrc" ;; esac
  fi
  if [ -f "$LOG.$n.timeout" ]; then
    printf 'FAIL: %s не завершился за %s с (KIT_TEST_TIMEOUT), прерван\n' "${S_NAME[$n]}" "$TEST_TIMEOUT" >>"$LOG.$n"
  fi
  S_RC[n]="$rc"
  S_STATE[n]=2
}

print_script() { # <n>: вывод лога целиком и подсчёт PASS/FAIL (правило «код != 0 без FAIL» — как раньше)
  local n="$1" p f rc="${S_RC[$1]}"
  printf '== %s\n' "${S_NAME[$n]}"
  cat "$LOG.$n"
  p=$(grep -c '^PASS: ' "$LOG.$n" || true)
  f=$(grep -c '^FAIL: ' "$LOG.$n" || true)
  PASSES=$((PASSES + p))
  FAILS=$((FAILS + f))
  if [ "$rc" -ne 0 ] && [ "$f" -eq 0 ]; then
    printf 'FAIL: %s завершился с кодом %s без строк FAIL\n' "${S_NAME[$n]}" "$rc"
    FAILS=$((FAILS + 1))
  fi
  rm -f "$LOG.$n" "$LOG.$n.rc" "$LOG.$n.rc.w" "$LOG.$n.timeout"
  S_STATE[n]=3
}

run_scripts() { # <jobs> <скрипт>...: не больше jobs одновременно, печать строго по порядку имён
  local jobs="$1" i active printed=0 cand k busy
  shift
  N=0
  S_STATE=() S_PID=() S_WD=() S_RC=() S_NAME=() S_PATH=()
  for i in "$@"; do
    S_PATH[N]="$i"
    S_NAME[N]="$(basename "$i")"
    S_STATE[N]=0
    S_PID[N]=""
    S_WD[N]=""
    N=$((N + 1))
  done
  while [ "$printed" -lt "$N" ]; do
    active=0
    i=0
    while [ "$i" -lt "$N" ]; do
      if [ "${S_STATE[$i]}" = 1 ]; then
        if pid_done "$i"; then finish_script "$i"; else active=$((active + 1)); fi
      fi
      i=$((i + 1))
    done
    while [ "$printed" -lt "$N" ] && [ "${S_STATE[$printed]}" = 2 ]; do
      print_script "$printed"
      printed=$((printed + 1))
    done
    while [ "$active" -lt "$jobs" ]; do
      cand=-1
      i=0
      while [ "$i" -lt "$N" ] && [ "$cand" -lt 0 ]; do
        if [ "${S_STATE[$i]}" = 0 ]; then
          busy=0
          k=0
          while [ "$k" -lt "$N" ]; do
            if [ "${S_STATE[$k]}" = 1 ] && conflicts "${S_NAME[$i]}" "${S_NAME[$k]}"; then busy=1; fi
            k=$((k + 1))
          done
          if [ "$busy" -eq 0 ]; then cand="$i"; fi
        fi
        i=$((i + 1))
      done
      if [ "$cand" -lt 0 ]; then break; fi
      start_script "$cand"
      active=$((active + 1))
    done
    if [ "$printed" -lt "$N" ]; then LC_ALL=C sleep 0.1 2>/dev/null || sleep 1; fi
  done
  N=0
}

select_unit_scripts() { # заполняет SEL: tests/unit_*.sh без имён из KIT_TEST_EXCLUDE; печатает SKIP и WARN
  local all=("$ROOT"/tests/unit_*.sh) s t b hit
  local toks=()
  SEL=()
  set -f
  # shellcheck disable=SC2206  # намеренное разбиение по пробелам при выключенном glob
  toks=(${KIT_TEST_EXCLUDE-})
  set +f
  for t in ${toks[@]+"${toks[@]}"}; do
    hit=0
    for s in "${all[@]}"; do
      if [ "${s##*/}" = "${t##*/}" ]; then hit=1; fi
    done
    if [ "$hit" -eq 0 ]; then printf 'WARN: KIT_TEST_EXCLUDE: нет скрипта %s\n' "$t"; fi
  done
  for s in "${all[@]}"; do
    b="${s##*/}"
    hit=0
    for t in ${toks[@]+"${toks[@]}"}; do
      if [ "${t##*/}" = "$b" ]; then hit=1; fi
    done
    if [ "$hit" -eq 1 ]; then
      printf 'SKIP (карантин): %s\n' "$b"
    else
      SEL+=("$s")
    fi
  done
}

if [ "$MODE" = "unit" ] || [ "$MODE" = "all" ]; then
  SEL=()
  select_unit_scripts
  run_scripts "$JOBS" ${SEL[@]+"${SEL[@]}"}
fi
if [ "$MODE" = "docker" ] || [ "$MODE" = "all" ]; then
  if ! docker version >/dev/null 2>&1; then
    printf 'FAIL: Docker недоступен, docker-тесты не выполнены\n'
    FAILS=$((FAILS + 1))
  else
    run_scripts 1 "$ROOT"/tests/docker_*.sh
  fi
fi

if [ -s "$CANARY_LOG" ]; then
  printf 'FAIL: помощник паролей хоста (GIT_ASKPASS/SSH_ASKPASS) вызван %s раз: %s\n' "$(grep -c '' "$CANARY_LOG")" "$(head -n 1 "$CANARY_LOG")"
  FAILS=$((FAILS + 1))
else
  printf 'PASS: помощник паролей хоста ни разу не вызван (канарейка GIT_ASKPASS/SSH_ASKPASS)\n'
  PASSES=$((PASSES + 1))
fi

if [ -n "${HOME:-}" ] && [ -n "$(find "$HOME/.agent-kit" -newer "$KIT_HOME_MARK" 2>/dev/null | head -n 1)" ]; then
  printf 'FAIL: тесты изменили настоящий ~/.agent-kit\n'
  FAILS=$((FAILS + 1))
else
  printf 'PASS: настоящий ~/.agent-kit тестами не тронут\n'
  PASSES=$((PASSES + 1))
fi

# Тесты не должны оставлять байт-код Python на хосте.
if [ -n "$(find "$ROOT" -path "$ROOT/.git" -prune -o \( -name __pycache__ -o -name '*.pyc' \) -print 2>/dev/null | head -n 1)" ]; then
  printf 'FAIL: после тестов на хосте остался __pycache__ или *.pyc\n'
  FAILS=$((FAILS + 1))
else
  printf 'PASS: на хосте нет __pycache__ и *.pyc\n'
  PASSES=$((PASSES + 1))
fi

printf '\n%s passed, %s failed\n' "$PASSES" "$FAILS"
[ "$FAILS" -eq 0 ] && [ "$PASSES" -ge 10 ]
