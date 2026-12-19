#!/usr/bin/env bash
# agent-kit: сборка образов, вход в агентов, секреты, проверка готовности.
# Работает на /bin/bash 3.2 (macOS) и bash 5 (Linux).
# При source (тесты) main не запускается и set -e не включается.

KIT_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
export KIT_ROOT
# shellcheck source=lib/common.sh
. "$KIT_ROOT/lib/common.sh"
KIT_STATE=$(kit_state_dir) || exit 1
export KIT_STATE
# shellcheck source=lib/agents.sh
. "$KIT_ROOT/lib/agents.sh"
# shellcheck source=lib/accept.sh
. "$KIT_ROOT/lib/accept.sh"
# shellcheck source=lib/try.sh
. "$KIT_ROOT/lib/try.sh"
# shellcheck source=lib/runner.sh
. "$KIT_ROOT/lib/runner.sh"
# shellcheck source=lib/guard.sh
. "$KIT_ROOT/lib/guard.sh"
# shellcheck source=lib/login_check.sh
. "$KIT_ROOT/lib/login_check.sh"
# shellcheck source=lib/copy.sh
. "$KIT_ROOT/lib/copy.sh"
# shellcheck source=lib/probe.sh
. "$KIT_ROOT/lib/probe.sh"
# shellcheck source=lib/bench.sh
. "$KIT_ROOT/lib/bench.sh"
# shellcheck source=lib/compare.sh
. "$KIT_ROOT/lib/compare.sh"

usage() {
  cat <<'USAGE'
Использование:
  ./run.sh build                       собрать все образы (kit-<цель>:<метка>: хеш коммита копии при чистом дереве, иначе wip; KIT_IMAGE_TAG задаёт метку)
  ./run.sh login <agy|opencode> [--dry-run]
                                       войти в агента (интерактивный контейнер через kit-egress)
  ./run.sh run <агент> <путь-к-репо> <файл-задачи> [--role <роль>] [--model <имя>] [--dry-run] [--base <ветка|тег|HEAD>]
                                       прогнать агента в своём контейнере, принять ветку, проверить (сводка JSON в stdout);
                                       роли: manager (по умолчанию), analyst, implementer, verifier, auditor;
                                       первая строка «# » файла задачи начинается с ключа задачи (например, «# DEMO-1 · …»)
                                       красные проверки — ещё круг на принятой ветке (до KIT_TRY_ROUNDS кругов, kit.env)
  ./run.sh try <путь-к-репо> <ветка>    проверки ветки (раздел Harness из AGENTS.md в HEAD репо) в контейнере без сети
  ./run.sh probe <агент> [--model <имя>]
                                       быстрая проба «привет» (без роли менеджера и помощников, для agy — AGY_PROBE_MODEL, до 1 минуты):
                                       одна строка JSON в stdout, строка для чтения в stderr, запись в $KIT_STATE/probes.jsonl;
                                       код 0 — ответ содержит ok; без входа в агента — отказ «нет входа» до запуска контейнеров
  ./run.sh probe --all                 быстрая проба «привет» у каждого агента со входом
  ./run.sh probe --report              таблица по последней пробе каждой комбинации агент + модель
  ./run.sh bench <агент> --model <имя>
                                       сравнить модели на демо-задаче (роль manager, флаг --model обязателен, kit-egress enforce):
                                       одна строка JSON в stdout, строка для чтения в stderr, запись в $KIT_STATE/bench.jsonl
  ./run.sh bench --all                 полная проба на модели по умолчанию у каждого агента со входом
  ./run.sh bench --report              таблица по последней полной пробе каждой комбинации агент + модель
  ./run.sh compare <путь-к-репо> <файл-задачи> <агент:модель>...
                                       одна задача на нескольких комбинациях: обычный run каждой (по очереди), итог — таблица
  ./run.sh compare-plan <путь-к-репо> <файл-задачи>
                                       таблица бюджетов compare-set.tsv (agy на модели AGY_MODEL, дешёвые GPT и Anthropic внутри agy, opencode Big Pickle)
                                       и готовая команда ./run.sh compare только из подтверждённых строк; ничего не запускает
  ./run.sh compare --clean <время>     удалить ветки прогонов этого сравнения (по записи в json)
  ./run.sh models agy                  список моделей agy (`agy models` в контейнере agy со входом, kit-egress): имя модели для compare-set.tsv; без входа — код 3
  ./run.sh gateway                     guardrails-концепт: состояние шлюза LLM (LiteLLM) и прокси (KIT_GATEWAY в kit.env)
  ./run.sh secret set <имя>            записать секрет из stdin в $KIT_STATE/secrets/<имя> (по умолчанию ~/.agent-kit/state)
  ./run.sh check [--static]            проверить готовность и входы агентов; последняя строка «ГОТОВ» (нужен вход хотя бы в одного агента)
  ./run.sh check --live [--agent <агент>]
                                       то же, затем один короткий запрос «привет» каждому агенту с входом (для agy — AGY_PROBE_MODEL,
                                       контейнер прогона, kit-egress, до 1 минуты)
USAGE
}

# ---------------------------------------------------------------------------
# build_note_tag <метка>: записать метку собранных образов в список этой копии ($KIT_STATE/copies/<ключ>.tags); wip не пишется.
build_note_tag() {
  local f
  { [ -n "$1" ] && [ "$1" != "wip" ]; } || return 0
  f=$(copy_tags_file)
  mkdir -p "$(dirname "$f")"
  chmod 700 "$(dirname "$f")"
  grep -Fxq -- "$1" "$f" 2>/dev/null || printf '%s\n' "$1" >>"$f"
}

cmd_build() {
  local t line tag
  local args=()
  tag=$(kit_image_tag) || exit 1
  command -v docker >/dev/null 2>&1 || die "docker не найден"
  while IFS= read -r line; do
    args+=(--build-arg "$line")
  done < <(kit_env_build_args "$KIT_ROOT/kit.env")
  [ "${#args[@]}" -gt 0 ] || die "kit.env: нет значений для сборки"
  for t in $KIT_IMAGE_TARGETS; do
    info "сборка kit-$t:$tag"
    docker build -q --target "$t" -t "kit-$t:$tag" "${args[@]}" -f "$KIT_ROOT/docker/Dockerfile" "$KIT_ROOT" >/dev/null ||
      die "сборка цели $t не удалась"
    build_note_tag "$tag"
  done
  info "собрано образов: $(printf '%s\n' $KIT_IMAGE_TARGETS | grep -c .)"
}

# ---------------------------------------------------------------------------
LOGIN_ID=""
LOGIN_AGENT=""
LOGIN_TMP=""

# login_logs_dir: каталог журналов входа вне state/login (приём сверяет только файлы входа и state/secrets); 700.
login_logs_dir() {
  local d
  d="$(kit_state_dir)/logs"
  mkdir -p "$d" "$d/login"
  chmod 700 "$d" "$d/login"
  printf '%s\n' "$d/login"
}

# login_write_diff <контейнер> <агент>: docker diff в logs/login/<агент>.diff.txt, права 600.
login_write_diff() {
  local f
  f="$(login_logs_dir)/$2.diff.txt"
  docker diff "$1" >"$f" 2>&1 || true
  chmod 600 "$f"
}

login_cleanup() {
  local rc=$?
  trap - EXIT INT TERM
  if [ -n "$LOGIN_ID" ]; then
    login_logs_dir >/dev/null
    net_down "$LOGIN_ID" "$(login_logs_dir)/$LOGIN_AGENT.egress.log" || true
    if [ -e "$(login_logs_dir)/$LOGIN_AGENT.egress.log" ]; then chmod 600 "$(login_logs_dir)/$LOGIN_AGENT.egress.log"; fi
  fi
  if [ -n "$LOGIN_TMP" ]; then rm -rf "$LOGIN_TMP" "$LOGIN_TMP.tar"; fi
  exit "$rc"
}

cmd_login() {
  local agent="${1:-}" dry="" cid rc=0 inpath words w name
  [ -n "$agent" ] || die "укажите агента: agy или opencode"
  if [ "${2:-}" = "--dry-run" ]; then dry=1; fi
  case " $KIT_AGENTS " in *" $agent "*) ;; *) die "неизвестный агент: $agent (agy, opencode)" ;; esac
  kit_load
  local id
  id=$(kit_run_id)
  container_check login "$agent" "$id"
  words=()
  while IFS= read -r w; do words+=("$w"); done < <(agent_login_cmd "$agent")
  if [ -n "$dry" ]; then
    printf 'docker create'
    printf ' %q' "${CONTAINER_ARGS[@]}" "$(container_image login "$agent")" "${words[@]}"
    printf '\n'
    return 0
  fi
  command -v docker >/dev/null 2>&1 || die "docker не найден"
  docker image inspect "$(kit_image "$agent")" >/dev/null 2>&1 || die "нет образа $(kit_image "$agent"): выполните ./run.sh build"
  state_init
  LOGIN_ID="$id"
  LOGIN_AGENT="$agent"
  trap login_cleanup EXIT
  trap 'exit 130' INT TERM
  net_up "$id" "$agent" log || die "не удалось поднять сеть и kit-egress"
  cid=$(container_create login "$agent" "$id" "" "${words[@]}")
  case "$agent" in
    agy) info "Откроется вход agy: перейдите по показанной ссылке, войдите и вставьте код в терминал; затем выйдите из agy." ;;
    opencode) info "Откроется вход opencode: выберите провайдера и завершите вход по подсказкам." ;;
  esac
  docker start -ai "$cid" || rc=$?
  inpath=$(agent_login_file "$agent")
  if [ -n "$inpath" ]; then
    mkdir -p "$(kit_state_dir)/login"
    chmod 700 "$(kit_state_dir)/login"
    LOGIN_TMP=$(mktemp -d "$(kit_state_dir)/.login.XXXXXX")
    name=$(basename "$inpath")
    if ! copy_out "$cid" "$inpath" "$LOGIN_TMP/out"; then
      login_write_diff "$cid" "$agent"
      die "файл входа не найден по пути $inpath (код выхода контейнера: $rc); список изменений контейнера записан в $KIT_STATE/logs/login/$agent.diff.txt"
    fi
    login_save "$agent" "$LOGIN_TMP/out/$name" "$name" || die "вход не сохранён"
    login_write_diff "$cid" "$agent"
    info "вход сохранён: $KIT_STATE/login/$agent/$name (права 600)"
  fi
  info "Журнал kit-egress этого входа: $KIT_STATE/logs/login/$agent.egress.log"
}

# ---------------------------------------------------------------------------
# run: прогон агента. Коды выхода: 0 — задача готова; 3 — не готова (сводка напечатана); 1 — ошибка до прогона.
RUN_ID=""
RUN_CID=""
RUN_NETID=""
RUN_STAGE=""
RUN_EGLOG=""
RUN_WD_PID=""
RUN_SIGNALS=""
RUN_DIR=""

