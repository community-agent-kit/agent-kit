#!/usr/bin/env bash
# Сравнение комбинаций «агент + модель» на одной задаче: `./run.sh compare <репо> <файл-задачи> <агент:модель>...`
# и `./run.sh compare --clean <время>`. Подключается через source после lib/probe.sh (переиспользует probe_record,
# probe_quota_fetch, probe_images_ok, probe_cleanup и переменные PB_*). Совместимо с bash 3.2 и bash 5.
# Kit собирает числа и показывает диффы рядом; какая ветка лучше — решается снаружи kit. Всё, что пришло из сводки run и из
# репозитория (имена файлов в дифф-стате), недоверенное: в итог попадает только через белые наборы.

# Результат compare_parse: CM_MODE (run|clean), CM_CLEAN_ID, CM_REPO, CM_TASK, CM_AGENTS[], CM_MODELS[] (пусто — по умолчанию агента).
CM_MODE="" CM_CLEAN_ID="" CM_REPO="" CM_TASK=""
CM_AGENTS=() CM_MODELS=()
# Состояние прогона сравнения: CM_ID — время (имя файлов), CM_DOC/CM_MD — пути, CM_RES — файл записей результатов.
CM_ID="" CM_TOP="" CM_BASE_SHA="" CM_RES="" CM_RC=0

compare_dir() { printf '%s/compare\n' "$(kit_state_dir)"; }

# compare_id_ok <время>: формат ГГГГММДДTччммссZ.
compare_id_ok() { printf '%s' "$1" | LC_ALL=C grep -Eq '^[0-9]{8}T[0-9]{6}Z$'; }

# compare_parse <аргументы после compare>: разбор и отказы (до kit_load и до docker).
# shellcheck disable=SC2034  # CM_* читает compare_cmd
compare_parse() {
  local n=0 a agent model i j clean=""
  CM_MODE="" CM_CLEAN_ID="" CM_REPO="" CM_TASK=""
  CM_AGENTS=() CM_MODELS=()
  while [ $# -gt 0 ]; do
    a="$1"
    case "$a" in
      --clean)
        [ -z "$clean" ] || die "compare: --clean указан дважды"
        [ $# -ge 2 ] || die "--clean: нужно время сравнения (ГГГГММДДTччммссZ)"
        compare_id_ok "$2" || die "--clean: время — вида 20261120T101500Z"
        clean="$2"
        shift 2 ;;
      -*) die "compare: неизвестный флаг: $a" ;;
      *)
        n=$((n + 1))
        case "$n" in
          1) CM_REPO="$a" ;;
          2) CM_TASK="$a" ;;
          *)
            agent="${a%%:*}"
            if [ "$agent" = "$a" ]; then model=""; else model="${a#*:}"; fi
            case " $KIT_AGENTS " in *" $agent "*) ;; *) die "неизвестный агент в «${a}»: $agent (agy, opencode)" ;; esac
            run_model_name_ok "$model" || die "модель в «${a}»: имя — латиница, цифры, . _ : / - (не длиннее 100, не с «-»)"
            CM_AGENTS+=("$agent")
            CM_MODELS+=("$model") ;;
        esac
        shift ;;
    esac
  done
  if [ -n "$clean" ]; then
    [ "$n" -eq 0 ] || die "compare: --clean не сочетается с репозиторием, задачей и комбинациями"
    CM_MODE=clean
    CM_CLEAN_ID="$clean"
    return 0
  fi
  [ "$n" -ge 3 ] || die "использование: ./run.sh compare <путь-к-репо> <файл-задачи> <агент:модель>... | compare --clean <время>"
  i=0
  while [ "$i" -lt "${#CM_AGENTS[@]}" ]; do
    j=$((i + 1))
    while [ "$j" -lt "${#CM_AGENTS[@]}" ]; do
      if [ "${CM_AGENTS[$i]}" = "${CM_AGENTS[$j]}" ] && [ "${CM_MODELS[$i]}" = "${CM_MODELS[$j]}" ]; then
        die "compare: комбинация повторена: ${CM_AGENTS[$i]}:${CM_MODELS[$i]}"
      fi
      j=$((j + 1))
    done
    i=$((i + 1))
  done
  CM_MODE=run
}

