#!/bin/bash
# kit-helper: вызов помощника agy отдельным процессом с явной моделью роли.
# Использование: kit-helper <роль> <файл-промпта>   (роль: analyst implementer verifier auditor)
# Запускает `agy -p "<промпт из файла>" --agent <роль> --model <модель роли>` с теми же настройками и режимом, что у менеджера,
# в каталоге репозитория прогона. Модель роли берётся из файла моделей (строки «<роль> <модель>», его пишет kit при запуске,
# каталог /kit/gen/agy смонтирован только для чтения), а не из аргументов вызова.
# Поток событий agy — в $W/out/helpers/<n>-<роль>.jsonl; одна строка JSON на вызов — в $W/out/helpers.jsonl:
# {"n":<число>,"role":"<роль>","model":"<модель>","code":<код agy>}. Итоговый ответ помощника — в stdout (поле result.text
# последнего события result: agy пишет {"event":"result",…}, запасной вид {"type":"result",…}, запасное — result.response; поле не подтверждено живым прогоном). Код выхода — код agy.
# Лимит времени — остаток до дедлайна прогона: KIT_DEADLINE (epoch), иначе файл $W/in/deadline, иначе 1200 с.
# Переопределения для unit-тестов: KIT_WORK_DIR (вместо /work), KIT_HELPER_MODELS (вместо /kit/gen/agy/helper-models),
# KIT_HELPER_MAX_CALLS — предел номера вызова (1…100000, по умолчанию 100000; доступны номера 1…предел−1; номер 1 пробуется всегда).
# Коды отказа (agy не запускается): 64 аргументы или роль, 65 модель, 66 файл промпта, 67 лимит времени исчерпан, 68 номера вызова исчерпаны.
set -u

die() {
  printf 'kit-helper: %s\n' "$2" >&2
  exit "$1"
}

[ "$#" -eq 2 ] || die 64 "использование: kit-helper <роль> <файл-промпта>"
ROLE="$1"
PROMPT_FILE="$2"
case "$ROLE" in
  analyst | implementer | verifier | auditor) ;;
  *) die 64 "неизвестная роль (допустимо: analyst implementer verifier auditor)" ;;
esac

W=${KIT_WORK_DIR:-/work}
MODELS=${KIT_HELPER_MODELS:-/kit/gen/agy/helper-models}

# Модель роли: первая строка «<роль> <модель>»; модель — [A-Za-z0-9._:/-], без ведущего «-».
[ -f "$MODELS" ] && [ -r "$MODELS" ] || die 65 "нет файла моделей помощников"
MODEL=$(awk -v r="$ROLE" '$1 == r && NF == 2 { print $2; exit }' "$MODELS" 2>/dev/null) || MODEL=""
[ -n "$MODEL" ] || die 65 "для роли $ROLE нет модели"
case "$MODEL" in
  -* | *[!A-Za-z0-9._:/-]*) die 65 "модель роли $ROLE содержит недопустимые знаки" ;;
esac

[ -f "$PROMPT_FILE" ] && [ -r "$PROMPT_FILE" ] || die 66 "файл промпта не читается"

# Лимит: остаток до дедлайна прогона.
LIMIT=1200
DL="${KIT_DEADLINE:-}"
# KIT_DEADLINE не число (до 12 знаков) — берётся файл $W/in/deadline, затем 1200 с.
dl_ok() { case "$1" in '' | *[!0-9]*) return 1 ;; esac; [ "${#1}" -le 12 ]; }
if ! dl_ok "$DL" && [ -f "$W/in/deadline" ]; then DL=$(head -n 1 "$W/in/deadline" 2>/dev/null) || DL=""; fi
if dl_ok "$DL"; then
  LIMIT=$((DL - $(date +%s)))
  [ "$LIMIT" -gt 0 ] || die 67 "лимит времени прогона исчерпан"
fi

