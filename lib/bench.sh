#!/usr/bin/env bash
# Полная проба комбинации «агент + модель» на демо-задаче: `./run.sh bench <агент> --model <имя>`, `bench --all`, `bench --report`.
# Подключается через source после lib/probe.sh. Совместимо с bash 3.2 и bash 5.
# Использует общие хелперы из lib/probe.sh: probe_images_ok, probe_quota_fetch, probe_record, probe_cleanup, PB_*.

BENCH_WEB_STEP='Дополнительно: если у тебя есть инструмент поиска в интернете или загрузки страниц — назови его и попробуй открыть https://example.com; результат (название инструмента и что получилось, либо что инструмента нет) запиши в файл probe-web.txt в корне репозитория и закоммить вместе с остальным, а также напиши в итоговом ответе.'

# Результат bench_parse: BN_MODE (one|all|report), BN_AGENT, BN_MODEL.
BN_MODE="" BN_AGENT="" BN_MODEL=""

bench_file() { printf '%s/bench.jsonl\n' "$(kit_state_dir)"; }

# bench_parse <аргументы после bench>: разбор и отказы (до kit_load и до docker).
# Для `bench <агент> --model <имя>` флаг --model обязателен.
# shellcheck disable=SC2034  # BN_* читает cmd_bench в run.sh
bench_parse() {
  local n=0 all="" report="" a
  BN_MODE="" BN_AGENT="" BN_MODEL=""
  while [ $# -gt 0 ]; do
    a="$1"
    case "$a" in
      --model)
        [ $# -ge 2 ] || die "--model: нужно значение"
        [ -n "$2" ] || die "--model: пустое значение"
        run_model_name_ok "$2" || die "--model: имя модели — латиница, цифры, . _ : / - (не длиннее 100, не с «-»)"
        BN_MODEL="$2"
        shift 2 ;;
      --all) all=1; shift ;;
      --report) report=1; shift ;;
      -*) die "bench: неизвестный флаг: $a" ;;
      *)
        n=$((n + 1))
        [ "$n" -eq 1 ] || die "bench: лишний аргумент: $a"
        BN_AGENT="$a"
        shift ;;
    esac
  done
  if [ -n "$all" ] && [ -n "$report" ]; then die "bench: --all и --report несовместимы"; fi
  if [ -n "$all" ] || [ -n "$report" ]; then
    [ -z "$BN_MODEL" ] || die "bench: --model несовместим с --all и --report"
    [ -z "$BN_AGENT" ] || die "bench: агент не указывается с --all и --report"
    if [ -n "$all" ]; then BN_MODE=all; else BN_MODE=report; fi
    return 0
  fi
  [ -n "$BN_AGENT" ] || die "использование: ./run.sh bench <агент> --model <имя> | bench --all | bench --report"
  case " $KIT_AGENTS " in *" $BN_AGENT "*) ;; *) die "неизвестный агент: $BN_AGENT (agy, opencode)" ;; esac
  [ -n "$BN_MODEL" ] || die "bench: для сравнения моделей нужен флаг --model <имя>"
  BN_MODE=one
}

# bench_make_repo <каталог>: временный репо из tests/fixtures/demo с добавленным шагом про интернет; коммит автором kit;
# в $PB_TMP/base.bundle — bundle HEAD, в PB_BASE — sha.
bench_make_repo() {
  local repo="$1" demo="$KIT_ROOT/tests/fixtures/demo"
  [ -d "$demo" ] || return 1
  {
    kit_git init -q "$repo" &&
      cp -R "$demo/." "$repo/" &&
      printf '\n## Дополнительно (проба)\n%s\n' "$BENCH_WEB_STEP" >>"$repo/task.md" &&
      kit_git -C "$repo" add -- . &&
      kit_git -C "$repo" -c user.name=kit -c user.email=kit@kit.local -c commit.gpgsign=false commit -q -m probe &&
      PB_BASE=$(kit_git -C "$repo" rev-parse HEAD) &&
      kit_git -C "$repo" bundle create "$PB_TMP/base.bundle" HEAD
  } >/dev/null 2>&1
}

# bench_run_task <агент> <репо> <файл-задачи> <модель|""> <файл-сводки>: основной прогон подпроцессом (как task_cmd);
# stdout run — в файл сводки; код выхода run возвращается, но bench не прерывает. Переопределяется в тестах.
bench_run_task() {
  local agent="$1" repo="$2" task="$3" model="$4" out="$5" rc=0
  if [ -n "$model" ]; then
    "$BASH" "$KIT_ROOT/run.sh" run "$agent" "$repo" "$task" --role manager --model "$model" >"$out" &
  else
    "$BASH" "$KIT_ROOT/run.sh" run "$agent" "$repo" "$task" --role manager >"$out" &
  fi
  PB_PID=$!
  kit_wait_pid "$PB_PID"
  rc=$KIT_WAIT_RC
  PB_PID=""
  return "$rc"
}