run_cleanup() {
  local rc=$?
  trap - EXIT INT TERM HUP
  run_watchdog_stop
  try_cleanup
  if [ -n "$RUN_CID" ]; then docker rm -f "$RUN_CID" >/dev/null 2>&1 || true; fi
  if [ -n "$RUN_NETID" ]; then net_down "$RUN_NETID" "$RUN_EGLOG" >/dev/null 2>&1 || true; fi
  if [ -n "$RUN_STAGE" ]; then rm -rf "$RUN_STAGE"; fi
  if [ -n "$RUN_ID" ]; then
    accept_discard "$RUN_ID" 2>/dev/null || true
    # kit_try работает в подоболочке (`$(…)`): прерванный try убирается по имени и временной папке
    docker rm -f "kit-try-$RUN_ID" >/dev/null 2>&1 || true
    rm -rf "$KIT_ROOT/.tmp/try-$RUN_ID.d"
  fi
  if [ -n "$RUN_DIR" ]; then run_dir_trim "$RUN_DIR"; rm -f "$RUN_DIR/try.note"; fi
  exit "$rc"
}

# run_require_kit_clean: роли, шапки и слова-маркеры kit проверяются до запуска контейнера (и в dry-run); нарушение — отказ.
run_require_kit_clean() {
  local line
  PROBLEMS=""
  check_roles
  check_markers
  if [ -n "$PROBLEMS" ]; then
    printf 'Проблемы kit (./run.sh check):\n' >&2
    while IFS= read -r line; do printf '  - %s\n' "$line" >&2; done <<EOF2
$PROBLEMS
EOF2
    die "прогон отменён: kit не прошёл проверку ролей и шапок"
  fi
}

# run_round_launch <id> <агент> <stage>: подготовка круга — вход агента в stage, сеть и kit-egress, контейнер, копирование внутрь.
# Перед вызовом заданы RUN_STAGE и RUN_WORDS (run_plan). Выставляет RUN_NETID и RUN_CID сразу, как только они появились
# (уборку при сигнале и сбое делает run_cleanup или run_round_abort). Причина сбоя — в stderr; код 1 — круг не запущен.
run_round_launch() {
  local id="$1" agent="$2" stage="$3" st_in
  st_in=$(run_stage_login "$agent" "$stage") || { printf 'запуск круга: вход агента не подготовлен\n' >&2; return 1; }
  RUN_NETID="$id"
  net_up "$id" "$agent" enforce >&2 || { printf 'запуск круга: не удалось поднять сеть и kit-egress\n' >&2; return 1; }
  RUN_CID=$(container_create run "$agent" "$id" "" "${RUN_WORDS[@]}") || { RUN_CID=""; printf 'запуск круга: контейнер не создан\n' >&2; return 1; }
  copy_in "$RUN_CID" "$stage" /work in out || { printf 'запуск круга: копирование внутрь не удалось\n' >&2; return 1; }
  # shellcheck disable=SC2086  # st_in = «<каталог-назначения> <верхний каталог>» от run_stage_login
  set -- $st_in
  if [ "$1" = "/run" ]; then
    copy_in "$RUN_CID" "$stage/run" /run secrets || { printf 'запуск круга: копирование входа не удалось\n' >&2; return 1; }
  else
    copy_in "$RUN_CID" "$stage/home" "$1" "$2" || { printf 'запуск круга: копирование входа не удалось\n' >&2; return 1; }
  fi
}

# run_round_abort: убрать контейнер, сеть и stage круга, который не запустился (журнал kit-egress такого круга не пишется).
run_round_abort() {
  if [ -n "$RUN_CID" ]; then docker rm -f "$RUN_CID" >/dev/null 2>&1 || true; fi
  RUN_CID=""
  if [ -n "$RUN_NETID" ]; then net_down "$RUN_NETID" "" >/dev/null 2>&1 || true; fi
  RUN_NETID=""
  if [ -n "$RUN_STAGE" ]; then rm -rf "$RUN_STAGE"; fi
  RUN_STAGE=""
}

# run_round_stage_next <id> <tip> <stage> <исходная-задача> <try.log> <base0>: вход следующего круга в stage — полный bundle
# принятой ветки, origin (исходный base прогона), задача с хвостом проверок и самопроверка (run_stage_selfcheck: selfcheck.sh,
# selfcheck.base = base0, блок kit в task.md). Вызывать до accept_discard.
run_round_stage_next() {
  local id="$1" tip="$2" stage="$3" task="$4" trylog="$5" base0="$6"
  mkdir -p "$stage/in" "$stage/out" || return 1
  accept_make_next_base_bundle "$id" "$tip" "$stage/in/base.bundle" >/dev/null 2>&1 || return 1
  printf '%s\n' "$base0" >"$stage/in/origin" || return 1
  run_round_task "$task" "$trylog" "$stage/in/task.md" || return 1
  run_stage_selfcheck "$stage" "$base0" || return 1
}

# run_round_skip_msg <следующий_круг>: сообщение в stderr, когда остаток порога < 1 МиБ и следующий круг не запущен.
run_round_skip_msg() {
  local k lim
  k=$(kit_egress_limit_key "${RP_AGENT:-}")
  lim=$(kit_egress_limit "${RP_AGENT:-}")
  printf 'круг %s не запущен: остаток порога %s=%s МиБ меньше 1 МиБ (отправлено %s байт)\n' "$1" "$k" "$lim" "${EGA_UP:-0}" >&2
}

