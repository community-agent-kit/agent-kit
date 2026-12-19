#!/usr/bin/env bash
# Входы агентов в `./run.sh check`: статус сохранённого входа и живая проба (`check --live`).
# Подключается через source после lib/common.sh, lib/agents.sh, lib/accept.sh и lib/runner.sh. Совместимо с bash 3.2 и bash 5.
# Содержимое файлов входа не читается в переменные и не печатается: jq пишет только в /dev/null.

# login_status <агент>: печатает одну строку о входе; код 0 — вход сохранён и годен, 1 — нет.
login_status() {
  local agent="$1" f rel why=""
  f=$(agent_login_host_path "$agent") || { printf 'вход %s: нет (неизвестный агент)\n' "$agent"; return 1; }
  rel=${f#"$KIT_ROOT"/}
  if [ -L "$f" ]; then
    why="не обычный файл"
  elif [ ! -e "$f" ]; then
    why="нет файла"
  elif [ ! -f "$f" ]; then
    why="не обычный файл"
  elif [ "$(file_mode "$f")" != "600" ]; then
    why="права не 600"
  elif [ ! -s "$f" ]; then
    why="пустой"
  else
    case "$agent" in
      agy | opencode)
        if ! command -v jq >/dev/null 2>&1; then
          why="не проверен: нет jq"
        elif ! jq -e . <"$f" >/dev/null 2>&1; then
          why="не JSON"
        fi ;;
    esac
  fi
  if [ -n "$why" ]; then
    printf 'вход %s: нет (%s: %s)\n' "$agent" "$rel" "$why"
    return 1
  fi
  printf 'вход %s: сохранён (%s)\n' "$agent" "$rel"
}

# login_have <агент>: код 0, если вход есть и годен (без печати).
login_have() {
  login_status "$1" >/dev/null 2>&1
}

# check_login_report: строка о входе каждого агента, затем «нет входа: <агент>» по остальным. Код 0 — вход есть хотя бы у
# одного; иначе печатается последней строкой пояснение и код 1.
check_login_report() {
  local a n=0 missing=""
  for a in $KIT_AGENTS; do
    if login_status "$a"; then n=$((n + 1)); else missing="$missing $a"; fi
  done
  if [ "$n" -eq 0 ]; then
    printf 'нет входа ни в одного агента: ./run.sh login <агент>\n'
    return 1
  fi
  for a in $missing; do printf 'нет входа: %s\n' "$a"; done
  return 0
}

# check_live_parse <аргументы после check>: CL_AGENT (пусто — все). Нужен --live; --agent <агент из KIT_AGENTS>;
# всё прочее (в том числе --static) — отказ.
# shellcheck disable=SC2034  # CL_AGENT читает cmd_check в run.sh
check_live_parse() {
  local live=""
  CL_AGENT=""
  while [ $# -gt 0 ]; do
    case "$1" in
      --live) live=1; shift ;;
      --agent)
        [ $# -ge 2 ] || die "--agent: нужно значение"
        case " $KIT_AGENTS " in *" $2 "*) ;; *) die "--agent: неизвестный агент: $2 (agy, opencode)" ;; esac
        CL_AGENT="$2"
        shift 2 ;;
      --static) die "--live несовместим с $1" ;;
      *) die "check --live: неизвестный аргумент: $1" ;;
    esac
  done
  [ -n "$live" ] || die "check --live: нужен флаг --live"
}

CL_PROMPT='Ответь одним словом: ok'
CL_TIMEOUT=1m

# check_live_plan <агент> <id> <роль> <base>: CONTAINER_ARGS и RUN_WORDS живой пробы — без роли менеджера,
# запрос короткий, модель — probe_default_model, срок KIT_TIMEOUT только на время вызова.
check_live_plan() {
  local saved_prompt="$RUN_PROMPT" saved_to="$KIT_TIMEOUT" rc=0 model
  RUN_PROMPT="$CL_PROMPT"
  KIT_TIMEOUT="$CL_TIMEOUT"
  model=$(probe_default_model "$1")
  (run_plan "$1" "$2" "" "$4" "$model") >/dev/null || rc=$?
  if [ "$rc" -eq 0 ]; then run_plan "$1" "$2" "" "$4" "$model"; fi
  RUN_PROMPT="$saved_prompt"
  KIT_TIMEOUT="$saved_to"
  return "$rc"
}

# check_live_reason <агент> <файл-events|""> <egress.log> <rc> <метка-сторожа>: причина, по которой агент не ответил
# (одна строка; содержимое событий не печатается, только классификация по подстрокам; эвристика).
check_live_reason() {
  local agent="$1" ev="$2" eg="$3" rc="$4" wd="$5"
  if [ -e "$wd" ] || [ "$rc" = "124" ]; then printf 'срок вышел\n'; return 0; fi
  if [ -f "$eg" ] && [ -n "$(jq -R -r 'fromjson? | select(type == "object" and (.event == "deny" or .event == "would-deny")) | "d"' "$eg" 2>/dev/null | head -n 1)" ]; then
    printf 'адрес запрещён egress\n'
    return 0
  fi
  if [ -n "$ev" ] && [ -f "$ev" ] && LC_ALL=C grep -Eiq '401|unauthorized|unauthenticated|invalid[ _-]*(api|token|grant|credentials|key)|not logged in|please (log ?in|run /login)|login required' "$ev" 2>/dev/null; then
    printf 'вход отвергнут\n'
    return 0
  fi
  printf 'не ответил (код %s)\n' "$rc"
}

