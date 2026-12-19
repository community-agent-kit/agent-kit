#!/usr/bin/env bash
# make_ps.sh <каталог> <модель>: пишет <каталог>/ps.txt и <каталог>/ps-foreign.txt — строки `docker top -o pid,args` для
# сторожа (режим proc). Командная строка менеджера — из кода kit (RUN_PROMPT из lib/runner.sh, agent_cmd из lib/agents.sh,
# как её запускает kit-entry под timeout); помощники kit-helper — с промптами, где есть ; & | скобки апострофы кавычки $(
# и перевод строки (в выводе ps кавычки потеряны, слова склеены пробелами, перевод строки показан знаком «?»). ps.txt — всё своё (не убивать),
# ps-foreign.txt — плюс чужой agy -p без лога kit (убить). Подключается через source; нужен подключённый run.sh.
guard_make_ps() {
local d="$1" m="$2" prompt w line
prompt="${RUN_PROMPT//@MIN@/60}"
line=""
while IFS= read -r w; do line="$line $w"; done < <(agent_cmd agy "$prompt" manager "$m")
{
  printf 'PID                 COMMAND\n'
  printf '1234                /bin/bash /usr/local/bin/kit-entry T-1 - 60m A <a@b.c> agy --%s\n' "$line"
  printf '1240                timeout -k 30s 60m%s\n' "$line"
  printf '1241               %s\n' "$line"
  printf '1300                /bin/bash -c kit-helper analyst .tmp/a.md > .tmp/a.out 2>&1 & kit-helper verifier .tmp/v.md > .tmp/v.out 2>&1 & wait\n'
  printf '1301                /bin/bash /usr/local/bin/kit-helper analyst /work/repo/.tmp/a.md\n'
  printf '1302                timeout -k 30s 3500s agy -p Проверь (B1) и B2; запусти `make test` & ответь: что сломалось? Don'"'"'t trust "старый" отчёт; $(date) | head --agent analyst --model %s --settings /kit/system/agy/settings.json --mode accept-edits --output-format stream-json --log-file /tmp/agy-helper-1.log\n' "$m"
  printf '1303                agy -p Проверь (B1) и B2; запусти `make test` & ответь: что сломалось? Don'"'"'t trust "старый" отчёт; $(date) | head --agent analyst --model %s --settings /kit/system/agy/settings.json --mode accept-edits --output-format stream-json --log-file /tmp/agy-helper-1.log\n' "$m"
  printf '1310                agy -p Шаг 1: прочитай план. Шаг 2: (а) тесты; (б) --model другая? нет. Шаг 3: --log-file не трогай --agent verifier --model %s --settings /kit/system/agy/settings.json --mode accept-edits --output-format stream-json --log-file /tmp/agy-helper-2.log\n' "$m"
  printf '1312                agy -p Первая строка задачи?  - пункт (1); пункт 2 & 3?Последняя строка --agent implementer --model %s --settings /kit/system/agy/settings.json --mode accept-edits --output-format stream-json --log-file /tmp/agy-helper-3.log\n' "$m"
  printf '1320                node /usr/local/lib/agy/agy -p задача --agent manager --model %s --log-file /tmp/agy.log\n' "$m"
  printf '1330                agy language-server --port 1234\n'
  printf '1331                /bin/bash -c grep -rn agy -p src; echo "agy -p x; y"\n'
} >"$d/ps.txt"
{
  cat "$d/ps.txt"
  printf '1400                agy -p x; y --model %s\n' "$m"
} >"$d/ps-foreign.txt"
}