# cmd_run: круги r = 1..KIT_TRY_ROUNDS в одном прогоне (один id, одна папка). Круг: stage, сеть, контейнер, агент, приём по
# всему диапазону base0..tip, try. Следующий круг — только если причины круга ровно TRY_RED (см. «следующий круг» ниже).
# Круг больше первого без новых коммитов (tip = rbase) после круга с причинами ровно TRY_RED: проверки один раз заново на той
# же вершине (run_recheck_ok); зелёные — круг как обычный зелёный (сигнал TRY_RECHECK_GREEN), красные — NO_COMMITS и
# сигнал TRY_RECHECK_RED. Новых кругов агента повтор не добавляет.
# Переменные: base0 — исходный base прогона (не меняется; приём, try, сводка, отметка готовности); rbase — принятый tip прошлого
# круга (нужен только run_plan: base для entry). Файлы прошлых кругов: out-<r>/, try-<r>.log, egress-<r>.log; последний — без номера.
cmd_run() {
  local id tkey tpath base0="-" rbase="" top="" taskf="" run_dir stage logw cid rc=0 secs wd_secs t0 now t00 tt0
  local acc tip="" ncode="" brpath="" evpath="" mb try_out="" trc=1 tryb="" rdy=0 wipmark=0
  local prev_reasons="" recheck=0 qx=0 mm2="" mw mdiff=0 qbundle=""
  local r=1 rounds rsecs=0 nextr=0 sigs_all="" rr_lines="" rdone=0 sfail=0 usage_all="" models_all="" calls_all="" hpath mexp mmis mround
  run_parse "$@"
  # число кругов — только из kit.env (окружение не подменяет); нет ключа — 2; проверка до dry-run и до контейнеров
  unset KIT_TRY_ROUNDS KIT_RUNS_KEEP_DAYS KIT_FAILED_KEEP_DAYS
  unset KIT_EGRESS_ROUND_MB
  run_env_models_reset
  kit_load
  KIT_TRY_ROUNDS="${KIT_TRY_ROUNDS-2}"
  run_rounds_ok "$KIT_TRY_ROUNDS" || die "KIT_TRY_ROUNDS: нужно целое от 1 до 5, получено: «${KIT_TRY_ROUNDS}»"
  rounds="$KIT_TRY_ROUNDS"
  # модель обязательна и проверяется по списку агента до dry-run и до любого docker
  run_model_resolve "$RP_AGENT"
  S_MODEL_MISMATCH=false S_MODELS_EXPECTED="" S_MODELS_LINES=""
  run_require_enforce
  run_require_kit_clean
  id=$(kit_run_id)
  if [ -n "$RP_DRY" ]; then
    top=$(run_repo_top "$RP_REPO" 1)
    taskf=$(run_task_file "$top" "$RP_TASK")
    tkey=$(run_task_key "$taskf") || die "в заголовке файла задачи нет ключа задачи (# DEMO-1 · …)"
    tpath=$(run_task_path "$taskf") || exit 1
    kit_gen "$RP_AGENT" || die "склейка ролей и шапок не удалась"
    run_plan "$RP_AGENT" "$id" "$RP_ROLE" "$base0" "$RUN_MODEL" "$tpath"
    printf 'прогон (dry-run): агент %s, роль %s, id %s, base n/a (git не нужен)\n' "$RP_AGENT" "$RP_ROLE" "$id"
    printf 'кругов: %s (KIT_TRY_ROUNDS; следующий круг — только при красных проверках)\n' "$rounds"
    printf 'образ: %s\n' "$(container_image run "$RP_AGENT")"
    printf 'флаги: %s\n' "$(run_quote "${CONTAINER_ARGS[@]}")"
    printf 'команда: %s\n' "$(run_quote "${RUN_WORDS[@]}")"
    run_mount_report
    printf 'копирование внутрь (docker cp): /work/in/base.bundle, /work/in/task.md, вход агента (%s), без записи на хосте\n' "$RP_AGENT"
    return 0
  fi
  # файл задачи и ключ задачи проверяются до docker и до любых записей в состояние
  top=$(run_repo_top "$RP_REPO" "")
  taskf=$(run_task_file "$top" "$RP_TASK")
  tkey=$(run_task_key "$taskf") || die "в заголовке файла задачи нет ключа задачи (# DEMO-1 · …)"
  tpath=$(run_task_path "$taskf") || exit 1
  command -v docker >/dev/null 2>&1 || die "docker не найден"
  command -v jq >/dev/null 2>&1 || die "jq не найден (нужен для сводки)"
  docker image inspect "$(container_image run "$RP_AGENT")" >/dev/null 2>&1 || die "нет образа $(container_image run "$RP_AGENT"): ./run.sh build"
  docker image inspect "$(container_image try "$RP_AGENT")" >/dev/null 2>&1 || die "нет образа $(container_image try "$RP_AGENT"): ./run.sh build"
  state_init
  kit_gen "$RP_AGENT" || die "склейка ролей и шапок не удалась"
  runs_gc "$(kit_state_dir)/runs" "$(runs_keep_days)"
  run_dirty_warning "$top"
  run_dir="$(kit_state_dir)/runs/$id"
  mkdir -p "$(kit_state_dir)/runs"
  chmod 700 "$(kit_state_dir)/runs"
  mkdir "$run_dir" || die "папка прогона не создана: $run_dir"
  chmod 700 "$run_dir"
  stage="$run_dir/stage"
  RUN_ID="$id"
  RUN_STAGE="$stage"
  RUN_EGLOG="$run_dir/egress.log"
  RUN_DIR="$run_dir"
  trap run_cleanup EXIT
  trap 'kit_on_signal 130' INT
  trap 'kit_on_signal 143' TERM
  trap 'kit_on_signal 129' HUP
  mkdir -p "$stage/in" "$stage/out"
  base0=$(run_make_base_bundle "$top" "$RP_BASE" "$stage/in/base.bundle")
  rbase="$base0"
  cp "$taskf" "$stage/in/task.md"
  cp "$taskf" "$run_dir/task.md"
  run_stage_selfcheck "$stage" "$base0" || die "вход прогона не подготовлен: самопроверка"
  egress_acc_reset
  S_STARTED=$(date -u +%Y-%m-%dT%H:%M:%SZ)
  # квота agy до прогона (тот же probe_quota_fetch, что у compare; время пробы в seconds не входит). Нет снимка — null.
  # Копия bundle базы нужна и для снимка «после» (stage/ к тому времени убран); id пробы <id>qa/<id>qb.
  # shellcheck disable=SC2034  # S_QUOTA_*, S_AUDITOR_VERDICT читает run_summary_json
  S_QUOTA_BEFORE=null S_QUOTA_AFTER=null S_SPEND_LINES="" S_AUDITOR_VERDICT="none"
  if [ "$RP_AGENT" = "agy" ]; then
    qbundle="$run_dir/quota-base.bundle"
    if cp "$stage/in/base.bundle" "$qbundle" 2>/dev/null; then
      S_QUOTA_BEFORE=$(probe_quota_snapshot agy "${id}qa" "$qbundle" "$base0") || S_QUOTA_BEFORE=null
    fi
  fi

  t00=$(date +%s)
  while :; do
    run_plan "$RP_AGENT" "$id" "$RP_ROLE" "$rbase" "$RUN_MODEL" "$tpath"
    secs=$(run_secs "$KIT_TIMEOUT")
    wd_secs=$((secs + 120))
    t0=$(date +%s)
    RUN_STAGE="$stage"
    sfail=0
    # журнал kit-egress круга r>1 пишется в egress-new.log (egress.log прошлого круга цел при сигнале в окне запуска); порог — остаток на прогон
    if [ "$r" -gt 1 ]; then RUN_EGLOG="$run_dir/egress-new.log"; else RUN_EGLOG="$run_dir/egress.log"; fi
    KIT_EGRESS_ROUND_MB=$(egress_round_left) || KIT_EGRESS_ROUND_MB=""
    if [ "${KIT_EGRESS_ROUND_MB:-0}" = 0 ]; then unset KIT_EGRESS_ROUND_MB; fi
    if [ "$r" -gt 1 ] && ! run_round_slot_free "$id"; then
      printf 'запуск круга %s: остались контейнеры или сети с меткой kit.run=%s\n' "$r" "$id" >&2
      sfail=1
    fi
    if [ "$sfail" -eq 0 ] && ! run_round_launch "$id" "$RP_AGENT" "$stage"; then
      if [ "$r" -eq 1 ]; then die "запуск прогона не удался"; fi
      sfail=1
    fi
    if [ "$sfail" -eq 1 ]; then
      run_round_abort
      break
    fi
    cid="$RUN_CID"
    rm -rf "$stage"
    RUN_STAGE=""
    if [ "$r" -gt 1 ]; then
      # журналы прошлого круга получают номер; последний круг всегда без номера
      mv "$run_dir/out" "$run_dir/out-$((r - 1))" 2>/dev/null || true
      mv "$run_dir/try.log" "$run_dir/try-$((r - 1)).log" 2>/dev/null || true
    fi

    logw="$run_dir/watchdog-$r.flag"
    rm -f "$logw"
    run_watchdog_start "$wd_secs" "$cid" "$logw"
    run_progress_start "$cid" "$RP_AGENT" "$r" "$t00" "$run_dir"
    # сторож моделей (agy): модель менеджера, помощников или встроенного субагента не та — docker kill, причина MODEL_GUARD
    gflag="$run_dir/guard-$r.flag"
    rm -f "$gflag"
    run_guard_start "$cid" "$RP_AGENT" "$(run_models_expected "$RP_AGENT" "$(run_main_model "$RP_AGENT" "$RP_ROLE" "$RUN_MODEL")")" "$gflag" "$run_dir/guard"
    # в фоне: TERM/INT/HUP обрабатываются сразу, обработчик убивает контейнер (см. kit_wait_pid)
    # вывод контейнера — в state/runs/<id>/container-<круг>.log (права 600, предел размера)
    run_container_attach "$cid" "$run_dir/container-$r.log"
    rc=$KIT_WAIT_RC
    run_guard_stop
    run_watchdog_stop
    rm -rf "$run_dir/guard"

    mkdir "$run_dir/out"
    chmod 700 "$run_dir/out"
    mb=${KIT_MAX_BRANCH_MB:-20}
    case "$mb" in '' | *[!0-9]*) mb=20 ;; esac
    brpath="" evpath=""
    if run_fetch_file "$cid" /work/out/branch.bundle "$run_dir/out" $(((mb + 1) * 1048576)); then brpath="$run_dir/out/branch.bundle"; fi
    if run_fetch_file "$cid" /work/out/events.jsonl "$run_dir/out" 4194304; then evpath="$run_dir/out/events.jsonl"; fi
    # только opencode: экспорт сессии (из него run_usage_parse берёт модель); нет файла — не ошибка
    if [ "$RP_AGENT" = "opencode" ]; then run_fetch_file "$cid" /work/out/session.json "$run_dir/out" 4194304 || true; fi
    # только agy: реестр вызовов kit-helper (недоверенный файл: предел размера, белые наборы при разборе); нет файла — не ошибка
    hpath=""
    if [ "$RP_AGENT" = "agy" ] && run_fetch_file "$cid" /work/out/helpers.jsonl "$run_dir/out" 4194304; then hpath="$run_dir/out/helpers.jsonl"; fi
    # финальная сверка сторожа моделей (agy): нарушение в последние секунды до выхода контейнера тоже даёт MODEL_GUARD
    gfinal=""
    RUN_GUARD_BLIND=""
    if [ "$RP_AGENT" = "agy" ]; then
      run_guard_final "$cid" "$RP_AGENT" "$(run_models_expected "$RP_AGENT" "$(run_main_model "$RP_AGENT" "$RP_ROLE" "$RUN_MODEL")")" \
        "$run_dir/out" >"$run_dir/guard-final-$r.txt" || gfinal=$(head -n 1 "$run_dir/guard-final-$r.txt")
    fi
    RUN_SIGNALS=""
    if [ "$RP_AGENT" = "agy" ]; then run_login_return "$cid" "$run_dir"; fi
    docker rm -f "$cid" >/dev/null 2>&1 || true
    RUN_CID=""
    net_down "$id" "$RUN_EGLOG" >/dev/null 2>&1 || true
    RUN_NETID=""
    if [ "$r" -gt 1 ]; then
      mv "$run_dir/egress.log" "$run_dir/egress-$((r - 1)).log" 2>/dev/null || true
      mv "$RUN_EGLOG" "$run_dir/egress.log" 2>/dev/null || true
      RUN_EGLOG="$run_dir/egress.log"
    fi
    egress_digest "$RUN_EGLOG"
    egress_acc_add
    egress_acc_apply

    now=$(date +%s)
    rsecs=$((rsecs + now - t0))
    S_ID="$id" S_AGENT="$RP_AGENT" S_ROLE="$RP_ROLE" S_BASE="$base0" S_TIP="" S_BRANCH="" S_EXIT="$rc" S_SECONDS="$rsecs"
    S_MODEL="$RUN_MODEL"
    # расход круга (events — недоверенный вход: только белые наборы run_usage_parse); по кругам суммируется в сводке
    usage_all="$usage_all$(run_usage_parse "$RP_AGENT" "${evpath:-/nonexistent}")"$'\n'
    S_USAGE_LINES="$usage_all"
    S_SPEND_LINES="${S_SPEND_LINES:-}$(run_spend_journals "$RP_AGENT" "$run_dir/out")"$'\n'
    # заданные модели по ролям и сверка с тем, что сообщил агент (null — не расхождение); расхождение — MODEL_MISMATCH
    mexp=$(run_models_expected "$RP_AGENT" "$(run_main_model "$RP_AGENT" "$RP_ROLE" "$RUN_MODEL")")
    mround=$(run_models_parse "$RP_AGENT" "${evpath:-/nonexistent}" "${hpath:-}")
    models_all="$models_all$mround"$'\n'
    calls_all="$calls_all$(run_helpers_calls "$RP_AGENT" "${hpath:-}")"$'\n'
    S_MODELS_EXPECTED="$mexp" S_MODELS_LINES="$models_all" S_CALLS_LINES="$calls_all"
    mmis=$(printf '%s\n' "$mround" | run_models_mismatch "$mexp")
    # agy: init.model — модель, на которую оркестратор мог маршрутизировать; соответствие заданной не подтверждено живым прогоном,
    # поэтому расхождение менеджера agy не отказ готовности (MODEL_MISMATCH), а сигнал MODEL_REPORTED_DIFFERS; помощники — как у всех
    mdiff=0
    if [ "$RP_AGENT" = "agy" ]; then
      mm2=""
      for mw in $mmis; do
        if [ "$mw" = manager ]; then mdiff=1; else mm2="$mm2 $mw"; fi
      done
      mmis=${mm2# }
    fi
    S_C_AGENT=false S_C_RESULT=false S_C_ACCEPT=false S_C_COMMITS=false S_C_TRY=false
    S_REASONS="" S_TRYNOTE="" S_AUDITOR_VERDICT="none" tip="" trc=1 recheck=0
    if [ "$mdiff" -eq 1 ]; then RUN_SIGNALS="$RUN_SIGNALS MODEL_REPORTED_DIFFERS"; fi
    run_auditor_apply "$RP_AGENT" "$run_dir/out"
    # исчерпанный лимит движка (событие в events): причина QUOTA_EXHAUSTED первой вместо AGENT_FAILED и RESULT_BAD; таймаут её вытесняет
    qx=0
    if [ -n "$evpath" ] && run_quota_exhausted "$RP_AGENT" "$evpath"; then qx=1; fi
    S_GUARD_REASON=""
    if gwhy=$(run_guard_fired "$gflag"); then
      # сторож моделей убил контейнер: причина первой, агент не считается завершённым
      S_REASONS="MODEL_GUARD"
      S_GUARD_REASON="$gwhy"
      qx=0
      printf 'сторож моделей: прогон остановлен: %s\n' "$gwhy" >&2
    elif [ "$rc" -eq 0 ]; then
      S_C_AGENT=true
    elif [ -e "$logw" ] || [ "$rc" -eq 124 ]; then
      S_REASONS="AGENT_TIMEOUT"
      qx=0
    elif [ "$qx" -eq 1 ]; then
      S_REASONS="QUOTA_EXHAUSTED"
    else
      S_REASONS="AGENT_FAILED"
    fi
    if [ -n "$evpath" ] && run_event_ok "$RP_AGENT" "$evpath"; then
      S_C_RESULT=true
    elif [ "$qx" -eq 1 ]; then
      if [ "$S_REASONS" != "QUOTA_EXHAUSTED" ]; then S_REASONS="QUOTA_EXHAUSTED${S_REASONS:+ $S_REASONS}"; fi
    else
      S_REASONS="$S_REASONS RESULT_BAD"
    fi
    if [ -n "$mmis" ]; then S_MODEL_MISMATCH=true; S_REASONS="$S_REASONS MODEL_MISMATCH"; fi
    if [ -z "$S_GUARD_REASON" ] && [ -n "$gfinal" ]; then
      S_REASONS="$S_REASONS MODEL_GUARD"
      S_GUARD_REASON="финальная сверка: $gfinal"
      printf 'сторож моделей: %s\n' "$S_GUARD_REASON" >&2
    fi
    S_GUARD_BLIND=$(run_guard_blind "$gflag")
    if [ -n "$RUN_GUARD_BLIND" ]; then S_GUARD_BLIND="${S_GUARD_BLIND:+$S_GUARD_BLIND; }$RUN_GUARD_BLIND"; fi
    if [ -z "$brpath" ]; then
      S_REASONS="$S_REASONS NO_COMMITS"
    else
      acc=$(accept_branch "$top" "$brpath" "$id" "$base0" "${taskf#"$top"/}") || true
      case "$acc" in
        "ACCEPT_OK "*)
          tip=${acc#ACCEPT_OK }
          if [ "$r" -gt 1 ] && [ "$tip" = "$rbase" ] && ! run_recheck_ok "$r" "$prev_reasons" "$S_C_AGENT" "$S_C_RESULT" "$mmis" "${EG_OVER:-false}"; then
            # агент круга не добавил коммитов к принятой ветке прошлого круга, и повтор проверок не оправдан (прошлый круг
            # закончился не только красными проверками или у этого круга есть свои причины): NO_COMMITS
            S_REASONS="$S_REASONS NO_COMMITS"
            tip=""
          else
            # круг без новых коммитов после ровно TRY_RED: проверки один раз заново на той же вершине (случайный сбой окружения)
            if [ "$r" -gt 1 ] && [ "$tip" = "$rbase" ]; then recheck=1; fi
            S_C_ACCEPT=true
            S_C_COMMITS=true
            S_TIP="$tip"
            RUN_SIGNALS="$RUN_SIGNALS $(accept_signals "$id" 2>/dev/null)"
          fi ;;
        "ACCEPT_REJECT NO_COMMITS"*) S_REASONS="$S_REASONS NO_COMMITS" ;;
        "ACCEPT_REJECT "*)
          ncode=${acc#ACCEPT_REJECT }
          ncode=${ncode%% *}
          S_REASONS="$S_REASONS $ncode" ;;
        *) S_REASONS="$S_REASONS INTERNAL" ;;
      esac
      if [ "$S_C_ACCEPT" = true ] && [ "$S_REASONS" != "${S_REASONS#*AGENT_TIMEOUT}" ]; then
        # таймаут агента: принятая ветка сохраняется для wip-пуша (./run.sh task), проверки не идут, готовности нет
        if accept_publish "$top" "$id" "$tip" >/dev/null 2>&1; then
          S_BRANCH="agent/$id"
          S_TRYNOTE="таймаут: проверки не запускались, состояние для ветки wip/${tkey:+$tkey-}$id"
          wipmark=1
        else
          S_REASONS="$S_REASONS PUBLISH_FAILED"
        fi
      elif [ "$S_C_ACCEPT" = true ]; then
        tryb="$run_dir/try.bundle"
        if accept_make_try_bundle "$top" "$id" "$base0" "$tip" "$tryb" >/dev/null 2>&1; then
          # kit_try — в этой оболочке, не в $(…): иначе TERM ждал бы конца проверок. Хвост вывода проверок — в
          # state/runs/<id>/try.log (в сводку и stdout он не идёт: это текст кода агента).
          KIT_TRY_LOG="$run_dir/try.log"
          printf 'этап: проверки kit — начало\n' >&2
          tt0=$(date +%s)
          kit_try "$top" "$id" "$tryb" "$base0" >"$run_dir/try.note" 2>/dev/null && trc=0 || trc=$?
          KIT_TRY_LOG=""
          run_try_stage_line "$trc" $(($(date +%s) - tt0)) >&2
          try_out=$(cat "$run_dir/try.note" 2>/dev/null) || try_out=""
          rm -f "$run_dir/try.note" "$tryb"
          S_TRYNOTE="$try_out"
          if [ "$trc" -eq 0 ]; then
            S_C_TRY=true
            if accept_publish "$top" "$id" "$tip" >/dev/null 2>&1; then
              S_BRANCH="agent/$id"
              if [ "$recheck" -eq 1 ]; then RUN_SIGNALS="$RUN_SIGNALS TRY_RECHECK_GREEN"; fi
            else
              S_C_TRY=false
              S_REASONS="$S_REASONS PUBLISH_FAILED"
            fi
          elif [ "$recheck" -eq 1 ]; then
            # повтор красный (любой ненулевой код kit_try): как «нет коммитов»; приём откатывается, сводка о проверках остаётся
            S_C_ACCEPT=false S_C_COMMITS=false S_C_TRY=false S_TIP="" S_BRANCH="" tip=""
            S_REASONS="$S_REASONS NO_COMMITS"
            RUN_SIGNALS="$RUN_SIGNALS TRY_RECHECK_RED"
          else
            case "$trc" in
              2) S_REASONS="$S_REASONS TRY_REFUSED" ;;
              3) S_REASONS="$S_REASONS TRY_TIMEOUT" ;;
              *) S_REASONS="$S_REASONS TRY_RED" ;;
            esac
          fi
        else
          S_REASONS="$S_REASONS INTERNAL"
        fi
      fi
    fi
    if [ "${EG_OVER:-false}" = true ]; then S_REASONS="$S_REASONS EGRESS_OVER_LIMIT"; fi
    S_REASONS=${S_REASONS# }
    prev_reasons="$S_REASONS"
    rr_lines="$rr_lines$r $S_REASONS"$'\n'
    sigs_all="$sigs_all $RUN_SIGNALS"
    rdone=$r

    # следующий круг: причины круга ровно TRY_RED (агент, итог, приём и коммиты в порядке, объём не превышен);
    # QUOTA_EXHAUSTED (лимит движка: новый круг упрётся в тот же лимит), AGENT_FAILED, AGENT_TIMEOUT, RESULT_BAD, EGRESS_OVER_LIMIT, TRY_REFUSED, TRY_TIMEOUT и отказы приёма круга не запускают
    nextr=0
    if [ "$r" -lt "$rounds" ] && [ "$S_REASONS" = "TRY_RED" ] && [ "$S_C_AGENT" = true ] && [ "$S_C_RESULT" = true ] &&
      [ "$S_C_ACCEPT" = true ] && [ "$S_C_COMMITS" = true ] && [ "${EG_OVER:-false}" != true ]; then
      if ! egress_round_left >/dev/null; then
        run_round_skip_msg "$((r + 1))"
      else
        nextr=1
      fi
    fi
    if [ "$nextr" -eq 1 ]; then
      RUN_STAGE="$stage"
      if ! run_round_stage_next "$id" "$tip" "$stage" "$run_dir/task.md" "$run_dir/try.log" "$base0"; then
        printf 'запуск круга %s: вход круга не подготовлен\n' "$((r + 1))" >&2
        rm -rf "$stage"
        RUN_STAGE=""
        S_REASONS="$S_REASONS ROUND_START_FAILED"
        nextr=0
      fi
    fi
    accept_discard "$id" 2>/dev/null || true
    if [ "$nextr" -eq 1 ]; then
      rbase="$tip"
      r=$((r + 1))
      continue
    fi
    break
  done

  if [ "$sfail" -eq 1 ]; then S_REASONS="${S_REASONS# } ROUND_START_FAILED"; fi
  S_REASONS=${S_REASONS# }
  S_ROUNDS="$rdone" S_ROUND_REASONS="$rr_lines"
  # квота agy после прогона; снимок «до» или «после» не снялся (null) — сигнал QUOTA_UNKNOWN (только если запущен хотя бы один круг) (после цикла, не в RUN_SIGNALS круга)
  if [ "$RP_AGENT" = "agy" ]; then
    if [ "$rdone" -gt 0 ] && [ -f "$qbundle" ]; then
      S_QUOTA_AFTER=$(probe_quota_snapshot agy "${id}qb" "$qbundle" "$base0") || S_QUOTA_AFTER=null
    fi
    rm -f "$qbundle"
    if [ "$rdone" -gt 0 ] && { [ "$S_QUOTA_BEFORE" = null ] || [ "$S_QUOTA_AFTER" = null ]; }; then sigs_all="$sigs_all QUOTA_UNKNOWN"; fi
  fi
  # shellcheck disable=SC2086  # коды сигналов — слова без пробелов и спецзнаков
  S_SIGNALS=$(printf '%s\n' $sigs_all | LC_ALL=C sort -u | tr '\n' ' ') || S_SIGNALS=""
  if [ "$EG_SUMMARY" != yes ]; then S_SIGNALS="$S_SIGNALS EGRESS_SUMMARY_MISSING"; fi
  run_summary_json | tee "$run_dir/summary.json"
  if run_ready; then
    rdy=1
    run_ready_write "$id" "$base0" "$tip" "$top" "$taskf" "$RUN_MODEL" "$rsecs" "$S_ROUNDS" || info "ПРЕДУПРЕЖДЕНИЕ: отметка $KIT_STATE/ready/$id не записана: доставка невозможна" >&2
  fi
  if [ "$wipmark" -eq 1 ]; then
    run_wip_write "$id" "$base0" "$tip" "$top" "$taskf" || info "ПРЕДУПРЕЖДЕНИЕ: отметка $KIT_STATE/wip/$id не записана: wip-ветка не будет отправлена" >&2
  fi
  runs_tsv_append "$(kit_state_dir)/runs.tsv"
  run_dir_trim "$run_dir"
  [ "$rdy" -eq 1 ] || return 3
}

# ---------------------------------------------------------------------------
# try: канонические проверки ветки в контейнере kit-try (сеть none). База и раздел Harness — из HEAD репо на хосте.
# Коды выхода: 0 — зелёный; 3 — красный или таймаут; 1 — отказ до запуска (нет раздела Harness, нет образа и т. п.).
TRY_ID=""

try_exit_cleanup() {
  local rc=$?
  trap - EXIT INT TERM HUP
  run_watchdog_stop
  try_cleanup
  if [ -n "$TRY_ID" ]; then
    docker rm -f "kit-try-$TRY_ID" >/dev/null 2>&1 || true
    rm -rf "$KIT_ROOT/.tmp/try-in-$TRY_ID.d" "$KIT_ROOT/.tmp/try-$TRY_ID.d"
  fi
  exit "$rc"
}

cmd_try() {
  local id top base tip tmp bundle out rc=0 b
  try_parse "$@"
  kit_load
  command -v docker >/dev/null 2>&1 || die "docker не найден"
  top=$(run_repo_top "$TP_REPO" "")
  base=$(hgit -C "$top" rev-parse --verify --quiet "HEAD^{commit}") || die "в репозитории нет HEAD"
  tip=$(hgit -C "$top" rev-parse --verify --quiet "refs/heads/$TP_BRANCH^{commit}") || die "нет ветки: $TP_BRANCH"
  if ! _acc_hex40 "$base" || ! _acc_hex40 "$tip"; then die "недопустимый результат rev-parse"; fi
  id=$(kit_run_id)
  TRY_ID="$id"
  mkdir -p "$KIT_ROOT/.tmp"
  tmp="$KIT_ROOT/.tmp/try-in-$id.d"
  trap try_exit_cleanup EXIT
  trap 'kit_on_signal 130' INT
  trap 'kit_on_signal 143' TERM
  trap 'kit_on_signal 129' HUP
  mkdir -p "$tmp"
  bundle="$tmp/branch.bundle"
  b="refs/heads/$TP_BRANCH"
  if [ "$tip" = "$base" ]; then
    hgit -C "$top" bundle create -q "$bundle" "$b" >/dev/null 2>&1 || die "bundle ветки не создан"
  else
    hgit -C "$top" bundle create -q "$bundle" "$b" "^$base" >/dev/null 2>&1 || die "bundle ветки не создан"
  fi
  KIT_TRY_LOG="$tmp/log"
  # kit_try — в этой оболочке, не в $(…): иначе TERM ждал бы конца проверок
  kit_try "$top" "$id" "$bundle" "$base" >"$tmp/note" || rc=$?
  out=$(cat "$tmp/note" 2>/dev/null) || out=""
  printf '%s\n' "$out"
  if [ "$rc" -ne 0 ] && [ -s "$KIT_TRY_LOG" ]; then
    printf -- '--- хвост вывода проверок ---\n' >&2
    cat "$KIT_TRY_LOG" >&2
  fi
  case "$rc" in 0) return 0 ;; 2) return 1 ;; *) return 3 ;; esac
}

