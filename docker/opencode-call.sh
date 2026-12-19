#!/bin/bash
# kit-opencode: вызов `opencode run` из роли agy обычной программой внутри контейнера.
# Использование: kit-opencode <файл-промпта>
# Запускает `opencode run --model <модель> "<промпт из файла>"` в каталоге репозитория прогона ($W/repo). Модель берётся только
# из файла (KIT_OPENCODE_MODEL_FILE, по умолчанию /kit/gen/agy/opencode-model, одна строка вида opencode/<имя>; каталог
# смонтирован только для чтения), а не из аргументов вызова.
# Вход Antigravity в opencode не передаётся: ключи и переменные Google/Antigravity/agy сброшены, каталоги данных, конфигурации,
# состояния и кэша opencode — свои, во временном каталоге вне HOME агента, конфиг проекта и автообновление выключены.
# Ответ (печатается по завершении) — в stdout и в $W/out/opencode/<n>.txt; одна строка JSON на вызов — в $W/out/opencode.jsonl: {"n":<число>,"model":"<модель>","code":<код>}.
# Код выхода — код opencode. Лимит времени — остаток до дедлайна прогона: KIT_DEADLINE (epoch), иначе файл $W/in/deadline, иначе 1200 с.
# Переопределения для unit-тестов: KIT_WORK_DIR (вместо /work), KIT_OPENCODE_MODEL_FILE.
# Коды: 64 аргументы, 65 модель, 66 файл промпта или каталог, 67 лимит времени исчерпан до запуска или opencode убит по таймауту, 68 номера вызова, 143 получен сигнал.
set -u

die() {
  printf 'kit-opencode: %s\n' "$2" >&2
  exit "$1"
}

[ "$#" -eq 1 ] || die 64 "использование: kit-opencode <файл-промпта>"
PROMPT_FILE="$1"
W=${KIT_WORK_DIR:-/work}
MF=${KIT_OPENCODE_MODEL_FILE:-/kit/gen/agy/opencode-model}

# Модель: файл ровно из одной строки «opencode/<имя>», имя — [A-Za-z0-9._-]+.
[ -f "$MF" ] && [ -r "$MF" ] || die 65 "нет файла модели opencode"
[ "$(wc -l <"$MF" | tr -d ' ')" -le 1 ] || die 65 "в файле модели больше одной строки"
MODEL=$(head -n 1 "$MF" 2>/dev/null) || MODEL=""
case "$MODEL" in
  opencode/?*) ;;
  *) die 65 "модель должна быть вида opencode/<имя>" ;;
esac
case "${MODEL#opencode/}" in
  *[!A-Za-z0-9._-]* | -*) die 65 "модель содержит недопустимые знаки" ;;
esac

[ -f "$PROMPT_FILE" ] && [ -r "$PROMPT_FILE" ] || die 66 "файл промпта не читается"

# Лимит: остаток до дедлайна прогона.
LIMIT=1200
DL="${KIT_DEADLINE:-}"
dl_ok() { case "$1" in '' | *[!0-9]*) return 1 ;; esac; [ "${#1}" -le 12 ]; }
if ! dl_ok "$DL" && [ -f "$W/in/deadline" ]; then DL=$(head -n 1 "$W/in/deadline" 2>/dev/null) || DL=""; fi
if dl_ok "$DL"; then
  LIMIT=$((DL - $(date +%s)))
  [ "$LIMIT" -gt 0 ] || die 67 "лимит времени прогона исчерпан"
fi

PROMPT=$(cat "$PROMPT_FILE") || die 66 "файл промпта не читается"
OD="$W/out/opencode"
mkdir -p "$OD" || die 66 "нет каталога $OD"
N=1
while ! mkdir "$OD/.n$N" 2>/dev/null; do
  N=$((N + 1))
  [ "$N" -lt 100000 ] || die 68 "не удалось занять номер вызова"
done

# Вход Antigravity и ключи Google в opencode не попадают; чужие конфиги opencode и облачные настройки тоже.
unset GEMINI_API_KEY GOOGLE_API_KEY GOOGLE_APPLICATION_CREDENTIALS GOOGLE_CLOUD_PROJECT GOOGLE_GENAI_USE_VERTEXAI
# shellcheck disable=SC2046  # имена переменных без пробелов
unset $(compgen -e | grep -E '^(GEMINI|GOOGLE|ANTIGRAVITY|AGY|CLOUDSDK)_')
unset OPENCODE_CONFIG OPENCODE_CONFIG_CONTENT OPENCODE_CONFIG_DIR
T=$(mktemp -d "${TMPDIR:-/tmp}/kit-opencode.XXXXXX") || die 66 "нет временного каталога"
CPID=""
# shellcheck disable=SC2329  # вызывается ловушкой EXIT
cleanup() {
  [ -z "$CPID" ] || kill "$CPID" 2>/dev/null
  rm -rf "$T"
}
trap cleanup EXIT
trap 'exit 143' INT TERM HUP
# HOME — пустой каталог (вход и память агента в нём не видны), XDG-каталоги — внутри него.
export HOME="$T/home" XDG_DATA_HOME="$T/data" XDG_CONFIG_HOME="$T/config" XDG_STATE_HOME="$T/state" XDG_CACHE_HOME="$T/cache"
export OPENCODE_DISABLE_PROJECT_CONFIG=1 OPENCODE_DISABLE_AUTOUPDATE=1
mkdir -p "$HOME" "$XDG_DATA_HOME" "$XDG_CONFIG_HOME" "$XDG_STATE_HOME" "$XDG_CACHE_HOME"

TO=""
if command -v timeout >/dev/null 2>&1; then TO=timeout; elif command -v gtimeout >/dev/null 2>&1; then TO=gtimeout; fi

cd "$W/repo" || die 66 "нет каталога $W/repo"
# «--» отделяет промпт от флагов: промпт, начинающийся с «-», не читается как флаг.
if [ -n "$TO" ]; then
  "$TO" -k 30s "${LIMIT}s" opencode run --model "$MODEL" -- "$PROMPT" >"$OD/$N.txt" &
else
  opencode run --model "$MODEL" -- "$PROMPT" >"$OD/$N.txt" &
fi
CPID=$!
wait "$CPID"
RC=$?
CPID=""
cat "$OD/$N.txt"
# по таймауту (124, а после kill -k — 137) — код 67, как у исчерпанного лимита
case "$RC" in 124 | 137) RC=67 ;; esac
printf '{"n":%s,"model":"%s","code":%s}\n' "$N" "$MODEL" "$RC" >>"$W/out/opencode.jsonl"
exit "$RC"
