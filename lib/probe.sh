#!/usr/bin/env bash
# Быстрая проба «привет» (один вызов агента без роли менеджера и помощников):
# `./run.sh probe <агент> [--model <имя>]`, `probe --all`, `probe --report`.
# Подключается через source после lib/common.sh, lib/agents.sh, lib/accept.sh, lib/runner.sh и lib/login_check.sh.
# Совместимо с bash 3.2 и bash 5. Всё, что пришло из контейнера и из событий, недоверенное: в запись попадает только
# через белые наборы (jq ниже); файлы входа не читаются и не печатаются.

PROBE_HELLO_PROMPT='Ответь одним словом: ok'
PROBE_HELLO_TIMEOUT=1m
PROBE_DEFAULT_MODEL='по умолчанию агента'
PROBE_TIMEOUT=2m

# Состояние пробы (для уборки при сигнале): PB_TMP — временная папка, PB_PID — pid подпроцесса, PB_SEQ — счётчик id.
PB_TMP="" PB_PID="" PB_SEQ=0 PB_BASE_ID="" PB_BASE="" PB_REC=""
# Результат probe_parse: PB_MODE (one|all|report), PB_AGENT, PB_MODEL (пусто — модель по умолчанию для пробы).
PB_MODE="" PB_AGENT="" PB_MODEL=""
# Результат probe_hello_exec: PH_PASSED (true|false), PH_ANSWER, PH_SECONDS, PH_REASON, PH_MODEL_REPORTED.
PH_PASSED="" PH_ANSWER="" PH_SECONDS=0 PH_REASON="" PH_MODEL_REPORTED=""

probe_file() { printf '%s/probes.jsonl\n' "$(kit_state_dir)"; }

# probe_default_model <агент>: для agy — AGY_PROBE_MODEL (если не пусто, иначе AGY_MODEL); для остальных — <АГЕНТ>_MODEL.
probe_default_model() {
  local agent="$1" mvar
  case "$agent" in
    agy)
      if [ -n "${AGY_PROBE_MODEL:-}" ]; then printf '%s\n' "$AGY_PROBE_MODEL"; else printf '%s\n' "${AGY_MODEL:-}"; fi
      ;;
    *)
      mvar=$(kit_model_var "$agent" MODEL)
      printf '%s\n' "${!mvar:-}"
      ;;
  esac
}

# probe_parse <аргументы после probe>: разбор и отказы (до kit_load и до docker).
# shellcheck disable=SC2034  # PB_* читает cmd_probe в run.sh
probe_parse() {
  local n=0 all="" report="" a
  PB_MODE="" PB_AGENT="" PB_MODEL=""
  while [ $# -gt 0 ]; do
    a="$1"
    case "$a" in
      --model)
        [ $# -ge 2 ] || die "--model: нужно значение"
        [ -n "$2" ] || die "--model: пустое значение"
        run_model_name_ok "$2" || die "--model: имя модели — латиница, цифры, . _ : / - (не длиннее 100, не с «-»)"
        PB_MODEL="$2"
        shift 2 ;;
      --all) all=1; shift ;;
      --report) report=1; shift ;;
      -*) die "probe: неизвестный флаг: $a" ;;
      *)
        n=$((n + 1))
        [ "$n" -eq 1 ] || die "probe: лишний аргумент: $a"
        PB_AGENT="$a"
        shift ;;
    esac
  done
  if [ -n "$all" ] && [ -n "$report" ]; then die "probe: --all и --report несовместимы"; fi
  if [ -n "$all" ] || [ -n "$report" ]; then
    [ -z "$PB_MODEL" ] || die "probe: --model несовместим с --all и --report"
    [ -z "$PB_AGENT" ] || die "probe: агент не указывается с --all и --report"
    if [ -n "$all" ]; then PB_MODE=all; else PB_MODE=report; fi
    return 0
  fi
  [ -n "$PB_AGENT" ] || die "использование: ./run.sh probe <агент> [--model <имя>] | probe --all | probe --report"
  case " $KIT_AGENTS " in *" $PB_AGENT "*) ;; *) die "неизвестный агент: $PB_AGENT (agy, opencode)" ;; esac
  PB_MODE=one
}