# ---------------------------------------------------------------------------
# cmd_probe: см. lib/probe.sh. Модель проверяется по списку агента до docker и до временных файлов.
cmd_probe() {
  local agent
  probe_parse "$@"
  unset KIT_EGRESS_ROUND_MB
  run_env_models_reset
  kit_load
  command -v jq >/dev/null 2>&1 || die "jq не найден"
  if [ "$PB_MODE" = report ]; then
    probe_report
    return
  fi
  if [ "$PB_MODE" = one ]; then
    agent="$PB_AGENT"
    # shellcheck disable=SC2034  # RP_MODEL читает run_model_resolve
    RP_MODEL="${PB_MODEL:-$(probe_default_model "$agent")}"
    run_model_resolve "$agent"
    # вход проверяется до образов и контейнеров: без него проба не запускает ни контейнеров, ни обращений к модели
    login_have "$agent" || die "нет входа в $agent: выполните ./run.sh login $agent (вход хранится в $(kit_state_dir)/login/$agent)"
  fi
  run_require_enforce
  run_require_kit_clean
  command -v docker >/dev/null 2>&1 || die "docker не найден"
  trap probe_cleanup EXIT
  trap 'kit_on_signal 130' INT
  trap 'kit_on_signal 143' TERM
  trap 'kit_on_signal 129' HUP
  if [ "$PB_MODE" = all ]; then
    probe_all
  else
    probe_one "$agent" "$RUN_MODEL"
  fi
}