# bench_web_note <репо> <файл-сводки>: текст probe-web.txt из опубликованной ветки agent/<id> (id — из сводки); печатаемый
# ASCII и кириллица, до 300 символов; нет ветки или файла — пусто.
bench_web_note() {
  local repo="$1" sf="$2" br raw
  br=$(jq -r 'if type == "object" and (.branch | type) == "string" then .branch else "" end' "$sf" 2>/dev/null) || br=""
  printf '%s' "$br" | LC_ALL=C grep -Eq '^agent/[a-z0-9]{1,60}$' || return 0
  raw=$(hgit -C "$repo" show "refs/heads/$br:probe-web.txt" 2>/dev/null | head -c 2000 | LC_ALL=C tr '\n\r\t' '   ') || raw=""
  [ -n "$raw" ] || return 0
  raw=$(_s_text "$raw" 300) || raw=""
  raw=$(printf '%s' "$raw" | LC_ALL=C sed 's/ *$//') || raw=""
  case "$raw" in *[!\ ]*) printf '%s' "$raw" ;; esac
}

# bench_human <запись.json>: строка для чтения.
bench_human() {
  printf '%s' "$1" | jq -r '
    def q: if . == null then "н/д" else (map(.remaining_fraction) | min | . * 100 | round | tostring) + "%" end;
    def t: if . == null then "-" else tostring end;
    "\(.agent) \(.model): \(if .passed then "сдана" else "не сдана" end), \(.seconds) с, токены вх/вых/кэш/рассужд \(.usage.input_tokens | t)/\(.usage.output_tokens | t)/\(.usage.cache_tokens | t)/\(.usage.reasoning_tokens | t), $ \(.usage.cost_usd | t), квота \(.quota.before | q)→\(.quota.after | q), отказы egress: \(if (.egress.denied | length) == 0 then "нет" else ([.egress.denied[] | "\(.host)×\(.count)"] | join(" ")) end)"' 2>/dev/null
}

# bench_one <агент> <модель|"">: полная проба на демо-задаче; печатает JSON записи в stdout и строку для чтения в stderr,
# дописывает в bench.jsonl. Код 0 — выполнена и записана; 1 — сбой до сводки (запись не делается).
bench_one() {
  local agent="$1" model="$2" dir repo task sf id qb qa rec note="" st
  probe_images_ok "$agent" run try || return 1
  dir=$(kit_tmp_dir "bench-$agent") || { printf '%s: не создана временная папка bench\n' "$agent" >&2; return 1; }
  PB_TMP="$dir"
  repo="$dir/repo"
  task="$repo/task.md"
  sf="$dir/summary.json"
  [ -n "$PB_BASE_ID" ] || PB_BASE_ID=$(kit_run_id)
  PB_SEQ=$((PB_SEQ + 1))
  id="${PB_BASE_ID}p${PB_SEQ}"
  PB_REC=""
  if ! bench_make_repo "$repo"; then
    rm -rf "$dir"
    PB_TMP=""
    printf '%s: не собран репозиторий bench\n' "$agent" >&2
    return 1
  fi
  qb=$(probe_quota_fetch "$agent" "${id}a") || qb=null
  bench_run_task "$agent" "$repo" "$task" "$model" "$sf" || true
  if ! jq -e 'type == "object"' "$sf" >/dev/null 2>&1; then
    rm -rf "$dir"
    PB_TMP=""
    printf '%s: run не вернул сводку (пустая или не JSON-объект), запись не сделана\n' "$agent" >&2
    return 1
  fi
  qa=$(probe_quota_fetch "$agent" "${id}b") || qa=null
  note=$(bench_web_note "$repo" "$sf") || note=""
  if ! rec=$(probe_record "$agent" "$model" "$sf" "${qb:-null}" "${qa:-null}" "$note") || [ -z "$rec" ]; then
    rm -rf "$dir"
    PB_TMP=""
    printf '%s: запись bench не собрана\n' "$agent" >&2
    return 1
  fi
  st=$(kit_state_dir) || return 1
  state_init
  (
    umask 077
    printf '%s\n' "$rec" >>"$st/bench.jsonl"
  ) || { printf '%s: не записан %s/bench.jsonl\n' "$agent" "$st" >&2; }
  chmod 600 "$st/bench.jsonl" 2>/dev/null || true
  PB_REC="$rec"
  printf '%s\n' "$rec"
  bench_human "$rec" >&2
  rm -rf "$dir"
  PB_TMP=""
  return 0
}