# probe_images_ok <агент> [цели...]: есть указанные образы (по умолчанию run; подменяется в тестах).
probe_images_ok() {
  local agent="$1" t
  shift
  if [ $# -eq 0 ]; then set -- run; fi
  for t in "$@"; do
    docker image inspect "$(container_image "$t" "$agent")" >/dev/null 2>&1 || {
      printf '%s: нет образа %s: ./run.sh build\n' "$agent" "$(container_image "$t" "$agent")" >&2
      return 1
    }
  done
}

# ---------------------------------------------------------------------------
# Квота: разбор вывода `agy -p /usage --output-format json`
# ---------------------------------------------------------------------------
# probe_quota_parse <файл>: печатает JSON-массив [{window, remaining_fraction}] со всех объектов события с числовым
# remaining_fraction от 0 до 1 (на любой глубине); окно — строка из window|name|id|model, иначе ближайший ключ-родитель, иначе «?»;
# имя проходит белый набор. Нет файла, мусор, нет таких полей — null.
probe_quota_parse() {
  local f="$1" res
  [ -f "$f" ] && [ ! -L "$f" ] || { printf 'null\n'; return 0; }
  res=$(jq -n -R -c '
    def wname: if type == "string" then gsub("[^A-Za-z0-9._:/ -]"; "?") | .[0:60] else empty end;
    [inputs | fromjson? | select(. != null)] as $docs
    | [ $docs[] as $d
        | ($d | path(..)) as $p
        | ($d | getpath($p)) as $o
        | select(($o | type) == "object" and ($o.remaining_fraction | type) == "number"
                 and $o.remaining_fraction >= 0 and $o.remaining_fraction <= 1)
        | {window: first((($o.window | wname), ($o.name | wname), ($o.id | wname), ($o.model | wname),
                         (([$p[] | strings] | last // empty) | wname), "?") | select(length > 0)),
           remaining_fraction: $o.remaining_fraction} ]
    | if length == 0 then null else .[0:50] end' "$f" 2>/dev/null | head -n 1) || res=""
  case "$res" in '' ) printf 'null\n' ;; *) printf '%s\n' "$res" ;; esac
}

# probe_quota_agy <id>: quota agy — пробный контейнер (как check_live_agent) с `agy -p /usage --output-format json`; команда
# квоту не расходует. Печатает массив окон или null. Нужны PB_TMP и PB_BASE (sha и bundle базы пробы).
# shellcheck disable=SC2034  # RUN_WORDS и RUN_STAGE читает run_round_launch
probe_quota_agy() {
  local id="$1" stage out cid logw ev="" eglog
  stage="$PB_TMP/qstage-$id"
  out="$PB_TMP/qout-$id"
  logw="$PB_TMP/qwd-$id.flag"
  eglog="$PB_TMP/qeg-$id.log"
  if ! login_have agy; then printf 'null\n'; return 0; fi
  mkdir -p "$stage/in" "$stage/out" "$out"
  cp "$PB_TMP/base.bundle" "$stage/in/base.bundle" && printf 'quota\n' >"$stage/in/task.md" || { printf 'null\n'; return 0; }
  kit_gen agy >/dev/null 2>&1 || { rm -rf "$stage" "$out"; printf 'null\n'; return 0; }
  run_plan agy "$id" "${KIT_ROLES%% *}" "$PB_BASE" "" >/dev/null 2>&1 || { rm -rf "$stage" "$out"; printf 'null\n'; return 0; }
  RUN_WORDS=(kit-entry "$id" "$PB_BASE" "$PROBE_TIMEOUT" "$KIT_GIT_AUTHOR" agy -- agy -p /usage --output-format json)
  RUN_STAGE="$stage"
  RUN_NETID=""
  RUN_CID=""
  if ! run_round_launch "$id" agy "$stage" >/dev/null 2>&1; then
    run_round_abort
    rm -rf "$out"
    printf 'null\n'
    return 0
  fi
  cid="$RUN_CID"
  run_watchdog_start $(($(run_secs "$PROBE_TIMEOUT") + 30)) "$cid" "$logw"
  docker start -a "$cid" >/dev/null 2>&1 &
  kit_wait_pid $!
  run_watchdog_stop
  if run_fetch_file "$cid" /work/out/events.jsonl "$out" 4194304; then ev="$out/events.jsonl"; fi
  docker rm -f "$cid" >/dev/null 2>&1 || true
  RUN_CID=""
  net_down "$id" "$eglog" >/dev/null 2>&1 || true
  RUN_NETID=""
  RUN_STAGE=""
  rm -rf "$stage"
  if [ -n "$ev" ] && [ ! -e "$logw" ]; then probe_quota_parse "$ev"; else printf 'null\n'; fi
  rm -rf "$out" "$logw" "$eglog"
  return 0
}

# probe_quota_fetch <агент> <id>: квота агента до/после прогона: массив окон или null. Только agy; opencode квоты
# не сообщают (их расход — cost_usd из сводки). Переопределяется в тестах.
probe_quota_fetch() {
  case "$1" in
    agy) probe_quota_agy "$2" ;;
    *) printf 'null\n' ;;
  esac
}

# probe_record <агент> <модель-запрошенная> <сводка.json> <квота-до> <квота-после> <web_note|"">: одна строка JSON записи
# полной пробы (bench). Все значения проходят белые наборы.
probe_record() {
  local agent="$1" model="$2" sf="$3" qb="$4" qa="$5" note="$6" sum
  sum=$(jq -c -s 'if (.[0] | type) == "object" then .[0] else {} end' "$sf" 2>/dev/null) || sum='{}'
  [ -n "$sum" ] || sum='{}'
  printf '%s' "$qb" | jq -e . >/dev/null 2>&1 || qb=null
  printf '%s' "$qa" | jq -e . >/dev/null 2>&1 || qa=null
  jq -n -c --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg agent "$agent" --arg model "${model:-$PROBE_DEFAULT_MODEL}" \
    --arg tag "$(kit_image_tag)" --arg copy "$(kit_copy_path)" --arg note "$note" \
    --argjson sum "$sum" --argjson qb "$qb" --argjson qa "$qa" "$RUN_QUOTA_JQ_DEF"'
    def arr: if type == "array" then . else [] end;
    def num: if type == "number" and . >= 0 and . < 1e15 then . else null end;
    def clean($re; $n): if type == "string" then gsub($re; "") | .[0:$n] else "" end;
    ($sum.usage | if type == "object" then . else {} end) as $u
    | ($sum.egress | if type == "object" then . else {} end) as $e
    | {ts: $ts, agent: $agent, model: $model,
       model_reported: ($u.model_reported | clean("[^A-Za-z0-9._:/-]"; 100) | if length > 0 then . else null end),
       image_tag: $tag, copy: $copy,
       passed: ($sum.ready == true),
       reasons: [($sum.reasons | arr)[] | strings | select(test("^[A-Z][A-Z_]{0,59}$"))] | .[0:20],
       seconds: ($sum.seconds | num // 0),
       usage: {input_tokens: ($u.input_tokens | num), output_tokens: ($u.output_tokens | num),
               cache_tokens: ($u.cache_tokens | num), reasoning_tokens: ($u.reasoning_tokens | num),
               cost_usd: ($u.cost_usd | num)},
       quota: {before: ($qb | quota), after: ($qa | quota)},
       egress: {hosts: [($e.hosts | arr)[] | strings | select(test("^[a-z0-9.-]{1,253}$"))] | .[0:100],
                denied: [($e.denied | arr)[] | objects
                         | select((.host | type) == "string" and (.host | test("^[a-z0-9.-]{1,253}$")) and (.count | type) == "number" and .count >= 0)
                         | {host: .host, count: .count}] | .[0:100]},
       web_note: (if ($note | length) > 0 then $note else null end)}'
}

# probe_quota_snapshot <агент> <id> <bundle> <sha>: снимок квоты для сводки run (до и после прогона): одна строка — массив окон
# (RUN_QUOTA_JQ_DEF) или null; всегда код 0. Для не-agy — null без пробы. Проба идёт в подоболочке со своей временной папкой
# (PB_TMP, PB_BASE и сигналы вызывающего не затрагиваются), как у compare: bundle базы копируется в $PB_TMP/base.bundle, sha — PB_BASE.
# KIT_EGRESS_ROUND_MB сбрасывается (порог круга прогона не должен действовать на пробу, как в compare_cmd и login_check).
probe_quota_snapshot() {
  local agent="$1" id="$2" bundle="$3" sha="$4" res out
  if [ "$agent" != agy ]; then printf 'null\n'; return 0; fi
  res=$(
    unset KIT_EGRESS_ROUND_MB
    # shellcheck disable=SC2030  # PB_TMP намеренно меняется только в подоболочке
    PB_TMP=$(kit_tmp_dir "quota") || exit 0
    if cp "$bundle" "$PB_TMP/base.bundle" 2>/dev/null; then
      PB_BASE="$sha"
      probe_quota_fetch agy "$id" 2>/dev/null | head -n 1 || true
    fi
    rm -rf "$PB_TMP"
  ) || res=""
  out=$(printf '%s' "${res:-null}" | jq -c "$RUN_QUOTA_JQ_DEF"' quota' 2>/dev/null | head -n 1) || out=""
  printf '%s\n' "${out:-null}"
  return 0
}

# ---------------------------------------------------------------------------
# Быстрая проба «привет»
# ---------------------------------------------------------------------------
# probe_answer_from_events <агент> <файл-events>: текст ответа агента (очищен от управляющих/bidi-символов, до 200 символов).
probe_answer_from_events() {
  local agent="$1" f="$2" raw=""
  [ -f "$f" ] && [ ! -L "$f" ] || return 0
  case "$agent" in
    agy)
      raw=$(jq -n -R -r '
        [inputs | fromjson? | select(type == "object" and .event == "result" and (.result | type) == "object" and (.result.response | type) == "string") | .result.response]
        | last // ""' "$f" 2>/dev/null) || raw=""
      ;;
    opencode)
      raw=$(jq -n -R -r '
        [inputs | fromjson? | select(type == "object" and .type == "text" and (.part | type) == "object" and (.part.text | type) == "string") | .part.text]
        | join("")' "$f" 2>/dev/null) || raw=""
      ;;
  esac
  [ -n "$raw" ] || return 0
  _s_text "$raw" 200
}

# probe_answer_ok <ответ>: код 0, если в ответе есть отдельное слово ok без учёта регистра.
probe_answer_ok() {
  printf '%s' "$1" | LC_ALL=C grep -Eiq '(^|[^[:alnum:]_])ok([^[:alnum:]_]|$)'
}

# _probe_model_from_events <агент> <файл-events>: модель из событий (пусто, если нет).
_probe_model_from_events() {
  local agent="$1" f="$2"
  [ -f "$f" ] && [ ! -L "$f" ] || return 0
  case "$agent" in
    agy)
      jq -n -R -r '
        [inputs | fromjson? | select(type == "object" and .event == "init" and (.init | type) == "object" and (.init.model | type) == "string") | .init.model]
        | last // "" | gsub("[^A-Za-z0-9._:/-]"; "") | .[0:100]' "$f" 2>/dev/null || true
      ;;
  esac
}

# probe_hello_exec <агент> <модель> <id>: запуск одного контейнера без роли менеджера и помощников.
# Возвращает 0, если контейнер запускался (заполняет PH_PASSED, PH_ANSWER, PH_SECONDS, PH_REASON, PH_MODEL_REPORTED);
# 1 — инфраструктурный сбой до запуска агента.
# shellcheck disable=SC2034  # RUN_STAGE, PH_* читают run_round_launch и probe_one
probe_hello_exec() {
  local agent="$1" model="$2" id="$3"
  local stage out logw eglog repo sha base saved_prompt saved_to plan_rc=0 rc=0 t0 t1 ev=""
  PH_PASSED="false" PH_ANSWER="" PH_SECONDS=0 PH_REASON="" PH_MODEL_REPORTED=""
  stage="$PB_TMP/hstage-$id"
  out="$PB_TMP/hout-$id"
  logw="$PB_TMP/hwd-$id.flag"
  eglog="$PB_TMP/heg-$id.log"
  repo="$PB_TMP/hrepo-$id"
  mkdir -p "$stage/in" "$stage/out" "$out"
  if ! {
    kit_git init -q "$repo" &&
      printf 'probe\n' >"$repo/probe.txt" &&
      kit_git -C "$repo" add probe.txt &&
      kit_git -C "$repo" -c user.name=kit -c user.email=kit@kit.local -c commit.gpgsign=false commit -q -m probe &&
      kit_git -C "$repo" bundle create "$stage/in/base.bundle" HEAD &&
      sha=$(kit_git -C "$repo" rev-parse HEAD)
  } >/dev/null 2>&1; then
    rm -rf "$stage" "$out" "$repo"
    printf '%s: не собран репозиторий пробы\n' "$agent" >&2
    return 1
  fi
  base="$sha"
  printf '%s\n' "$PROBE_HELLO_PROMPT" >"$stage/in/task.md"
  if ! kit_gen "$agent" >/dev/null 2>&1; then
    rm -rf "$stage" "$out" "$repo"
    printf '%s: склейка ролей не удалась\n' "$agent" >&2
    return 1
  fi
  saved_prompt="${RUN_PROMPT:-}"
  saved_to="${KIT_TIMEOUT:-}"
  unset KIT_EGRESS_ROUND_MB
  RUN_PROMPT="$PROBE_HELLO_PROMPT"
  KIT_TIMEOUT="$PROBE_HELLO_TIMEOUT"
  ( run_plan "$agent" "$id" "" "$base" "$model" ) >/dev/null 2>&1 || plan_rc=$?
  if [ "$plan_rc" -eq 0 ]; then
    run_plan "$agent" "$id" "" "$base" "$model" || plan_rc=$?
  fi
  RUN_PROMPT="$saved_prompt"
  KIT_TIMEOUT="$saved_to"
  if [ "$plan_rc" -ne 0 ]; then
    rm -rf "$stage" "$out" "$repo"
    printf '%s: план контейнера не собран\n' "$agent" >&2
    return 1
  fi
  RUN_STAGE="$stage"
  RUN_NETID=""
  RUN_CID=""
  if ! run_round_launch "$id" "$agent" "$stage" >/dev/null 2>&1; then
    run_round_abort
    rm -rf "$stage" "$out" "$repo"
    printf '%s: контейнер не запущен\n' "$agent" >&2
    return 1
  fi
  local cid="$RUN_CID"
  run_watchdog_start $(($(run_secs "$PROBE_HELLO_TIMEOUT") + 30)) "$cid" "$logw"
  t0=$(date +%s)
  docker start -a "$cid" >/dev/null 2>&1 &
  kit_wait_pid $!
  rc=$KIT_WAIT_RC
  t1=$(date +%s)
  PH_SECONDS=$((t1 - t0))
  [ "$PH_SECONDS" -ge 0 ] || PH_SECONDS=0
  run_watchdog_stop
  if run_fetch_file "$cid" /work/out/events.jsonl "$out" 4194304; then ev="$out/events.jsonl"; fi
  docker rm -f "$cid" >/dev/null 2>&1 || true
  RUN_CID=""
  net_down "$id" "$eglog" >/dev/null 2>&1 || true
  RUN_NETID=""
  RUN_STAGE=""
  if [ -n "$ev" ]; then
    PH_ANSWER=$(probe_answer_from_events "$agent" "$ev")
    PH_MODEL_REPORTED=$(_probe_model_from_events "$agent" "$ev")
  fi
  if [ -e "$logw" ] || [ "$rc" -eq 124 ]; then
    PH_PASSED="false"
    PH_REASON="TIMEOUT"
  elif [ "$rc" -ne 0 ] || [ -z "$ev" ] || ! run_event_ok "$agent" "$ev"; then
    PH_PASSED="false"
    PH_REASON="AGENT_FAIL"
  elif ! probe_answer_ok "$PH_ANSWER"; then
    PH_PASSED="false"
    PH_REASON="BAD_ANSWER"
  else
    PH_PASSED="true"
    PH_REASON=""
  fi
  rm -rf "$stage" "$out" "$repo" "$logw" "$eglog"
  return 0
}

# probe_hello_record <агент> <модель> <passed> <answer> <seconds> <reason> <model_reported>:
# одна строка JSON записи быстрой пробы через белый набор jq.
probe_hello_record() {
  local agent="$1" model="$2" passed="$3" ans="$4" secs="$5" reason="$6" rep="$7"
  [ "$passed" = "true" ] || passed="false"
  case "$secs" in '' | *[!0-9]*) secs=0 ;; esac
  jq -n -c --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    --arg agent "$agent" --arg model "${model:-$PROBE_DEFAULT_MODEL}" \
    --arg rep "$rep" --arg tag "$(kit_image_tag)" --arg copy "$(kit_copy_path)" \
    --argjson passed "$passed" --arg ans "$ans" --argjson secs "$secs" --arg reason "$reason" '
    def clean($re; $n): gsub($re; "") | .[0:$n];
    {ts: $ts, agent: $agent, model: $model,
     model_reported: ($rep | clean("[^A-Za-z0-9._:/-]"; 100) | if length > 0 then . else null end),
     image_tag: $tag, copy: $copy,
     passed: $passed,
     answer: ($ans | gsub("[^ -~А-Яа-яЁё]"; "?") | .[0:200]),
     seconds: $secs,
     reason: ($reason | clean("[^A-Z0-9_]"; 60) | if length > 0 then . else null end)}'
}

# probe_hello_human <запись.json>: строка для чтения.
probe_hello_human() {
  printf '%s' "$1" | jq -r '
    "\(.agent) \(.model): \(if (.answer // "") == "" then "-" else .answer end), \(.seconds) с, \(if .passed then "ok" else "нет" end)"' 2>/dev/null
}

# probe_one <агент> <модель>: быстрая проба «привет». Пишет запись в probes.jsonl (права 600),
# печатает JSON в stdout и строку для чтения в stderr. Код 0 — passed == true, иначе 1.
probe_one() {
  local agent="$1" model="$2" dir id rec st
  probe_images_ok "$agent" || return 1
  dir=$(kit_tmp_dir "probe-$agent") || { printf '%s: не создана временная папка пробы\n' "$agent" >&2; return 1; }
  PB_TMP="$dir"
  [ -n "$PB_BASE_ID" ] || PB_BASE_ID=$(kit_run_id)
  PB_SEQ=$((PB_SEQ + 1))
  id="${PB_BASE_ID}p${PB_SEQ}"
  PB_REC=""
  if ! probe_hello_exec "$agent" "$model" "$id"; then
    rm -rf "$dir"
    PB_TMP=""
    return 1
  fi
  if ! rec=$(probe_hello_record "$agent" "$model" "$PH_PASSED" "$PH_ANSWER" "$PH_SECONDS" "$PH_REASON" "$PH_MODEL_REPORTED") || [ -z "$rec" ]; then
    rm -rf "$dir"
    PB_TMP=""
    printf '%s: запись пробы не собрана\n' "$agent" >&2
    return 1
  fi
  st=$(kit_state_dir) || return 1
  state_init
  (
    umask 077
    printf '%s\n' "$rec" >>"$st/probes.jsonl"
  ) || { printf '%s: не записан %s/probes.jsonl\n' "$agent" "$st" >&2; }
  chmod 600 "$st/probes.jsonl" 2>/dev/null || true
  PB_REC="$rec"
  printf '%s\n' "$rec"
  probe_hello_human "$rec" >&2
  rm -rf "$dir"
  PB_TMP=""
  [ "$PH_PASSED" = "true" ]
}

# probe_all: быстрый «привет» по каждому агенту со входом (на probe_default_model).
# Код 0 только если проверен хотя бы один агент и все ответили ok.
probe_all() {
  local a n=0 bad=0 model
  for a in $KIT_AGENTS; do
    if ! login_have "$a"; then printf '%s: нет входа (пропущен)\n' "$a"; continue; fi
    n=$((n + 1))
    model=$(probe_default_model "$a")
    probe_one "$a" "$model" || bad=$((bad + 1))
  done
  if [ "$n" -eq 0 ]; then
    printf 'нет агента с сохранённым входом: ./run.sh login <агент>\n'
    return 1
  fi
  [ "$bad" -eq 0 ]
}

# probe_report: таблица по последней записи каждой пары (агент, модель) из probes.jsonl.
probe_report() {
  local f rows hdr
  f=$(probe_file)
  command -v jq >/dev/null 2>&1 || die "jq не найден"
  if [ ! -s "$f" ]; then printf 'проб нет\n'; return 0; fi
  rows=$(jq -n -R -r '
    def t: if . == null then "-" else tostring end;
    def s: if type == "string" and length > 0 then gsub("[^ -~А-Яа-яЁё]"; "?") | gsub("\t"; " ") | .[0:100] else "-" end;
    [inputs | fromjson? | select(type == "object" and (.agent | type) == "string" and (.model | type) == "string")]
    | group_by([.agent, .model]) | map(last) | .[]
    | try ([(.agent | s), (.model | s), (if .passed == true then "да" else "нет" end), (.seconds | t),
       (.answer | s), (.image_tag | s)]
    | @tsv) catch empty' "$f" 2>/dev/null) || rows=""
  if [ -z "$rows" ]; then printf 'проб нет\n'; return 0; fi
  hdr=$(printf 'агент\tмодель\tok\tсек\tответ\tметка образов')
  if command -v column >/dev/null 2>&1; then
    printf '%s\n%s\n' "$hdr" "$rows" | column -t -s "$(printf '\t')"
  else
    printf '%s\n%s\n' "$hdr" "$rows"
  fi
}

# probe_cleanup: уборка при сигнале и выходе (подпроцесс, контейнер и сеть, временная папка).
probe_cleanup() {
  local rc=$?
  trap - EXIT INT TERM HUP
  if [ -n "${PB_PID:-}" ]; then
    kill -TERM "$PB_PID" 2>/dev/null || true
    local i=0
    while [ "$i" -lt 100 ] && kill -0 "$PB_PID" 2>/dev/null; do
      sleep 0.2
      i=$((i + 1))
    done
    if kill -0 "$PB_PID" 2>/dev/null; then kill -KILL "$PB_PID" 2>/dev/null || true; fi
    wait "$PB_PID" 2>/dev/null || true
  fi
  run_watchdog_stop
  if [ -n "${RUN_CID:-}" ]; then docker rm -f "$RUN_CID" >/dev/null 2>&1 || true; fi
  if [ -n "${RUN_NETID:-}" ]; then net_down "$RUN_NETID" "" >/dev/null 2>&1 || true; fi
  # shellcheck disable=SC2031  # PB_TMP вызывающего не затронут снимком квоты (подоболочка)
  if [ -n "${PB_TMP:-}" ]; then rm -rf "$PB_TMP"; fi
  exit "$rc"
}
