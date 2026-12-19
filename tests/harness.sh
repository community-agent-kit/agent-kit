#!/usr/bin/env bash
# Общие помощники тестов: pass/fail/expect. Подключается через source. Печатает «PASS: …» / «FAIL: …» построчно;
# итог по скрипту — finish. Временные файлы — только в .tmp/ проекта.

T_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
T_PASS=0
T_FAIL=0
mkdir -p "$T_ROOT/.tmp"
T_BASE=$(mktemp -d "$T_ROOT/.tmp/t.XXXXXX")
T_MAIN_PID=$$

# Тесты не трогают настоящий ~/.agent-kit: HOME подменён на временную папку, KIT_STATE по умолчанию — временный
# каталог состояния (каждый тест при необходимости задаёт свой). T_REAL_HOME — настоящий HOME (для стража).
export T_REAL_HOME="${HOME:-}"
mkdir -p "$T_BASE/home"
export HOME="$T_BASE/home"
KIT_STATE="$T_BASE/state-default"
export KIT_STATE
export T_STATE_DEFAULT="$KIT_STATE"
# У kit нет своих ролей: тесты по умолчанию берут фикстуру (пятёрка номерных файлов); отдельные тесты задают KIT_ROLES_DIR сами.
T_ROLES_FIXTURE="$T_ROOT/tests/fixtures/roles"
export KIT_ROLES_DIR="$T_ROLES_FIXTURE"

# git тестов на хосте: без помощников паролей хоста и без запроса пароля (иначе на хосте всплывает окно IDE).
git() { env -u GIT_ASKPASS -u SSH_ASKPASS GIT_TERMINAL_PROMPT=0 git "$@"; }

pass() { printf 'PASS: %s\n' "$1"; T_PASS=$((T_PASS + 1)); }
fail() { printf 'FAIL: %s\n' "$1"; T_FAIL=$((T_FAIL + 1)); }

# ok <имя> <команда...>: проходит, если команда вернула 0.
ok() {
  local name="$1"
  shift
  if "$@" >/dev/null 2>&1; then pass "$name"; else fail "$name"; fi
}
# nok <имя> <команда...>: проходит, если команда вернула не 0.
nok() {
  local name="$1"
  shift
  if "$@" >/dev/null 2>&1; then fail "$name"; else pass "$name"; fi
}
# has <имя> <текст> <подстрока>
has() {
  case "$2" in *"$3"*) pass "$1" ;; *) fail "$1 (нет: $3)" ;; esac
}
# hasnt <имя> <текст> <подстрока>
hasnt() {
  case "$2" in *"$3"*) fail "$1 (есть: $3)" ;; *) pass "$1" ;; esac
}
# eq <имя> <ожидалось> <получено>
eq() {
  if [ "$2" = "$3" ]; then pass "$1"; else fail "$1 (ожидалось '$2', получено '$3')"; fi
}

t_mktmp() { # новая папка внутри базовой временной папки теста (в .tmp/)
  mktemp -d "$T_BASE/d.XXXXXX"
}
t_cleanup_tmps() {
  # Гонка: фоновая подоболочка (сторож), убитая TERM до установки своей ловушки, исполняет унаследованную ловушку EXIT
  # родителя и удалила бы T_BASE основного теста. Чистим только из основного процесса (BASHPID нет в bash 3.2):
  # в подстановке sh — прямой потомок текущей оболочки, его PPID равен pid текущей оболочки.
  [ "$(exec sh -c 'echo "$PPID"')" = "$T_MAIN_PID" ] || return 0
  rm -rf "$T_BASE"
}

finish() {
  # страж: тест не создал ~/.agent-kit даже во временном HOME (значит, KIT_STATE не был задан там, где нужен)
  if [ -e "$HOME/.agent-kit" ]; then fail "страж: тест создал $HOME/.agent-kit (нужен свой KIT_STATE)"; fi
  printf '%s: %s passed, %s failed\n' "$(basename "$0")" "$T_PASS" "$T_FAIL"
  [ "$T_FAIL" -eq 0 ]
}