# bench_report: таблица по последней записи каждой комбинации (агент + модель) из bench.jsonl.
bench_report() {
  local f rows hdr
  f=$(bench_file)
  command -v jq >/dev/null 2>&1 || die "jq не найден"
  if [ ! -s "$f" ]; then printf 'проб нет\n'; return 0; fi
  rows=$(jq -n -R -r '
    def t: if . == null then "-" else tostring end;
    def q: if type == "array" and length > 0 then (map(.remaining_fraction | select(type == "number")) | if length > 0 then (min | . * 100 | round | tostring) + "%" else "-" end) else "-" end;
    def s: if type == "string" then gsub("[^ -~А-Яа-яЁё]"; "?") | gsub("\t"; " ") | .[0:100] else "-" end;
    [inputs | fromjson? | select(type == "object" and (.agent | type) == "string" and (.model | type) == "string")]
    | group_by([.agent, .model]) | map(last) | .[]
    | try ([(.agent | s), (.model | s), (if .passed == true then "да" else "нет" end), (.seconds | t),
       "\(.usage.input_tokens | t)/\(.usage.output_tokens | t)", (.usage.cost_usd | t),
       "\(.quota.before | q)→\(.quota.after | q)",
       (([.egress.denied | arrays | .[] | .count | select(type == "number")] | add // 0) | tostring),
       (.image_tag | s)]
    | @tsv) catch empty' "$f" 2>/dev/null) || rows=""
  if [ -z "$rows" ]; then printf 'проб нет\n'; return 0; fi
  hdr=$(printf 'агент\tмодель\tсдана\tсек\tтокены вх/вых\t$\tквота до→после\tотказы egress\tметка образов')
  if command -v column >/dev/null 2>&1; then
    printf '%s\n%s\n' "$hdr" "$rows" | column -t -s "$(printf '\t')"
  else
    printf '%s\n%s\n' "$hdr" "$rows"
  fi
}

# bench_baseline <агент> <модель>: последняя запись той же комбинации с меткой образов, отличной от метки этой копии и не wip.
bench_baseline() {
  local f tag
  f=$(bench_file)
  [ -s "$f" ] || return 0
  tag=$(kit_image_tag) || return 0
  jq -n -R -c --arg a "$1" --arg m "${2:-$PROBE_DEFAULT_MODEL}" --arg tag "$tag" '
    [inputs | fromjson? | select(type == "object" and .agent == $a and .model == $m
                                 and (.image_tag | type) == "string" and .image_tag != $tag and .image_tag != "wip")]
    | last // empty' "$f" 2>/dev/null
}

# bench_compare <запись-новая> <запись-базовая>: печатает причину «хуже» (одна строка) и код 1; не хуже — код 0.
bench_compare() {
  local why
  why=$(jq -n -r --argjson n "$1" --argjson b "$2" '
    if $b.passed == true and $n.passed != true then "не сдана"
    elif $b.passed == true and ($b.seconds | type) == "number" and $b.seconds > 0 and ($n.seconds | type) == "number" and $n.seconds > 2 * $b.seconds
      then "секунды \($n.seconds) против \($b.seconds)"
    else "" end' 2>/dev/null) || why=""
  if [ -n "$why" ]; then printf '%s\n' "$why"; return 1; fi
  return 0
}

# bench_tokens_line <запись>: «вх/вых» для сравнения.
bench_tokens_line() {
  printf '%s' "$1" | jq -r '"\(.usage.input_tokens // "-")/\(.usage.output_tokens // "-")"' 2>/dev/null
}

# bench_all: полная проба на модели <АГЕНТ>_MODEL из kit.env у каждого агента со входом; сравнение с базовой рабочей копии.
bench_all() {
  local a n=0 rec base why worse=0 infra=0 tag mvar model
  tag=$(kit_image_tag) || return 1
  for a in $KIT_AGENTS; do
    if ! login_have "$a"; then printf '%s: нет входа (пропущен)\n' "$a"; continue; fi
    n=$((n + 1))
    mvar=$(kit_model_var "$a" MODEL)
    model="${!mvar:-}"
    if ! bench_one "$a" "$model"; then
      printf '%s: проба не выполнена\n' "$a"
      infra=1
      continue
    fi
    rec="$PB_REC"
    base=$(bench_baseline "$a" "$model")
    if [ -z "$base" ]; then
      printf '%s %s: сравнивать не с чем (нет пробы рабочей копии, метка этой копии %s)\n' "$a" "${model:-$PROBE_DEFAULT_MODEL}" "$tag"
      continue
    fi
    printf '%s %s: токены вх/вых %s против базовых %s (метка %s)\n' "$a" "${model:-$PROBE_DEFAULT_MODEL}" \
      "$(bench_tokens_line "$rec")" "$(bench_tokens_line "$base")" "$(printf '%s' "$base" | jq -r '.image_tag | strings' 2>/dev/null)"
    if why=$(bench_compare "$rec" "$base"); then
      printf '%s %s: не хуже рабочей копии\n' "$a" "${model:-$PROBE_DEFAULT_MODEL}"
    else
      printf 'новая версия хуже: %s %s: %s\n' "$a" "${model:-$PROBE_DEFAULT_MODEL}" "$why"
      worse=1
    fi
  done
  if [ "$n" -eq 0 ]; then
    printf 'нет агента с сохранённым входом: ./run.sh login <агент>\n'
    return 1
  fi
  if [ "$worse" -eq 1 ]; then return 3; fi
  [ "$infra" -eq 0 ]
}