# ---------------------------------------------------------------------------
# cmd_bench: см. lib/bench.sh. Модель проверяется по списку агента до docker и до временных файлов.
cmd_bench() {
  local agent
  bench_parse "$@"
  unset KIT_EGRESS_ROUND_MB
  run_env_models_reset
  kit_load
  command -v jq >/dev/null 2>&1 || die "jq не найден"
  if [ "$BN_MODE" = report ]; then
    bench_report
    return
  fi
  if [ "$BN_MODE" = one ]; then
    agent="$BN_AGENT"
    # shellcheck disable=SC2034  # RP_MODEL читает run_model_resolve
    RP_MODEL="$BN_MODEL"
    run_model_resolve "$agent"
    login_have "$agent" || die "нет входа в $agent: выполните ./run.sh login $agent (вход хранится в $(kit_state_dir)/login/$agent)"
  fi
  run_require_enforce
  run_require_kit_clean
  command -v docker >/dev/null 2>&1 || die "docker не найден"
  trap probe_cleanup EXIT
  trap 'kit_on_signal 130' INT
  trap 'kit_on_signal 143' TERM
  trap 'kit_on_signal 129' HUP
  if [ "$BN_MODE" = all ]; then
    bench_all
  else
    bench_one "$agent" "$RUN_MODEL"
  fi
}

# ---------------------------------------------------------------------------
# gateway: guardrails-концепт. Один флаг KIT_GATEWAY (kit.env) включает два блока — шлюз LLM (LiteLLM) и прокси.
# Концепт: команда только показывает, что будет поднято (docker-команды и конфиг), ничего не запускает; run и probe шлюз
# не используют. Значения — из kit.env (LITELLM_*, KIT_PROXY_*).
cmd_gateway() {
  [ $# -eq 0 ] || die "использование: ./run.sh gateway"
  kit_load
  case "${KIT_GATEWAY:-off}" in
    off)
      info "шлюз: выключен (KIT_GATEWAY=off в kit.env); включить — KIT_GATEWAY=on"
      return 0 ;;
    on) ;;
    *) die "KIT_GATEWAY: допустимо on или off, получено: ${KIT_GATEWAY}" ;;
  esac
  [ -f "$KIT_ROOT/${LITELLM_CONFIG:-}" ] || die "LITELLM_CONFIG: нет файла $KIT_ROOT/${LITELLM_CONFIG:-}"
  info "шлюз: включён (KIT_GATEWAY=on) — концепт, ничего не запускается"
  printf 'блок 1 — шлюз LLM (LiteLLM): образ %s, порт %s, конфиг %s\n' "${LITELLM_IMAGE:-?}" "${LITELLM_PORT:-4000}" "$LITELLM_CONFIG"
  printf '  docker run --rm --name kit-litellm -p 127.0.0.1:%s:4000 -v %q:/app/config.yaml:ro %s --config /app/config.yaml\n' \
    "${LITELLM_PORT:-4000}" "$KIT_ROOT/$LITELLM_CONFIG" "${LITELLM_IMAGE:-?}"
  printf '  агентам: базовый адрес модели http://kit-litellm:4000, хост kit-litellm добавляется в список kit-egress\n'
  printf 'блок 2 — прокси (концепт, не подключено): вышестоящий прокси %s; исключения: %s\n' "${KIT_PROXY_UPSTREAM:-не задан}" "${KIT_PROXY_NO_PROXY:-нет}"
  printf '  kit-egress эти значения пока не читает: выход идёт напрямую, только по маскам docker/egress/allow/<агент>.txt\n'
}

cmd_secret() {
  [ "${1:-}" = "set" ] || die "использование: ./run.sh secret set <имя>"
  [ -n "${2:-}" ] || die "укажите имя секрета"
  secret_set "$2"
}

# ---------------------------------------------------------------------------
PROBLEMS=""
problem() { PROBLEMS="${PROBLEMS}${PROBLEMS:+$'\n'}$*"; }
add_problems() { # <текст построчно>
  local l
  while IFS= read -r l; do [ -z "$l" ] || problem "$l"; done <<EOF2
$1
EOF2
}

check_docker() {
  local plat ver
  if ! command -v docker >/dev/null 2>&1; then
    problem "docker не найден"
    return 1
  fi
  if ! plat=$(docker version --format '{{.Server.Platform.Name}}' 2>/dev/null); then
    problem "Docker не отвечает (запущен ли Docker Desktop или сервис Docker?)"
    return 1
  fi
  case "$plat" in
    "Docker Desktop"*)
      ver=$(printf '%s' "$plat" | sed -n 's/^Docker Desktop \([0-9][0-9.]*\).*/\1/p')
      if [ -z "$ver" ]; then
        problem "версию Docker Desktop определить не удалось: $plat"
      elif ver_ge "$ver" 4.44.3; then
        info "Docker Desktop $ver (нужно не ниже 4.44.3): ок"
      else
        problem "Docker Desktop $ver ниже 4.44.3 (уязвимость CVE-2025-9074): обновите"
      fi ;;
    *)
      if [ "$(uname -s)" != "Linux" ]; then
        problem "Docker Engine на $(uname -s) не поддерживается (Docker Desktop ≥ 4.44.3 или Linux)"
        return 1
      fi
      ver=$(docker version --format '{{.Server.Version}}' 2>/dev/null || true)
      if [ -z "$ver" ]; then
        problem "версию Docker Engine определить не удалось"
      elif ver_ge "$ver" 26.0.0; then
        info "Docker Engine $ver (нужно не ниже 26.0.0): ок"
      else
        problem "Docker Engine $ver ниже 26.0.0 (уязвимость CVE-2024-29018, DNS из внутренних сетей): обновите"
      fi ;;
  esac
  info "расширенная изоляция Docker: не определяется"
  return 0
}

check_images() {
  local t
  for t in $KIT_IMAGE_TARGETS; do
    docker image inspect "$(kit_image "$t")" >/dev/null 2>&1 || problem "нет образа $(kit_image "$t"): выполните ./run.sh build"
  done
}