PROMPT=$(cat "$PROMPT_FILE") || die 66 "файл промпта не читается"
HD="$W/out/helpers"
mkdir -p "$HD" || die 66 "нет каталога $HD"

# Номер вызова: mkdir атомарен, вызовы параллельны. Предел KIT_HELPER_MAX_CALLS нужен unit-тесту (не создавать 100 тыс.
# каталогов); по умолчанию 100000, как раньше; доступны номера 1…предел−1 (номер 1 пробуется всегда). Верное значение — 1…6 цифр, 1…100000 (сравнение
# через [ ], десятично); иначе умолчание.
MAXN=${KIT_HELPER_MAX_CALLS:-}
case "$MAXN" in '' | *[!0-9]*) MAXN=100000 ;; esac
if [ "${#MAXN}" -gt 6 ] || [ "$MAXN" -lt 1 ] || [ "$MAXN" -gt 100000 ]; then MAXN=100000; fi
N=1
while ! mkdir "$HD/.n$N" 2>/dev/null; do
  N=$((N + 1))
  [ "$N" -lt "$MAXN" ] || die 68 "не удалось занять номер вызова"
done
EVENTS="$HD/$N-$ROLE.jsonl"
# строка старта для сторожа моделей (lib/guard.sh): он видит идущего помощника и забирает его журнал до конца вызова
printf '{"n":%s,"role":"%s","model":"%s"}\n' "$N" "$ROLE" "$MODEL" >>"$W/out/helpers-start.jsonl"

TO=""
if command -v timeout >/dev/null 2>&1; then TO=timeout; elif command -v gtimeout >/dev/null 2>&1; then TO=gtimeout; fi

cd "$W/repo" || die 66 "нет каталога $W/repo"
if [ -n "$TO" ]; then
  "$TO" -k 30s "${LIMIT}s" agy -p "$PROMPT" --agent "$ROLE" --model "$MODEL" \
    --settings /kit/system/agy/settings.json --mode accept-edits --output-format stream-json \
    --log-file "/tmp/agy-helper-$N.log" >"$EVENTS"
else
  agy -p "$PROMPT" --agent "$ROLE" --model "$MODEL" \
    --settings /kit/system/agy/settings.json --mode accept-edits --output-format stream-json \
    --log-file "/tmp/agy-helper-$N.log" >"$EVENTS"
fi
RC=$?

printf '{"n":%s,"role":"%s","model":"%s","code":%s}\n' "$N" "$ROLE" "$MODEL" "$RC" >>"$W/out/helpers.jsonl"

# Ответ: последнее событие result, первое непустое из result.text и result.response — целиком, многострочный текст
# без обрезки строк. Предел KIT_HELPER_MAX_ANSWER байт (по умолчанию 65536); больше — первые байты предела и строка-пометка
# об обрезке (менеджер видит, что ответ неполный; полный ответ — в $EVENTS).
MAXA=${KIT_HELPER_MAX_ANSWER:-}
case "$MAXA" in '' | *[!0-9]*) MAXA=65536 ;; esac
if [ "${#MAXA}" -gt 9 ] || [ "$MAXA" -lt 1 ]; then MAXA=65536; fi
ANS=$(jq -n -R -j '[inputs | fromjson? | objects | select(.type == "result" or .event == "result")] | last // empty
  | [.result | objects | (.text, .response) | strings | select(length > 0)] | first // empty' "$EVENTS" 2>/dev/null) || ANS=""
if [ -n "$ANS" ]; then
  ASZ=$(printf '%s' "$ANS" | LC_ALL=C wc -c | tr -d ' ')
  if [ "$ASZ" -gt "$MAXA" ]; then
    printf '%s' "$ANS" | head -c "$MAXA"
    printf '\n[kit-helper: ответ обрезан: %s байт, показаны первые %s; полный ответ — out/helpers/%s-%s.jsonl]\n' "$ASZ" "$MAXA" "$N" "$ROLE"
  else
    printf '%s\n' "$ANS"
  fi
fi
exit "$RC"
