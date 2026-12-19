#!/usr/bin/env bash
# Сторож моделей (agy): во время прогона раз в KIT_MODEL_GUARD_EVERY забирает журналы из контейнера и сверяет модели
# менеджера, помощников kit-helper и встроенных субагентов agy с заданными (kit.env). Нарушение — docker kill контейнера,
# причина — в файле-метке, run.sh пишет её в сводку (reasons: MODEL_GUARD, model_guard.reason). Обоснование —
# docs/subagent-model.md. Журналы контейнера — недоверенный вход: в причину попадают только роль из белого списка
# и имена моделей по белому набору знаков.

# Инструменты agy, которыми агент сам запускает субагентов. В шапках kit их нет (AGY_TOOLS), поэтому любой такой вызов —
# обход kit: модель субагента выбирает сам agy (inherit/flash/pro), kit её не задаёт.
# Нарушение — любое имя инструмента (tool_name или tool_info.name шага), в котором есть subagent или swarm (без учёта
# регистра); белого списка нет: имена шагов в живом потоке не обязаны совпадать с init.tools.
GUARD_SUBAGENT_RE='subagent|swarm'
GUARD_AWK="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/guard_cmd.awk"
GUARD_ROLES="analyst implementer verifier auditor"
RUN_GD_PID=""

# guard_norm <имя>: имя модели к сравнимому виду: строчные, «(уровень)» и пробелы/подчёркивания → «-», только [a-z0-9._:/-].
guard_norm() {
  printf '%s' "$1" | LC_ALL=C tr 'A-Z_ ' 'a-z--' | LC_ALL=C tr -d '()' | LC_ALL=C tr -cd 'a-z0-9._:/-' |
    sed -E 's/-+/-/g; s/^-//; s/-$//' | LC_ALL=C cut -c1-100
}

# guard_model_ok <заданная> <сообщённая>: 0 — совпадают (после guard_norm) или сообщённая — та же модель без уровня
# рассуждений (заданная = сообщённая + «-low|-medium|-high|-xhigh|-max»).
guard_model_ok() {
  local e r
  e=$(guard_norm "$1"); r=$(guard_norm "$2")
  [ -n "$e" ] && [ -n "$r" ] || return 1
  [ "$e" = "$r" ] && return 0
  case "$e" in "$r"-low | "$r"-medium | "$r"-high | "$r"-xhigh | "$r"-max) return 0 ;; esac
  return 1
}

# _guard_safe <текст>: для причины — белый набор знаков, не длиннее 80.
_guard_safe() { printf '%s' "$1" | LC_ALL=C tr -cd 'A-Za-z0-9._:/ -' | LC_ALL=C cut -c1-80; }