# check_live_agent <агент> <id>: одна проба агента с сохранённым входом; печатает «<агент>: отвечает|<причина>».
# Код 0 — ответил. Уборку (сторож, контейнер, сеть, stage) делает сама функция; при сигнале — trap вызывающего (check_live_trap).
check_live_agent() {
  local agent="$1" id="$2" dir stage sha base rc=0 wd logw cid evpath="" eglog res
  if ! login_have "$agent"; then printf '%s: нет входа\n' "$agent"; return 1; fi
  dir=$(kit_tmp_dir "live-$agent") || { printf '%s: не удалось создать временную папку\n' "$agent"; return 1; }
  stage="$dir/stage"
  eglog="$dir/egress.log"
  logw="$dir/watchdog.flag"
  mkdir -p "$stage/in" "$stage/out" "$dir/out"
  # одноразовый репозиторий с одним коммитом: база для kit-entry
  if ! {
    kit_git init -q "$dir/repo" &&
      printf 'live\n' >"$dir/repo/live.txt" &&
      kit_git -C "$dir/repo" add live.txt &&
      kit_git -C "$dir/repo" -c user.name=kit -c user.email=kit@kit.local -c commit.gpgsign=false commit -q -m live &&
      kit_git -C "$dir/repo" bundle create "$stage/in/base.bundle" HEAD &&
      sha=$(kit_git -C "$dir/repo" rev-parse HEAD)
  } >/dev/null 2>&1; then
    rm -rf "$dir"
    printf '%s: не ответил (не собран репозиторий пробы)\n' "$agent"
    return 1
  fi
  base="$sha"
  printf '%s\n' "$CL_PROMPT" >"$stage/in/task.md"
  kit_gen "$agent" || { rm -rf "$dir"; printf '%s: не ответил (склейка ролей не удалась)\n' "$agent"; return 1; }
  if ! check_live_plan "$agent" "$id" "" "$base" 2>/dev/null; then
    rm -rf "$dir"
    printf '%s: не ответил (план контейнера не собран)\n' "$agent"
    return 1
  fi
  RUN_STAGE="$stage"
  RUN_NETID=""
  RUN_CID=""
  if ! run_round_launch "$id" "$agent" "$stage" >/dev/null 2>&1; then
    run_round_abort
    rm -rf "$dir"
    printf '%s: не ответил (контейнер не запущен)\n' "$agent"
    return 1
  fi
  cid="$RUN_CID"
  run_watchdog_start $(($(run_secs "$CL_TIMEOUT") + 30)) "$cid" "$logw"
  docker start -a "$cid" >/dev/null 2>&1 &
  kit_wait_pid $!
  rc=$KIT_WAIT_RC
  run_watchdog_stop
  if run_fetch_file "$cid" /work/out/events.jsonl "$dir/out" 4194304; then evpath="$dir/out/events.jsonl"; fi
  docker rm -f "$cid" >/dev/null 2>&1 || true
  RUN_CID=""
  net_down "$id" "$eglog" >/dev/null 2>&1 || true
  RUN_NETID=""
  RUN_STAGE=""
  if [ "$rc" -eq 0 ] && [ ! -e "$logw" ] && [ -n "$evpath" ] && run_event_ok "$agent" "$evpath" && probe_answer_ok "$(probe_answer_from_events "$agent" "$evpath")"; then
    printf '%s: отвечает\n' "$agent"
    rm -rf "$dir"
    return 0
  fi
  res=$(check_live_reason "$agent" "$evpath" "$eglog" "$rc" "$logw")
  rm -rf "$dir"
  printf '%s: %s\n' "$agent" "$res"
  return 1
}

# check_live_cleanup: уборка при сигнале и выходе (контейнер, сеть, сторож проб).
check_live_cleanup() {
  local rc=$?
  trap - EXIT INT TERM HUP
  run_watchdog_stop
  if [ -n "${RUN_CID:-}" ]; then docker rm -f "$RUN_CID" >/dev/null 2>&1 || true; fi
  if [ -n "${RUN_NETID:-}" ]; then net_down "$RUN_NETID" "" >/dev/null 2>&1 || true; fi
  if [ -n "${RUN_STAGE:-}" ]; then rm -rf "$(dirname "$RUN_STAGE")"; fi
  exit "$rc"
}

# check_live [агент]: проба всех агентов с входом (или одного). Агенты без входа при пустом агенте пропускаются;
# с --agent X без входа — код 1. Код 0 — проверен хотя бы один и все ответили.
check_live() {
  local only="$1" a n=0 bad=0 base_id i=0
  run_require_enforce
  command -v docker >/dev/null 2>&1 || die "docker не найден"
  command -v jq >/dev/null 2>&1 || die "jq не найден"
  unset KIT_EGRESS_ROUND_MB
  base_id=$(kit_run_id)
  for a in $KIT_AGENTS; do
    if [ -n "$only" ] && [ "$a" != "$only" ]; then continue; fi
    i=$((i + 1))
    if ! login_have "$a"; then
      if [ -n "$only" ]; then printf '%s: нет входа\n' "$a"; bad=$((bad + 1)); n=$((n + 1)); else printf '%s: нет входа (пропущен)\n' "$a"; fi
      continue
    fi
    docker image inspect "$(container_image run "$a")" >/dev/null 2>&1 || { printf '%s: не ответил (нет образа %s: ./run.sh build)\n' "$a" "$(container_image run "$a")"; bad=$((bad + 1)); n=$((n + 1)); continue; }
    n=$((n + 1))
    trap check_live_cleanup EXIT
    trap 'kit_on_signal 130' INT
    trap 'kit_on_signal 143' TERM
    trap 'kit_on_signal 129' HUP
    check_live_agent "$a" "${base_id}l$i" || bad=$((bad + 1))
    trap - EXIT INT TERM HUP
  done
  if [ "$n" -eq 0 ]; then
    printf 'нет агента с сохранённым входом: ./run.sh login <агент>\n'
    return 1
  fi
  [ "$bad" -eq 0 ]
}