# compare_run_task <агент> <репо> <файл-задачи> <модель|""> <файл-сводки>: обычный run подпроцессом (роль manager);
# stdout run — в файл сводки; код выхода возвращается, но сравнение не прерывает. Переопределяется в тестах.
compare_run_task() {
  local agent="$1" repo="$2" task="$3" model="$4" out="$5" rc=0
  if [ -n "$model" ]; then
    "$BASH" "$KIT_ROOT/run.sh" run "$agent" "$repo" "$task" --role manager --model "$model" --base HEAD >"$out" &
  else
    "$BASH" "$KIT_ROOT/run.sh" run "$agent" "$repo" "$task" --role manager --base HEAD >"$out" &
  fi
  PB_PID=$!
  kit_wait_pid "$PB_PID"
  rc=$KIT_WAIT_RC
  PB_PID=""
  return "$rc"
}

# compare_diff <репо> <base> <ветка> <tip>: JSON {files, insertions, deletions, stat} по diff base..tip, если ветка существует и
# указывает на tip; иначе null. Имена файлов в stat очищены до печатного ASCII и кириллицы (до 200 символов в строке, 60 строк).
compare_diff() {
  local repo="$1" base="$2" br="$3" tip="$4" cur nums stat
  printf '%s' "$br" | LC_ALL=C grep -Eq '^agent/[a-z0-9]{1,60}$' || { printf 'null\n'; return 0; }
  _acc_hex40 "$base" 2>/dev/null && _acc_hex40 "$tip" 2>/dev/null || { printf 'null\n'; return 0; }
  cur=$(hgit -C "$repo" rev-parse --verify --quiet "refs/heads/$br^{commit}" 2>/dev/null) || { printf 'null\n'; return 0; }
  [ "$cur" = "$tip" ] || { printf 'null\n'; return 0; }
  nums=$(hgit -C "$repo" diff --numstat "$base" "$tip" -- 2>/dev/null | LC_ALL=C awk -F '\t' '
    { f++; if ($1 ~ /^[0-9]+$/) i += $1; if ($2 ~ /^[0-9]+$/) d += $2 }
    END { printf "%d %d %d", f, i, d }') || nums="0 0 0"
  stat=$(hgit -C "$repo" diff --stat=100 "$base" "$tip" -- 2>/dev/null | head -n 200) || stat=""
  # shellcheck disable=SC2086  # три числа
  set -- $nums
  printf '%s' "$stat" | jq -Rs -c --argjson f "${1:-0}" --argjson i "${2:-0}" --argjson d "${3:-0}" '
    {files: $f, insertions: $i, deletions: $d,
     stat: (split("\n") | map(gsub("[^ -~А-Яа-яЁё]"; "?") | gsub("`"; "'"'"'") | .[0:200]) | .[0:60] | join("\n"))}'
}

# compare_record <агент> <модель> <сводка.json> <квота-до> <квота-после> <репо> <base-sha>: одна строка JSON результата.
# Белые наборы: probe_record (расход, квота, причины, секунды) плюс круги, id прогона, ветка, tip и дифф.
compare_record() {
  local agent="$1" model="$2" sf="$3" qb="$4" qa="$5" repo="$6" base="$7" rec sum="{}" br tip diff
  if jq -e 'type == "object"' "$sf" >/dev/null 2>&1; then sum=$(jq -c . "$sf" 2>/dev/null) || sum="{}"; fi
  [ -n "$sum" ] || sum="{}"
  br=$(printf '%s' "$sum" | jq -r 'if (.branch | type) == "string" then .branch else "" end' 2>/dev/null) || br=""
  tip=$(printf '%s' "$sum" | jq -r 'if (.tip | type) == "string" then .tip else "" end' 2>/dev/null) || tip=""
  diff=$(compare_diff "$repo" "$base" "$br" "$tip") || diff=null
  [ -n "$diff" ] || diff=null
  rec=$(probe_record "$agent" "$model" "$sf" "${qb:-null}" "${qa:-null}" "") || return 1
  printf '%s' "$rec" | jq -c --argjson sum "$sum" --argjson diff "$diff" --arg nosum "$([ "$sum" = "{}" ] && echo 1 || echo "")" '
    def num: if type == "number" and . >= 0 and . < 1e15 then . else null end;
    ($diff | if type == "object" then . else null end) as $df
    | {combo: "\(.agent):\(.model)", agent, model, model_reported,
       run_id: (if ($sum.id | type) == "string" and ($sum.id | test("^[a-z0-9]{1,60}$")) then $sum.id else null end),
       passed,
       reasons: (if $nosum == "1" then ["NO_SUMMARY"] else .reasons end),
       rounds: ($sum.rounds | num // null),
       seconds, minutes: ((.seconds / 6 | round) / 10),
       usage, quota,
       branch: (if $df != null then $sum.branch else null end),
       tip: (if $df != null then $sum.tip else null end),
       diff: (if $df != null then {files: $df.files, insertions: $df.insertions, deletions: $df.deletions} else null end),
       diffstat: (if $df != null then $df.stat else null end),
       egress}'
}

# compare_doc: документ сравнения (JSON) из записей CM_RES.
compare_doc() {
  jq -s -c --arg id "$CM_ID" --arg created "$(date -u +%Y-%m-%dT%H:%M:%SZ)" --arg repo "$CM_TOP" \
    --arg task "$(_s_text "$(basename "$CM_TASK")" 100)" --arg base "$CM_BASE_SHA" --arg tag "$(kit_image_tag)" \
    '{id: $id, created: $created, repo: $repo, task: $task, base: $base, image_tag: $tag, results: .}' "$CM_RES"
}

# compare_md <документ.json>: таблица для чтения и под ней git diff --stat каждой ветки. «Лучшая» не выбирается.
compare_md() {
  jq -r '
    def t: if . == null then "-" else tostring end;
    def q: if type == "array" and length > 0 then (map(.remaining_fraction | select(type == "number")) | if length > 0 then (min | . * 100 | round | tostring) + "%" else "н/д" end) else "н/д" end;
    def dcell: if . == null then "н/д" else "\(.files) ф., +\(.insertions)/-\(.deletions)" end;
    def s: if type == "string" then gsub("[^ -~А-Яа-яЁё]"; "?") else "" end;
    "# Сравнение \(.id)",
    "",
    "Задача: \(.task | s); репозиторий: \(.repo | s); base: \(.base | s); метка образов: \(.image_tag | s); создано: \(.created | s).",
    (if (.cleaned | type) == "string" then "Ветки прогонов этого сравнения удалены (ветки удалены \(.cleaned | s))." else empty end),
    "",
    "| комбинация | сдана | причины | круги | минуты | токены вх/вых/кэш/рассужд | $ | квота до→после | дифф | ветка |",
    "|---|---|---|---|---|---|---|---|---|---|",
    (.results[] | "| \(.combo) | \(if .passed then "да" else "нет" end) | \(if (.reasons | length) == 0 then "-" else (.reasons | join(" ")) end) | \(.rounds | t) | \(.minutes | t) | \(.usage.input_tokens | t)/\(.usage.output_tokens | t)/\(.usage.cache_tokens | t)/\(.usage.reasoning_tokens | t) | \(.usage.cost_usd | t) | \(.quota.before | q)→\(.quota.after | q) | \(.diff | dcell) | \(.branch | t) |"),
    "",
    "## Диффы (git diff --stat ветки от base)",
    (.results[] |
      "",
      "### \(.combo)",
      "",
      (if .diffstat == null then "ветки нет (прогон не сдан или ветка уже удалена): диффа нет" else "```", .diffstat, "```" end)),
    "",
    "Kit только собрал числа: какая ветка лучше, решение за вами (смотрите диффы и сами ветки). Ветки прогонов остаются; убрать: ./run.sh compare --clean \(.id)"' "$1"
}

# compare_save: записать json и md атомарно (права 0600, каталог 0700).
compare_save() {
  local dir doc
  dir=$(compare_dir)
  doc=$(compare_doc) || return 1
  (
    umask 077
    mkdir -p "$dir"
    printf '%s\n' "$doc" >"$dir/$CM_ID.json.tmp" &&
      mv "$dir/$CM_ID.json.tmp" "$dir/$CM_ID.json" &&
      compare_md "$dir/$CM_ID.json" >"$dir/$CM_ID.md.tmp" &&
      mv "$dir/$CM_ID.md.tmp" "$dir/$CM_ID.md"
  )
}

# compare_clean <время>: удалить ветки прогонов этого сравнения (по записи в json). Ветка, которой уже нет, — «уже нет»;
# имя вне agent/<id> или ветка, сдвинутая после сравнения, — «пропущена». Неизвестное время — ошибка.
compare_clean() {
  local id="$1" f repo i n br tip cur head rc=0 tmp
  f="$(compare_dir)/$id.json"
  [ -f "$f" ] && [ ! -L "$f" ] || die "нет сравнения $id ($f)"
  jq -e 'type == "object" and (.results | type) == "array"' "$f" >/dev/null 2>&1 || die "запись сравнения повреждена: $f"
  repo=$(jq -r '.repo | strings' "$f") || repo=""
  [ -d "$repo" ] || die "репозиторий сравнения недоступен: $repo"
  hgit -C "$repo" rev-parse --git-dir >/dev/null 2>&1 || die "не git-репозиторий: $repo"
  head=$(hgit -C "$repo" symbolic-ref -q HEAD 2>/dev/null) || head=""
  n=$(jq '.results | length' "$f")
  i=0
  while [ "$i" -lt "$n" ]; do
    br=$(jq -r --argjson i "$i" '.results[$i].branch | strings' "$f")
    tip=$(jq -r --argjson i "$i" '.results[$i].tip | strings' "$f")
    i=$((i + 1))
    [ -n "$br" ] || continue
    if ! printf '%s' "$br" | LC_ALL=C grep -Eq '^agent/[a-z0-9]{1,60}$' || ! _acc_hex40 "$tip" 2>/dev/null; then
      printf 'пропущена: %s (имя вне agent/<id> или нет tip в записи)\n' "$(_s_text "$br" 80)"
      rc=1
      continue
    fi
    cur=$(hgit -C "$repo" rev-parse --verify --quiet "refs/heads/$br" 2>/dev/null) || cur=""
    if [ -z "$cur" ]; then printf 'уже нет: %s\n' "$br"; continue; fi
    if [ "$cur" != "$tip" ]; then printf 'пропущена: %s (ветка сдвинута после сравнения)\n' "$br"; rc=1; continue; fi
    if [ "$head" = "refs/heads/$br" ]; then printf 'пропущена: %s (она сейчас выбрана в репозитории)\n' "$br"; rc=1; continue; fi
    if hgit -C "$repo" update-ref -d "refs/heads/$br" "$tip" >/dev/null 2>&1; then printf 'удалена: %s\n' "$br"; else printf 'не удалена: %s\n' "$br"; rc=1; fi
  done
  if [ "$rc" -eq 0 ]; then
    tmp="$f.tmp"
    (umask 077; jq -c --arg ts "$(date -u +%Y-%m-%dT%H:%M:%SZ)" '.cleaned = $ts' "$f" >"$tmp") && mv "$tmp" "$f" || true
    CM_ID="$id"
    (umask 077; compare_md "$f" >"$(compare_dir)/$id.md.tmp") && mv "$(compare_dir)/$id.md.tmp" "$(compare_dir)/$id.md" || true
  fi
  return "$rc"
}

# compare_cmd <аргументы>: точка входа (run.sh compare). Код 0 — все прогоны вернули сводку (не сданные — не ошибка);
# 1 — отказ до прогонов или хотя бы один run не вернул сводку (запись при этом сделана).
compare_cmd() {
  local i n agent model top taskf sf qb qa rec base0 now
  compare_parse "$@"
  unset KIT_EGRESS_ROUND_MB
  run_env_models_reset
  kit_load
  command -v jq >/dev/null 2>&1 || die "jq не найден"
  if [ "$CM_MODE" = clean ]; then
    compare_clean "$CM_CLEAN_ID"
    return
  fi
  # модели — по спискам kit.env до docker и до временных файлов
  n=${#CM_AGENTS[@]}
  i=0
  while [ "$i" -lt "$n" ]; do
    # shellcheck disable=SC2034  # RP_MODEL читает run_model_resolve
    RP_MODEL="${CM_MODELS[$i]}"
    run_model_resolve "${CM_AGENTS[$i]}"
    # shellcheck disable=SC2153  # RUN_MODEL задаёт run_model_resolve
    CM_MODELS[i]="$RUN_MODEL"
    i=$((i + 1))
  done
  run_require_enforce
  run_require_kit_clean
  top=$(run_repo_top "$CM_REPO" "") || exit 1
  taskf=$(run_task_file "$top" "$CM_TASK") || exit 1
  command -v docker >/dev/null 2>&1 || die "docker не найден"
  i=0
  while [ "$i" -lt "$n" ]; do
    probe_images_ok "${CM_AGENTS[$i]}" || die "нет образов агента ${CM_AGENTS[$i]}"
    i=$((i + 1))
  done
  CM_ID="${CM_TS:-$(date -u +%Y%m%dT%H%M%SZ)}"
  compare_id_ok "$CM_ID" || die "время сравнения недопустимо: $CM_ID"
  state_init
  [ ! -e "$(compare_dir)/$CM_ID.json" ] || die "сравнение $CM_ID уже есть (подождите секунду)"
  CM_TOP="$top"
  base0=$(hgit -C "$top" rev-parse --verify --quiet "HEAD^{commit}") || die "в репозитории нет коммита HEAD"
  CM_BASE_SHA="$base0"
  PB_TMP=$(kit_tmp_dir "compare") || die "не создана временная папка"
  trap probe_cleanup EXIT
  trap 'kit_on_signal 130' INT
  trap 'kit_on_signal 143' TERM
  trap 'kit_on_signal 129' HUP
  # база для пробного контейнера квоты agy (probe_quota_agy берёт PB_BASE и $PB_TMP/base.bundle)
  # shellcheck disable=SC2034  # PB_BASE читает probe_quota_agy
  PB_BASE="$base0"
  hgit -C "$top" bundle create "$PB_TMP/base.bundle" HEAD >/dev/null 2>&1 || true
  CM_RES="$PB_TMP/results.jsonl"
  : >"$CM_RES"
  [ -n "$PB_BASE_ID" ] || PB_BASE_ID=$(kit_run_id)
  CM_RC=0
  i=0
  while [ "$i" -lt "$n" ]; do
    agent="${CM_AGENTS[$i]}"
    model="${CM_MODELS[$i]}"
    i=$((i + 1))
    now=$(hgit -C "$top" rev-parse --verify --quiet "HEAD^{commit}") || now=""
    [ "$now" = "$base0" ] || die "HEAD репозитория сдвинулся во время сравнения (был $base0): прервано, записанное сохранено"
    sf="$PB_TMP/summary-$i.json"
    : >"$sf"
    printf 'сравнение %s: %s/%s: %s:%s\n' "$CM_ID" "$i" "$n" "$agent" "${model:-по умолчанию агента}" >&2
    qb=$(probe_quota_fetch "$agent" "${PB_BASE_ID}c${i}a") || qb=null
    compare_run_task "$agent" "$top" "$taskf" "$model" "$sf" || true
    qa=$(probe_quota_fetch "$agent" "${PB_BASE_ID}c${i}b") || qa=null
    if ! jq -e 'type == "object"' "$sf" >/dev/null 2>&1; then
      printf '%s: run не вернул сводку (пустая или не JSON-объект)\n' "$agent" >&2
      CM_RC=1
    fi
    rec=$(compare_record "$agent" "$model" "$sf" "${qb:-null}" "${qa:-null}" "$top" "$base0") || rec=""
    if [ -z "$rec" ]; then
      printf '%s: запись результата не собрана\n' "$agent" >&2
      CM_RC=1
      continue
    fi
    printf '%s\n' "$rec" >>"$CM_RES"
    compare_save || printf 'не записан %s/%s.json\n' "$(compare_dir)" "$CM_ID" >&2
  done
  compare_save || die "не записан $(compare_dir)/$CM_ID.json"
  cat "$(compare_dir)/$CM_ID.md"
  printf 'итог: %s/%s.json, %s/%s.md\n' "$(compare_dir)" "$CM_ID" "$(compare_dir)" "$CM_ID" >&2
  return "$CM_RC"
}