# _guard_calls <events.jsonl>: вызовы инструментов в журнале agy, строки «<имя1>\t<имя2>\t<модель|пусто>\t<команда|пусто>».
# Формат agy (живая проба, tests/fixtures/guard/real-probe): {"event":"step_update","step_update":{"step_type":…,
# "tool_name":…,"tool_info":{"name":…,"parameters":{…}}}} — берутся оба имени, step_type любой; tool_info может отсутствовать
# или быть не объектом — шаг не теряется. Запасной вид — {"event":"tool_call","name":…,"args":{…}}. Команда — CommandLine
# (run_command) или Input (send_command_input), перевод строки — знак \001. Список init.tools — не вызов и не читается.
_guard_calls() {
  [ -f "$1" ] && [ ! -L "$1" ] || return 0
  jq -n -R -r 'def s: if type == "string" then gsub("[\t\r]"; " ") | gsub("\n"; "\u0001") else "" end;
    inputs | fromjson? | objects
    | (if .event == "step_update" then (.step_update | objects
          | {a: .tool_name, b: (.tool_info | if type == "object" then .name else null end),
             p: (.tool_info | if type == "object" then .parameters else null end)})
       elif (.event == "tool_call" or .type == "tool_call" or .type == "tool_use") then
          {a: (.name // .tool // .tool_name), b: null, p: ([.args, .input, .arguments, .parameters] | map(objects) | first)}
       else empty end)
    | select((.a | type) == "string" or (.b | type) == "string")
    | (.p | if type == "object" then . else {} end) as $p
    | ([$p.Model, $p.model, ($p.Subagents | if type == "array" then (.[0] | if type == "object" then .Model else null end) else null end)]
        | map(strings) | first // "") as $m
    | ([$p.CommandLine, $p.command, $p.Command, $p.Input, $p.input] | map(strings) | first // "") as $c
    | "\(.a | s)\t\(.b | s)\t\($m | s)\t\($c | s)"' "$1" 2>/dev/null
}

# guard_cmd_hit <режим cmd|proc> [разрешённые-модели]: stdin — команды (по одной в строке); первая находка запуска agy -p
# мимо kit-helper — «HIT <фрагмент>» в stdout (lib/guard_cmd.awk).
guard_cmd_hit() { LC_ALL=C awk -v mode="$1" -v allowed="${2:-}" -f "$GUARD_AWK" 2>/dev/null; }

# _guard_reported <events.jsonl>: модель, которую сообщил agy (init.model первого init, запасной — result.model последнего
# result), как строка любого вида (сравнение — после guard_norm: «Gemini X (Medium)» и «gemini-x-medium» равны), или пусто.
_guard_reported() {
  [ -f "$1" ] && [ ! -L "$1" ] || return 0
  jq -n -R -r '[inputs | fromjson? | objects] as $e
    | ([$e[] | select(.event == "init") | .init | objects | .model | strings] | first)
      // ([$e[] | select(.event == "result") | .result | objects | .model | strings] | last) // ""' "$1" 2>/dev/null |
    head -n 1 | LC_ALL=C cut -c1-200
}

# guard_scan <агент> <заданные-JSON> <каталог>: проверяет журналы каталога (events.jsonl, helpers-start.jsonl, helpers.jsonl,
# helpers/<n>-<роль>.jsonl). Нарушение — код 1 и одна строка причины в stdout; иначе код 0 и пусто.
# Решения (docs/subagent-model.md, «Пустая или неизвестная модель субагента»):
#   - вызов встроенного субагента agy — нарушение при любой модели, в том числе не указанной (inherit может стать дорогой);
#   - запись помощника kit-helper с пустой, недопустимой или чужой моделью — нарушение (kit пишет модель сам, пусто = подмена);
#   - помощник или менеджер ещё не сообщил модель — не нарушение (agy сообщает её в init/result), сверка — по мере появления.
guard_scan() {
  local agent="$1" exp="$2" d="$3" f t m role n e rep line calls why
  [ "$agent" = agy ] || return 0
  # 1. встроенные субагенты agy — в журнале менеджера и помощников
  for f in "$d/events.jsonl" "$d"/helpers/*.jsonl; do
    [ -f "$f" ] || continue
    calls=$(_guard_calls "$f")
    [ -n "$calls" ] || continue
    line=$(printf '%s\n' "$calls" | LC_ALL=C awk -F '\t' -v re="$GUARD_SUBAGENT_RE" 'tolower($1) ~ re || tolower($2) ~ re { print; exit }')
    if [ -n "$line" ]; then
      t=${line%%	*}; [ -n "$t" ] || { t=${line#*	}; t=${t%%	*}; }
      m=$(printf '%s' "$line" | cut -f3)
      t=$(_guard_safe "$t"); m=$(_guard_safe "$m")
      printf 'встроенный субагент agy: %s, модель %s; kit разрешает только kit-helper с моделью роли\n' "$t" "${m:-не указана}"
      return 1
    fi
    # 1б. обход kit-helper: агент сам запускает agy -p в run_command или send_command_input — нарушение при любой модели
    why=$(printf '%s\n' "$calls" | cut -f4 | grep -v '^$' | guard_cmd_hit cmd | head -n 1)
    if [ -n "$why" ]; then
      printf 'запуск agy в режиме печати мимо kit-helper: %s\n' "$(_guard_safe "${why#HIT }")"
      return 1
    fi
  done
  # 2. реестр помощников (старт и итог): модель роли — ровно заданная
  for f in "$d/helpers-start.jsonl" "$d/helpers.jsonl"; do
    [ -f "$f" ] && [ ! -L "$f" ] || continue
    while IFS='	' read -r n role m; do
      case " $GUARD_ROLES " in *" $role "*) ;; *) continue ;; esac
      e=$(printf '%s' "$exp" | jq -r --arg r "$role" '.[$r] // ""' 2>/dev/null)
      if [ -z "$m" ] || ! guard_model_ok "$e" "$m"; then
        m=$(_guard_safe "$m")
        printf 'помощник %s: модель %s вместо %s\n' "$role" "${m:-не указана}" "$(_guard_safe "$e")"
        return 1
      fi
    done < <(jq -n -R -r 'inputs | fromjson? | objects | [(.n | tostring), (.role | strings), ((.model | strings) // "")] | @tsv' "$f" 2>/dev/null)
  done
  # 3. что сообщил сам agy в журнале помощника
  for f in "$d"/helpers/*.jsonl; do
    [ -f "$f" ] && [ ! -L "$f" ] || continue
    role=$(basename "$f" .jsonl); n=${role%%-*}; role=${role#*-}
    case " $GUARD_ROLES " in *" $role "*) ;; *) continue ;; esac
    rep=$(_guard_reported "$f")
    [ -n "$rep" ] || continue
    e=$(printf '%s' "$exp" | jq -r --arg r "$role" '.[$r] // ""' 2>/dev/null)
    if ! guard_model_ok "$e" "$rep"; then
      printf 'помощник %s (вызов %s): agy сообщил модель %s вместо %s\n' "$role" "$(_guard_safe "$n")" "$(_guard_safe "$rep")" "$(_guard_safe "$e")"
      return 1
    fi
  done
  # 4. менеджер
  rep=$(_guard_reported "$d/events.jsonl")
  if [ -n "$rep" ]; then
    e=$(printf '%s' "$exp" | jq -r '.manager // ""' 2>/dev/null)
    if ! guard_model_ok "$e" "$rep"; then
      printf 'менеджер: agy сообщил модель %s вместо %s\n' "$(_guard_safe "$rep")" "$(_guard_safe "$e")"
      return 1
    fi
  fi
  return 0
}

# guard_procs <заданные-JSON>: stdin — вывод `docker top <cid> -o pid,args`. Любой процесс agy в режиме печати мимо kit
# (не менеджер с --log-file /tmp/agy.log и не помощник kit-helper с --log-file /tmp/agy-helper-<n>.log, оба с --model из
# заданных) — нарушение при любой модели; sh/bash -c '<текст>' разбирается как команда. Код 1 и причина — в stdout.
guard_procs() {
  local allowed hit
  allowed=$(printf '%s' "$1" | jq -r '[.[] | strings] | unique | join(" ")' 2>/dev/null)
  hit=$(guard_cmd_hit proc "$allowed" | head -n 1)
  [ -n "$hit" ] || return 0
  printf 'процесс agy в режиме печати мимо kit-helper: %s\n' "$(_guard_safe "${hit#HIT }")"
  return 1
}

# guard_fetch_helpers <контейнер> <каталог>: забирает журналы помощников из реестра старта каталога в <каталог>/helpers
# (последние 50); журнал, который есть в реестре, но не забран (нет или больше 4 МБ), — строка «<n>-<роль>» в stdout.
guard_fetch_helpers() {
  local cid="$1" dir="$2" hf
  [ -f "$dir/helpers-start.jsonl" ] || return 0
  mkdir -p "$dir/helpers" || return 0
  jq -n -R -r --arg r "$GUARD_ROLES" '($r | split(" ")) as $ok | inputs | fromjson? | objects
    | select((.n | type) == "number") | select(.role as $x | ($x | type) == "string" and ($ok | index($x)) != null)
    | "\(.n)-\(.role).jsonl"' "$dir/helpers-start.jsonl" 2>/dev/null | tail -n 50 | while IFS= read -r hf; do
    case "$hf" in *[!a-z0-9.-]*) continue ;; esac
    rm -f "$dir/helpers/$hf"
    run_fetch_file "$cid" "/work/out/helpers/$hf" "$dir/helpers" 4194304 >/dev/null 2>&1 || printf '%s\n' "${hf%.jsonl}"
  done
}

# run_guard_final <контейнер> <агент> <заданные-JSON> <каталог-out>: финальная сверка после выхода контейнера (события
# и helpers.jsonl уже забраны в каталог): забирает helpers-start.jsonl и журналы помощников, вызывает guard_scan.
# Нарушение — код 1 и причина в stdout. Слепые места (журнал не прочитан) — в RUN_GUARD_BLIND (текст).
RUN_GUARD_BLIND=""
run_guard_final() {
  local cid="$1" agent="$2" exp="$3" out="$4" miss
  [ "$agent" = agy ] || return 0
  run_fetch_file "$cid" /work/out/helpers-start.jsonl "$out" 4194304 >/dev/null 2>&1 || true
  miss=$(guard_fetch_helpers "$cid" "$out" | head -n 5 | tr '\n' ' ')
  [ -f "$out/events.jsonl" ] || RUN_GUARD_BLIND="${RUN_GUARD_BLIND:+$RUN_GUARD_BLIND; }events.jsonl не прочитан"
  [ -z "$miss" ] || RUN_GUARD_BLIND="${RUN_GUARD_BLIND:+$RUN_GUARD_BLIND; }не прочитаны журналы помощников: ${miss% }"
  guard_scan "$agent" "$exp" "$out"
}

# guard_every_secs: период сторожа в секундах — KIT_MODEL_GUARD_EVERY (по умолчанию 5s), но не больше 5 с (больше — урезается;
# нечитаемое значение — 5 с).
GUARD_EVERY_MAX=5
guard_every_secs() {
  local v
  v=$(run_secs "${KIT_MODEL_GUARD_EVERY:-5s}") || v=$GUARD_EVERY_MAX
  [ "$v" -le "$GUARD_EVERY_MAX" ] || v=$GUARD_EVERY_MAX
  printf '%s\n' "$v"
}

# run_guard_start <контейнер> <агент> <заданные-JSON> <файл-метки> <каталог>: фоновая подоболочка по образцу хода работы.
# Раз в KIT_MODEL_GUARD_EVERY (по умолчанию 5s, не больше 5s) забирает events.jsonl, helpers-start.jsonl, helpers.jsonl и журналы
# помощников из реестра старта (последние 50), вызывает guard_scan; при нарушении пишет причину в файл-метку, печатает её
# в stderr и убивает контейнер (docker kill). Только agy; у других агентов не запускается.
run_guard_start() {
  local cid="$1" agent="$2" exp="$3" flag="$4" dir="$5" every ppid_host="$$"
  [ "$agent" = agy ] || return 0
  every=$(guard_every_secs)
  run_guard_stop
  rm -f "$flag" "$flag.blind"
  rm -rf "$dir"
  mkdir -p "$dir/helpers" || return 0
  (
    spid=""
    # shellcheck disable=SC2046  # pid без пробелов
    trap 'kill $(jobs -p) 2>/dev/null; exit 0' TERM
    while :; do
      kill -0 "$ppid_host" 2>/dev/null || exit 0
      sleep "$every" &
      spid=$!
      wait "$spid" || exit 0
      kill -0 "$ppid_host" 2>/dev/null || exit 0
      for f in events.jsonl helpers-start.jsonl helpers.jsonl; do
        rm -f "$dir/$f"
        if run_fetch_file "$cid" "/work/out/$f" "$dir" 4194304 >/dev/null 2>&1; then
          : >"$dir/.seen-$f"
        elif [ -e "$dir/.seen-$f" ]; then
          printf '%s перестал читаться (больше 4 МБ или удалён)\n' "$f" >>"$flag.blind"
        fi
      done
      # журнал только что запущенного помощника может ещё не появиться: незабранные журналы отмечает финальная сверка
      guard_fetch_helpers "$cid" "$dir" >/dev/null
      why=""
      if ! why=$(guard_scan "$agent" "$exp" "$dir"); then :
      elif docker top "$cid" -o pid,args >"$dir/ps.txt" 2>/dev/null; then
        why=$(guard_procs "$exp" <"$dir/ps.txt") && why=""
      else
        printf 'список процессов контейнера недоступен (docker top)\n' >>"$flag.blind"
      fi
      [ -n "$why" ] || continue
      printf '%s\n' "$why" >"$flag"
      printf 'сторож моделей: прогон остановлен: %s\n' "$why" >&2
      docker kill "$cid" >/dev/null 2>&1 || true
      exit 0
    done
  ) &
  RUN_GD_PID=$!
  RUN_GD_FLAG="$flag"
}

run_guard_stop() {
  local kids
  if [ -n "${RUN_GD_PID:-}" ]; then
    # сторож умер раньше конца круга, не оставив причины, — слепое место
    if ! kill -0 "$RUN_GD_PID" 2>/dev/null && [ -n "${RUN_GD_FLAG:-}" ] && [ ! -s "$RUN_GD_FLAG" ]; then
      printf 'сторож завершился раньше прогона\n' >>"$RUN_GD_FLAG.blind"
    fi
    kids=$(run_descendants "$RUN_GD_PID")
    kill "$RUN_GD_PID" 2>/dev/null || true
    # shellcheck disable=SC2086
    [ -z "$kids" ] || kill $kids 2>/dev/null || true
    wait "$RUN_GD_PID" 2>/dev/null || true
    RUN_GD_PID=""
  fi
}

# run_guard_blind <файл-метки>: слепые места сторожа во время круга (текст одной строкой) или пусто.
run_guard_blind() {
  [ -s "$1.blind" ] && [ ! -L "$1.blind" ] || return 0
  sort -u "$1.blind" | head -n 5 | tr '\n' ';' | sed 's/;$//; s/;/; /g' | LC_ALL=C cut -c1-300
}

# run_guard_fired <файл-метки>: сторож сработал — код 0 и причина (первая строка, белый набор) в stdout; иначе код 1.
run_guard_fired() {
  [ -s "$1" ] && [ ! -L "$1" ] || return 1
  head -n 1 "$1" | LC_ALL=C cut -c1-300
}