# check_kit_images_disk: сколько образов kit на диске и сколько места занимают (только сведение, не проблема).
check_kit_images_disk() {
  local out
  command -v docker >/dev/null 2>&1 || return 0
  out=$(docker image ls --format '{{.Repository}} {{.Size}}' 2>/dev/null) || return 0
  out=$(printf '%s\n' "$out" | awk '
    $1 ~ /^kit-/ {
      n++; v = $2 + 0; u = toupper($2); sub(/^[0-9.]+/, "", u)
      m = 1
      if (u == "KB") m = 1e3; else if (u == "MB") m = 1e6; else if (u == "GB") m = 1e9; else if (u == "TB") m = 1e12
      b += v * m
    }
    END {
      if (b >= 1e9) printf "%d, занимают: %.2f GB", n, b / 1e9
      else printf "%d, занимают: %.1f MB", n, b / 1e6
    }') || return 0
  info "образов kit на диске: $out"
}

# check_models: <АГЕНТ>_MODELS — слова из белого набора знаков; <АГЕНТ>_MODEL не пуста и входит в свой список;
# <АГЕНТ>_MODEL_<РОЛЬ> для каждой роли помощника не пуста и входит в тот же список.
# check_models [<разобранный текст kit_env_parse>]: ключи MODEL/MODELS — из текста (пустой текст допустим; различается по $#);
# без аргумента разбирает kit.env сам, при неудаче разбора — прежним путём через kit_env_get. Модели ролей — из загруженных
# переменных (kit.env уже загружена в cmd_check; сюда приходят только после успешной загрузки в check_kit_env).
check_models() {
  local a mvar lvar model list w found r msg cm_ok=1 cm_txt=""
  local -a words
  if [ $# -ge 1 ]; then
    cm_txt=$1
  elif ! cm_txt=$(kit_env_parse "$KIT_ROOT/kit.env" 2>/dev/null); then
    cm_ok=0
  fi
  for a in $KIT_AGENTS; do
    _kit_model_var_into mvar "$a" MODEL
    _kit_model_var_into lvar "$a" MODELS
    _kit_env_val_into model "$mvar" "$cm_ok" "$cm_txt"
    _kit_env_val_into list "$lvar" "$cm_ok" "$cm_txt"
    case "$list" in
      *[!A-Za-z0-9._:/\ -]*) problem "kit.env: $lvar содержит недопустимые знаки (имена через пробел, без масок)"; continue ;;
    esac
    if [ -z "$model" ]; then
      problem "kit.env: $mvar пуста: модель менеджера не задана (обязательна для каждого агента)"
    else
      found=""
      read -r -a words <<<"$list" || true
      for w in ${words[@]+"${words[@]}"}; do [ "$w" = "$model" ] && found=1; done
      if [ -z "$list" ]; then
        problem "kit.env: $mvar задана, а список $lvar пуст или отсутствует"
      elif [ -z "$found" ]; then
        problem "kit.env: $mvar не входит в $lvar"
      fi
    fi
    # общая проверка kit_role_model_problem читает загруженную kit.env (загружена в cmd_check; одинаково для всех агентов)
    for r in $KIT_MODEL_ROLES; do
      _kit_role_problem_into msg "$a" "$r"
      [ -z "$msg" ] || problem "kit.env: $msg"
    done
    if [ "$a" = "agy" ]; then
      local pm pfound pword
      local -a pwords
      _kit_env_val_into pm AGY_PROBE_MODEL "$cm_ok" "$cm_txt"
      if [ -z "$pm" ]; then
        problem "kit.env: AGY_PROBE_MODEL пуста: модель пробы agy не задана"
      elif [ -z "$list" ]; then
        problem "kit.env: AGY_PROBE_MODEL задана, а список AGY_MODELS пуст или отсутствует"
      else
        pfound=""
        read -r -a pwords <<<"$list" || true
        for pword in ${pwords[@]+"${pwords[@]}"}; do [ "$pword" = "$pm" ] && pfound=1; done
        [ -n "$pfound" ] || problem "kit.env: AGY_PROBE_MODEL не входит в AGY_MODELS"
      fi
    fi
  done
}

check_kit_env() {
  local k ck_txt ck_val
  if ! ck_txt=$(kit_env_parse "$KIT_ROOT/kit.env" 2>"$KIT_ROOT/.tmp/kitenv.err"); then
    problem "kit.env не читается: $(tr '\n' ' ' <"$KIT_ROOT/.tmp/kitenv.err")"
    return 1
  fi
  if ! (kit_env_load "$KIT_ROOT/kit.env") >/dev/null 2>"$KIT_ROOT/.tmp/kitenv.err"; then
    problem "kit.env: $(tr '\n' ' ' <"$KIT_ROOT/.tmp/kitenv.err")"
    return 1
  fi
  for k in $KIT_REQUIRED_KEYS; do
    kit_env_pick "$ck_txt" "$k" ck_val || problem "kit.env: нет ключа $k"
  done
  check_models "$ck_txt"
  _kit_env_val_into ck_val KIT_EGRESS_MODE 1 "$ck_txt"
  if [ "$ck_val" != "enforce" ]; then
    info "ПРЕДУПРЕЖДЕНИЕ: KIT_EGRESS_MODE не enforce (прогоны должны идти в enforce)"
  fi
}

check_run_flags() {
  local a kind mode out
  for a in $KIT_AGENTS; do
    for kind in egress egress-test; do
      for mode in enforce log; do
        container_args "$kind" "$a" check "$mode"
        if ! out=$(check_flags "$kind" "${CONTAINER_ARGS[@]}"); then
          add_problems "флаги $kind/$a ($mode): $(printf '%s' "$out" | tr '\n' ';')"
        fi
      done
    done
    for kind in run login try; do
      container_args "$kind" "$a" check
      if ! out=$(check_flags "$kind" "${CONTAINER_ARGS[@]}"); then
        add_problems "флаги $kind/$a: $(printf '%s' "$out" | tr '\n' ';')"
      fi
    done
  done
}

check_orphans() {
  local n
  n=$(docker ps -aq --filter label=kit.run | grep -c . || true)
  [ "$n" = "0" ] || info "ПРЕДУПРЕЖДЕНИЕ: остались контейнеры kit прогонов: $n (docker ps -a --filter label=kit.run)"
  n=$(docker network ls -q --filter label=kit.run | grep -c . || true)
  [ "$n" = "0" ] || info "ПРЕДУПРЕЖДЕНИЕ: остались сети kit прогонов: $n (docker network ls --filter label=kit.run)"
}

# ---------------------------------------------------------------------------
# Роли, шапки, имена моделей, слова-маркеры, память агентов (задача 003). Работают и в `check --static`;
# читают рабочие файлы (в том числе ещё не добавленные в git).
# ---------------------------------------------------------------------------
# Слова-маркеры «кто запускает kit»: роли, шапки, правила, скиллы, системные настройки и шаблон AGENTS.md проекта
# обязаны быть одинаковыми для любого запускающего (R5), поэтому слов о запускающем, планировании, расписании, доске,
# сессиях и т. п. в них нет. Поиск — подстрока без учёта регистра (grep -i -F) в UTF-8 локали (в LC_ALL=C регистр
# кириллицы не складывается), по фиксированным основам; список — единственное место. Целым словом ищутся только
# короткие «сто» и «cto» (подстрокой они попадают в «состоит», «director»). «session» — подстрока, кроме `sessionID`
# (имя параметра инструмента opencode в heads/opencode/manager.head).
CHECK_MARKERS_SUB="владел хозя человек постановщик планировщик диспетчер оркестратор портфел расписани оператор заказчик пользовател напоминани сесси доск таймер крон owner dispatch orchestrat portfolio board cron schedul operator customer user human telegram timer"
CHECK_MARKERS_WORD="сто cto ceo"
CHECK_MARKER_SESSION_RE='session(s|[^[:alpha:]]|$)'
CHECK_MARKER_FILES="docs/project-agents-template.md"
# Код kit (run.sh, lib/*.sh): узкий список русских основ про запускающего; английские user/owner не ищутся (имена вроде
# user в коде допустимы). Не считаются только: строки-присваивания CHECK_MARKERS_* (сами списки) и строка пробы локали в marker_locale;
# docs/ и README не сканируются.
CHECK_MARKERS_LIB="владел хозя человек диспетчер заказчик"

# marker_locale: UTF-8 локаль, в которой grep -i складывает регистр кириллицы (есть и в macOS, и в Linux)
marker_locale() {
  local l
  for l in en_US.UTF-8 C.UTF-8 ru_RU.UTF-8 en_US.utf8; do
    if [ "$(printf 'ВЛАДЕЛЕЦ' | LC_ALL=$l grep -i -c -F -e 'владел' 2>/dev/null || true)" = "1" ]; then printf '%s\n' "$l"; return 0; fi
  done
  return 1
}

# check_head_model <файл> <имя>: каждая строка model: в шапке agy — только inherit или пусто
# (заглушка: модель менеджера задаёт --model, модель роли — <АГЕНТ>_MODEL_<РОЛЬ> из kit.env; в собранную шапку её ставит kit_gen)
check_head_model() {
  local line val
  while IFS= read -r line; do
    val=${line#*:}
    val=${val// /}
    val=${val//$'\t'/}
    val=${val//$'\r'/}
    case "$val" in "" | inherit) ;; *) problem "шапка $2: model допустима только inherit или пусто (модель роли ставит kit из kit.env при сборке)" ;; esac
  done <<EOF2
$(grep -E '^[[:space:]]*["'"'"']?model["'"'"']?[[:space:]]*:' "$1" || true)
EOF2
}

# check_agy_head_keys <файл> <имя>: во frontmatter шапки agy (между первой и второй ---) только ключи из AGY_HEAD_KEYS,
# вида `ключ:` в начале строки; повтор ключа, ключ в кавычках, пробел или отступ перед ключом или двоеточием,
# чужой ключ (в т. ч. mcpServers) и строка без ключа — проблема. Пустые строки пропускаются.
check_agy_head_keys() {
  local msg line
  msg=$(awk -v keys="$AGY_HEAD_KEYS" '
    BEGIN { n = split(keys, ka, " "); for (i = 1; i <= n; i++) allowed[ka[i]] = 1; st = 0 }
    { sub(/\r$/, "") }
    NR == 1 { if ($0 != "---") { print "нет frontmatter (первая строка не ---)"; st = 3; exit } st = 1; next }
    st == 1 && $0 == "---" { st = 2; exit }
    st == 1 {
      if ($0 ~ /^[ \t]*$/) next
      if ($0 ~ /^[A-Za-z][A-Za-z0-9]*:/) {
        k = $0; sub(/:.*/, "", k)
        if (!(k in allowed)) print "строка " NR ": ключ " k " вне списка допустимых"
        else if (k in seen) print "строка " NR ": повтор ключа " k
        seen[k] = 1
      } else if ($0 ~ /^[ \t]*["\047]?[A-Za-z][A-Za-z0-9]*["\047]?[ \t]*:/) {
        print "строка " NR ": ключ в кавычках, с отступом или с пробелом перед двоеточием"
      } else {
        print "строка " NR ": строка без ключа"
      }
    }
    END { if (st == 1) print "нет закрывающей --- у frontmatter" }' "$1")
  while IFS= read -r line; do
    [ -z "$line" ] || problem "шапка $2: $line"
  done <<EOF2
$msg
EOF2
}

check_roles() {
  local r a f name line list t roles_dir
  roles_dir=$(kit_roles_dir 2>&1) || problem "$roles_dir"
  for r in $KIT_ROLES; do
    for a in $KIT_AGENTS; do
      [ -f "$KIT_ROOT/heads/$a/$r.head" ] || problem "нет шапки heads/$a/$r.head"
    done
  done
  for f in "$KIT_ROOT"/heads/agy/*.head; do
    [ -f "$f" ] || continue
    name="heads/agy/${f##*/}"
    if [ "$(grep -c '^[[:space:]]*tools:' "$f" || true)" -gt 1 ]; then
      problem "шапка $name: больше одной строки tools: (проверяется только первая)"
    fi
    line=$(grep -m1 '^tools:' "$f" || true)
    line=${line//$'\r'/}
    if [ -z "$line" ]; then
      problem "шапка $name: нет строки tools:"
    elif ! grep -Eq '^tools:[[:space:]]*\[[^]]*\][[:space:]]*$' <<<"$line"; then
      # блочный YAML-список (`tools:` + строки `- x`) не разбирается: допустима только однострочная форма
      problem "шапка $name: tools: только однострочным списком [a, b, c]"
    else
      list=${line#tools:}
      list=${list//\[/}
      list=${list//\]/}
      list=${list//,/ }
      for t in $list; do
        case " $AGY_TOOLS " in *" $t "*) ;; *) problem "шапка $name: инструмент $t вне списка AGY_TOOLS (lib/agents.sh)" ;; esac
      done
    fi
    check_head_model "$f" "$name"
    check_agy_head_keys "$f" "$name"
  done
  for f in "$KIT_ROOT"/heads/opencode/*.head; do
    [ -f "$f" ] || continue
    name="heads/opencode/${f##*/}"
    if grep -Eq '^[[:space:]]*["'"'"']?model["'"'"']?[[:space:]]*:' "$f"; then problem "шапка $name: строка model: не допускается (inherit убирает агента; модель роли вставляет kit_gen из kit.env)"; fi
    t=0
    case "${f##*/}" in manager.head) t=1 ;; esac
    if ! awk -v mgr="$t" '
      index(tolower($0), "action:") { a = tolower($0); sub(/.*action:[ \t]*/, "", a); gsub(/[ \t\r"]/, "", a) }
      tolower($0) ~ /effect:[ \t]*"?allow/ { if (!(mgr == 1 && a == "subagent")) bad = 1 }
      END { exit bad }' "$f"; then
      problem "шапка $name: effect: allow допустим только для subagent у менеджера"
    fi
  done
}

# check_model_names: имён моделей вне kit.env нет (модель — только значением *_MODEL; роли и шапки её не называют).
check_model_names() {
  local rc=0 out el
  el="ne""on|car""bon|ar""gon|hydro""gen"
  out=$(kit_git -C "$KIT_ROOT" grep --untracked -I -i -l -E \
    "(gemini-[0-9]|gemini [0-9]|(opus|sonnet|haiku|fable)[ -]?[0-9]|gpt-[0-9]|gpt-o""ss|(^|[^[:alnum:]_])($el)([^[:alnum:]_]|\$))" \
    -- . ':(exclude)kit.env' ':(exclude)docs' ':(exclude).tmp' ':(exclude)results' ':(exclude)README.md' ':(exclude)demo/README.md' 2>/dev/null) || rc=$?
  if [ "$rc" -gt 1 ]; then problem "проверка имён моделей не выполнилась (git grep, код $rc)"; return 0; fi
  while IFS= read -r f; do
    [ -z "$f" ] || problem "имя модели вне kit.env в файле $f"
  done <<EOF2
$out
EOF2
}

check_markers() {
  local d w f loc paths="" cm_hit
  local -a cm_e cm_f
  loc=$(marker_locale) || { problem "нет UTF-8 локали со складыванием регистра кириллицы (en_US.UTF-8, C.UTF-8): слова-маркеры не проверить"; return 0; }
  for d in roles heads rules skills system $CHECK_MARKER_FILES; do [ -e "$KIT_ROOT/$d" ] && paths="$paths $KIT_ROOT/$d"; done
  [ -n "$paths" ] || return 0
  # предфильтр: один grep по всем словам-основам; пусто — поштучный цикл по словам ниже ничего бы не нашёл
  cm_e=()
  for w in $CHECK_MARKERS_SUB; do cm_e+=(-e "$w"); done
  cm_hit=""
  if [ "${#cm_e[@]}" -gt 0 ]; then
    # shellcheck disable=SC2086  # paths — пути без пробелов; пути kit с пробелами не поддерживаются
    cm_hit=$(LC_ALL=$loc grep -rIl -i -F ${cm_e[@]+"${cm_e[@]}"} $paths 2>/dev/null || true)
  fi
  if [ -n "$cm_hit" ]; then
    # shellcheck disable=SC2086
    for w in $CHECK_MARKERS_SUB; do
      while IFS= read -r f; do
        [ -z "$f" ] || problem "слово-маркер «${w}» в ${f#"$KIT_ROOT"/}"
      done <<EOF2
$(LC_ALL=$loc grep -rIl -i -F -e "$w" $paths 2>/dev/null || true)
EOF2
    done
  fi
  # shellcheck disable=SC2086
  for w in $CHECK_MARKERS_WORD; do
    while IFS= read -r f; do
      [ -z "$f" ] || problem "слово-маркер «${w}» в ${f#"$KIT_ROOT"/}"
    done <<EOF2
$(LC_ALL=$loc grep -rIl -i -w -F -e "$w" $paths 2>/dev/null || true)
EOF2
  done
  # shellcheck disable=SC2086
  while IFS= read -r f; do
    [ -z "$f" ] || problem "слово-маркер «session» в ${f#"$KIT_ROOT"/}"
  done <<EOF2
$(LC_ALL=$loc grep -rIl -i -E -e "$CHECK_MARKER_SESSION_RE" $paths 2>/dev/null || true)
EOF2
  # код kit: один конвейер по всем файлам; пусто — цикл файл × слово ниже ничего бы не нашёл (исключения построчные)
  cm_f=()
  for f in "$KIT_ROOT/run.sh" "$KIT_ROOT"/lib/*.sh; do
    [ -f "$f" ] || continue
    cm_f+=("$f")
  done
  cm_e=()
  for w in $CHECK_MARKERS_LIB; do cm_e+=(-e "$w"); done
  cm_hit=""
  if [ "${#cm_f[@]}" -gt 0 ] && [ "${#cm_e[@]}" -gt 0 ]; then
    cm_hit=$(LC_ALL=$loc grep -h -i -F ${cm_e[@]+"${cm_e[@]}"} ${cm_f[@]+"${cm_f[@]}"} 2>/dev/null | grep -v -E -e '^CHECK_MARKERS_[A-Z]+=' -e "[|] LC_ALL=[$]l grep -i -c -F -e" || true)
  fi
  if [ -n "$cm_hit" ]; then
    for f in "$KIT_ROOT/run.sh" "$KIT_ROOT"/lib/*.sh; do
      [ -f "$f" ] || continue
      for w in $CHECK_MARKERS_LIB; do
        if LC_ALL=$loc grep -i -F -e "$w" "$f" 2>/dev/null | grep -v -E -e '^CHECK_MARKERS_[A-Z]+=' -e "[|] LC_ALL=[$]l grep -i -c -F -e" >/dev/null; then
          problem "слово-маркер «${w}» в ${f#"$KIT_ROOT"/}"
        fi
      done
    done
  fi
}

# check_memory: в git нет файлов памяти и журналов агентов (каталоги под system/ допустимы: там конфиги, не память;
# tests/fixtures/ — образцы событий для тестов, не журналы).
check_memory() {
  local out bad f
  out=$(kit_git -C "$KIT_ROOT" ls-files 2>/dev/null) || { problem "git ls-files не выполнился"; return 0; }
  bad=$({
    printf '%s\n' "$out" | grep -v '^system/' | grep -E '(^|/)(\.claude|\.gemini|\.agents|\.opencode|memory|brain|conversations|todos)(/|$)' || true
    printf '%s\n' "$out" | grep -v '^tests/fixtures/' | grep -E '\.jsonl$|\.db$|(^|/)MEMORY\.md$|(^|/)CLAUDE(\.local)?\.md$|(^|/)\.mcp\.json$|(^|/)\.claude\.json$' || true
  } | LC_ALL=C sort -u)
  while IFS= read -r f; do
    [ -z "$f" ] || problem "в git файл памяти или журнала агента: $f"
  done <<EOF2
$bad
EOF2
}

# check_probe_files <агент>: пути внутри контейнера для пробы доступа, по строке: по одному
# обычному файлу из каждого монтируемого каталога (файл выбирается на хосте — первый по имени).
check_probe_files() {
  local agent="$1" st d dst f
  st=$(cd -P "$(kit_state_dir)" && pwd) || return 1
  for d in "$st/gen/$agent:/kit/gen/$agent" "$KIT_ROOT/rules:/kit/rules" "$KIT_ROOT/system/$agent:/kit/system/$agent" "$KIT_ROOT/skills:/kit/skills"; do
    dst=${d#*:}
    d=${d%:"$dst"}
    f=$(find "$d" -type f 2>/dev/null | LC_ALL=C sort | head -n 1) || f=""
    if [ -n "$f" ]; then printf '%s\n' "$dst${f#"$d"}"; fi
  done
}

# check_probe <агент>: контейнер kit-probe (сеть none, те же монтирования readonly, что у run, uid 10001) читает перечисленные
# пути; нечитаемый путь — проблема. Контейнер пробы удаляется.
check_probe() {
  local agent="$1" id cid out line rc=0 paths p
  local -a plist
  paths=$(check_probe_files "$agent") || { problem "проба доступа ($agent): каталог состояния не открывается"; return 0; }
  plist=()
  while IFS= read -r p; do [ -z "$p" ] || plist+=("$p"); done <<EOF2
$paths
EOF2
  [ "${#plist[@]}" -gt 0 ] || return 0
  id="$(kit_run_id)p$agent"
  # shellcheck disable=SC2016  # скрипт выполняется в контейнере, переменные раскрывает его sh
  cid=$(container_create probe "$agent" "$id" "" sh -c 'rc=0; for f in "$@"; do head -c 1 -- "$f" >/dev/null 2>&1 || { echo "FAIL $f"; rc=1; }; done; exit $rc' kit-probe "${plist[@]}" 2>&1) || {
    problem "проба доступа ($agent): контейнер не создан: $cid"
    return 0
  }
  out=$(docker start -a "$cid" 2>&1) || rc=$?
  docker rm -f "$cid" >/dev/null 2>&1 || true
  while IFS= read -r line; do
    case "$line" in "FAIL "/*) problem "uid $KIT_UID не читает ${line#FAIL } ($agent)" ;; esac
  done <<EOF2
$out
EOF2
  if [ "$rc" -ne 0 ] && ! printf '%s\n' "$out" | grep -q '^FAIL /'; then
    problem "проба доступа ($agent): контейнер завершился с кодом $rc: $(printf '%s' "$out" | tail -n 3 | tr '\n' ' ')"
  fi
}

check_probes() {
  local a
  for a in $KIT_AGENTS; do
    docker image inspect "$(kit_image "$a")" >/dev/null 2>&1 || continue
    check_probe "$a"
  done
}

check_gen() {
  local a msg
  for a in $KIT_AGENTS; do
    if ! msg=$(kit_gen "$a" 2>&1); then add_problems "склейка ролей ($a): $msg"; fi
  done
}

cmd_check() {
  local static="" out live="" a lrc=0 nologin=0 tag
  for a in "$@"; do if [ "$a" = "--live" ]; then live=1; fi; done
  if [ -n "$live" ]; then
    check_live_parse "$@"
  fi
  if [ "${1:-}" = "--static" ]; then static=1; fi
  mkdir -p "$KIT_ROOT/.tmp"
  kit_env_load "$KIT_ROOT/kit.env" 2>/dev/null || true
  check_kit_env || true
  tag=$(kit_image_tag) && info "метка образов: $tag" || problem "метка образов не определена (KIT_IMAGE_TAG)"
  command -v jq >/dev/null 2>&1 || problem "jq не найден (нужен приёму ветки и сводке прогона)"
  if [ -z "$static" ]; then
    if check_docker; then
      check_images
    fi
  fi
  check_kit_images_disk
  [ -d "$(kit_state_dir)" ] || state_init
  if ! out=$(check_state "$KIT_ROOT"); then add_problems "$out"; fi
  if ! out=$(check_forbidden "$KIT_ROOT"); then add_problems "$out"; fi
  if [ -n "$static" ] && [ -z "${KIT_ROLES_DIR:-}" ]; then
    info "KIT_ROLES_DIR не задан: проверки ролей и склейки пропущены (нужны для run и probe; см. roles/README.md)"
  else
    check_roles
  fi
  check_model_names
  check_markers
  check_memory
  if ! { [ -n "$static" ] && [ -z "${KIT_ROLES_DIR:-}" ]; }; then check_gen; fi
  check_run_flags
  if [ -z "$static" ] && command -v docker >/dev/null 2>&1 && docker version >/dev/null 2>&1; then
    if ! out=$(check_container_env "$KIT_ROOT"); then add_problems "$out"; fi
    check_orphans
    check_probes
  fi
  if [ -z "$static" ]; then check_login_report || nologin=1; fi
  if [ -n "$PROBLEMS" ]; then
    printf 'Проблемы:\n' >&2
    while IFS= read -r out; do printf '  - %s\n' "$out" >&2; done <<EOF2
$PROBLEMS
EOF2
    return 1
  fi
  if [ -n "$static" ]; then info "статические проверки пройдены"; return 0; fi
  [ "$nologin" -eq 0 ] || return 1
  if [ -n "$live" ]; then
    check_live "$CL_AGENT" || lrc=1
    return "$lrc"
  fi
  info "ГОТОВ"
}

# ---------------------------------------------------------------------------
# compare-plan <репо> <файл-задачи>: печатает таблицу бюджетов из compare-set.tsv и команду compare из подтверждённых строк.
# Не читает вход и секреты, не запускает docker. Строка с моделью «?» (имя не подтверждено) в команду не попадает.
cmd_compare_plan() {
  local f="$KIT_ROOT/compare-set.tsv" rv repo="${1:-}" task="${2:-}" cls agent model status mins quota cmd="" skipped="" absent="" tmo
  [ "$#" -eq 2 ] || die "использование: ./run.sh compare-plan <путь-к-репо> <файл-задачи>"
  [ -f "$f" ] || die "нет $f"
  tmo=$(grep -m1 '^KIT_TIMEOUT=' "$KIT_ROOT/kit.env" | cut -d= -f2-)
  printf 'Бюджеты сравнения (compare-set.tsv); лимит прогона KIT_TIMEOUT=%s\n\n' "${tmo:-?}"
  printf '%-14s %-9s %-28s %-14s %-12s %s\n' класс агент модель статус 'макс. минут' 'макс. квота, %'
  while IFS="$(printf '\t')" read -r cls agent model status mins quota _; do
    case "$cls" in class | '' | '#'*) continue ;; esac
    case "$model" in @[A-Z]*) rv=$(grep -m1 "^${model#@}=" "$KIT_ROOT/kit.env" | cut -d= -f2-) ;; *) rv="$model" ;; esac
    case "$status" in confirmed | unconfirmed | absent) ;; *) die "compare-plan: строка $cls: статус «$status» (допустимо confirmed, unconfirmed, absent)" ;; esac
    if [ "$status" = confirmed ]; then
      case "$rv" in '' | '?') die "compare-plan: строка $cls: статус confirmed, а модель не подтверждена («$model»); впишите @КЛЮЧ из kit.env или поставьте unconfirmed" ;; esac
    fi
    printf '%-14s %-9s %-28s %-14s %-12s %s\n' "$cls" "$agent" "$rv" "$status" "$mins" "$quota"
    if [ "$status" = confirmed ]; then cmd="$cmd $agent:$rv"
    elif [ "$status" = absent ]; then absent="$absent $cls"
    else skipped="$skipped $cls"; fi
  done <"$f"
  printf '\n'
  if [ -n "$skipped" ]; then
    printf 'Модель не подтверждена, строки пропущены:%s. Имя берётся из списка моделей agy: добавьте в kit.env строку COMPARE_AGY_<ИМЯ>=<модель> (модель входит в AGY_MODELS),\n' "$skipped"
    printf 'в compare-set.tsv впишите @COMPARE_AGY_<ИМЯ> и статус confirmed.\n\n'
  fi
  if [ -n "$absent" ]; then printf 'Модели нет у агента (agy models), строки пропущены:%s.\n\n' "$absent"; fi
  printf 'Команда:\n'
  printf './run.sh compare %q %q%s\n' "$repo" "$task" "$cmd"
}

# cmd_models <агент>: список моделей agy — `agy models` в пробном контейнере (как probe_quota_agy), вывод — в stdout.
# Без входа — код 3. Живой вызов: сеть egress agy, как у прогона; модель не запрашивается.
cmd_models() {
  local id dir stage sha cid logw eglog rc=0 role
  [ "${1:-}" = agy ] && [ $# -eq 1 ] || { printf 'использование: ./run.sh models agy\n' >&2; exit 2; }
  login_have agy || { printf 'нет входа в agy: выполните ./run.sh login agy (вход хранится в %s/login/agy)\n' "$(kit_state_dir)" >&2; exit 3; }
  kit_load
  run_require_enforce
  command -v docker >/dev/null 2>&1 || die "docker не найден"
  id=$(kit_run_id)
  role=${KIT_ROLES%% *}
  dir=$(kit_tmp_dir "models-agy") || die "не удалось создать временную папку"
  stage="$dir/stage"
  logw="$dir/watchdog.flag"
  eglog="$dir/egress.log"
  mkdir -p "$stage/in" "$stage/out" "$dir/out"
  {
    kit_git init -q "$dir/repo" &&
      printf 'models\n' >"$dir/repo/models.txt" &&
      kit_git -C "$dir/repo" add models.txt &&
      kit_git -C "$dir/repo" -c user.name=kit -c user.email=kit@kit.local -c commit.gpgsign=false commit -q -m models &&
      kit_git -C "$dir/repo" bundle create "$stage/in/base.bundle" HEAD &&
      sha=$(kit_git -C "$dir/repo" rev-parse HEAD)
  } >/dev/null 2>&1 || { rm -rf "$dir"; die "не собран репозиторий пробы"; }
  printf 'models\n' >"$stage/in/task.md"
  kit_gen agy >/dev/null 2>&1 || { rm -rf "$dir"; die "склейка ролей не удалась"; }
  run_plan agy "$id" "$role" "$sha" "" >/dev/null 2>&1 || { rm -rf "$dir"; die "план контейнера не собран"; }
  # shellcheck disable=SC2034  # RUN_WORDS и RUN_STAGE читает run_round_launch
  RUN_WORDS=(kit-entry "$id" "$sha" "$PROBE_TIMEOUT" "$KIT_GIT_AUTHOR" agy -- agy models)
  RUN_STAGE="$stage"
  RUN_NETID=""
  RUN_CID=""
  trap check_live_cleanup EXIT
  trap 'kit_on_signal 130' INT
  trap 'kit_on_signal 143' TERM
  if ! run_round_launch "$id" agy "$stage" >/dev/null 2>&1; then
    run_round_abort
    rm -rf "$dir"
    die "контейнер не запущен"
  fi
  cid="$RUN_CID"
  run_watchdog_start $(($(run_secs "$PROBE_TIMEOUT") + 30)) "$cid" "$logw"
  docker start -a "$cid" >/dev/null 2>&1 &
  kit_wait_pid $!
  rc=$KIT_WAIT_RC
  run_watchdog_stop
  # stdout agy kit-entry пишет в /work/out/events.jsonl
  if run_fetch_file "$cid" /work/out/events.jsonl "$dir/out" 4194304 && [ ! -e "$logw" ]; then
    cat "$dir/out/events.jsonl"
  else
    rc=1
  fi
  docker rm -f "$cid" >/dev/null 2>&1 || true
  RUN_CID=""
  net_down "$id" "$eglog" >/dev/null 2>&1 || true
  RUN_NETID=""
  RUN_STAGE=""
  trap - EXIT INT TERM
  rm -rf "$dir"
  [ "$rc" -eq 0 ] || { printf 'agy models не дал вывода (код %s)\n' "$rc" >&2; exit 1; }
}

main() {
  local cmd="${1:-}"
  if [ $# -gt 0 ]; then shift; fi
  # метка образов — один раз: хеш коммита меняется, если дерево правят во время работы
  case "$cmd" in
    build | run | try | check | probe | bench | compare | models) KIT_IMAGE_TAG=$(kit_image_tag) || exit 1; export KIT_IMAGE_TAG ;;
  esac
  case "$cmd" in
    build | run | try | login | secret | check | probe | bench | compare | models | gateway) state_migrate ;;
  esac
  case "$cmd" in
    build) cmd_build ;;
    run) cmd_run "$@" ;;
    try) cmd_try "$@" ;;
    login) cmd_login "$@" ;;
    secret) cmd_secret "$@" ;;
    check) cmd_check "$@" ;;
    probe) cmd_probe "$@" ;;
    bench) cmd_bench "$@" ;;
    compare) compare_cmd "$@" ;;
    models) cmd_models "$@" ;;
    compare-plan) cmd_compare_plan "$@" ;;
    gateway) cmd_gateway "$@" ;;
    -h | --help | help | "") usage ;;
    *) usage >&2; exit 2 ;;
  esac
}

if [ "${BASH_SOURCE[0]}" = "$0" ]; then
  set -euo pipefail
  main "$@"
fi
