#!/usr/bin/env bash
# Общие функции kit. Совместимо с bash 3.2 (macOS) и bash 5: без declare -A, mapfile, ${v,,}, source для kit.env; ${имя} перед не-ASCII символом.

die() {
  printf 'ОШИБКА: %s\n' "$*" >&2
  exit 1
}

info() {
  printf '%s\n' "$*"
}

# kit_git: git на хосте для вызовов вне приёма и доставки: без помощников паролей хоста (GIT_ASKPASS, SSH_ASKPASS)
# и без запроса пароля в терминале.
kit_git() {
  env -u GIT_ASKPASS -u SSH_ASKPASS -u SSL_CERT_DIR GIT_TERMINAL_PROMPT=0 git "$@"
}

# kit_env_parse <файл>: строгий разборщик. Строка вида KEY=VALUE, где KEY — ^[A-Z][A-Z0-9_]*$,
# значение берётся буквально (без кавычек, подстановок и исполнения). Пустые строки и строки с # пропускаются.
# Печатает KEY=VALUE по строке; на любую иную строку — сообщение в stderr и код 1.
kit_env_parse() {
  local file="$1" line key n=0
  [ -r "$file" ] || { printf 'kit.env не читается: %s\n' "$file" >&2; return 1; }
  while IFS= read -r line || [ -n "$line" ]; do
    n=$((n + 1))
    case "$line" in
      '' | '#'*) continue ;;
    esac
    case "$line" in
      [A-Z]*=*) ;;
      *) printf 'kit.env:%s: недопустимая строка\n' "$n" >&2; return 1 ;;
    esac
    key=${line%%=*}
    case "$key" in
      *[!A-Z0-9_]*) printf 'kit.env:%s: недопустимое имя ключа\n' "$n" >&2; return 1 ;;
    esac
    printf '%s\n' "$line"
  done <"$file"
}

# Явный список ключей kit.env, которые kit_env_load кладёт в переменные оболочки. Ключ вне списка: с префиксом KIT_
# (в т. ч. внутренние KIT_ROOT, KIT_UID, KIT_AGENTS, KIT_IMAGE_TARGETS, KIT_REQUIRED_KEYS, KIT_COPY_OUT_MAX) —
# ошибка загрузки; без префикса (PATH, IFS, BASH_ENV и т. п.) — пропускается.
KIT_LOAD_KEYS="KIT_TIMEOUT KIT_TASK_TIMEOUT KIT_PIDS KIT_MEM KIT_CPUS KIT_RUNS_KEEP_DAYS KIT_FAILED_KEEP_DAYS KIT_MAX_FILE_KB KIT_MAX_BRANCH_MB KIT_MAX_OBJECTS KIT_MAX_COMMITS KIT_MAX_DIFF_ENTRIES KIT_EGRESS_MODE KIT_EGRESS_MAX_UP_MB KIT_EGRESS_MAX_UP_MB_AGY KIT_EGRESS_MAX_UP_MB_OPENCODE KIT_TRY_ROUNDS KIT_GIT_AUTHOR KIT_ROLES_DIR KIT_PROGRESS_EVERY KIT_ROLE_LINE KIT_MODEL_GUARD_EVERY KIT_GATEWAY BASE_IMAGE NODE_VERSION NODE_SHA256_ARM64 NODE_SHA256_AMD64 GITLEAKS_VERSION GITLEAKS_SHA256_ARM64 GITLEAKS_SHA256_AMD64 AGY_BUILD_ID AGY_INSTALLER_SHA256 AGY_TGZ_SHA256_ARM64 AGY_TGZ_SHA256_AMD64 AGY_BIN_SHA256_ARM64 AGY_BIN_SHA256_AMD64 OPENCODE_VERSION NPM_MIN_AGE_DAYS NPM_BEFORE AGY_MODEL AGY_PROBE_MODEL OPENCODE_MODEL AGY_MODELS OPENCODE_MODELS AGY_MODEL_ANALYST AGY_MODEL_AUDITOR AGY_MODEL_IMPLEMENTER AGY_MODEL_VERIFIER OPENCODE_MODEL_ANALYST OPENCODE_MODEL_AUDITOR OPENCODE_MODEL_IMPLEMENTER OPENCODE_MODEL_VERIFIER AGY_EXEC_POLICY LITELLM_IMAGE LITELLM_PORT LITELLM_CONFIG KIT_PROXY_UPSTREAM KIT_PROXY_NO_PROXY"

_kit_load_key_ok() { # <KEY>: ключ из KIT_LOAD_KEYS
  local k
  for k in $KIT_LOAD_KEYS; do
    [ "$k" = "$1" ] && return 0
  done
  return 1
}

# kit_env_load <файл>: разбирает файл и кладёт значения ключей из KIT_LOAD_KEYS в одноимённые переменные оболочки
# (printf -v, без eval). Ключ KIT_* вне списка — ошибка (ничего не выставляется); прочие чужие ключи пропускаются.
kit_env_load() {
  local file="$1" line key val parsed
  parsed=$(kit_env_parse "$file") || return 1
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    key=${line%%=*}
    case "$key" in
      KIT_*) _kit_load_key_ok "$key" || { printf 'kit.env: ключ %s не разрешён\n' "$key" >&2; return 1; } ;;
    esac
  done <<EOF2
$parsed
EOF2
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    key=${line%%=*}
    _kit_load_key_ok "$key" || continue
    val=${line#*=}
    if [ "$key" = "KIT_ROLES_DIR" ] && [ -z "$val" ] && [ -n "${KIT_ROLES_DIR:-}" ]; then
      continue
    fi
    printf -v "$key" '%s' "$val"
  done <<EOF2
$parsed
EOF2
}

# _kit_upper_into <выход> <строка>: ASCII-строку (только A-Za-z0-9_, перечень знаков явный, без диапазонов: они зависят от
# локали) переводит в верхний регистр встроенными средствами bash (без форков) и кладёт в переменную <выход>.
# Код 1 и ничего не выставляется, если в строке есть иной знак: вызывающий идёт прежним путём через tr.
_kit_upper_into() {
  local _kmu_s="$2"
  case "$_kmu_s" in
    *[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_]*) return 1 ;;
    *[abcdefghijklmnopqrstuvwxyz]*)
      _kmu_s=${_kmu_s//a/A}; _kmu_s=${_kmu_s//b/B}; _kmu_s=${_kmu_s//c/C}; _kmu_s=${_kmu_s//d/D}
      _kmu_s=${_kmu_s//e/E}; _kmu_s=${_kmu_s//f/F}; _kmu_s=${_kmu_s//g/G}; _kmu_s=${_kmu_s//h/H}
      _kmu_s=${_kmu_s//i/I}; _kmu_s=${_kmu_s//j/J}; _kmu_s=${_kmu_s//k/K}; _kmu_s=${_kmu_s//l/L}
      _kmu_s=${_kmu_s//m/M}; _kmu_s=${_kmu_s//n/N}; _kmu_s=${_kmu_s//o/O}; _kmu_s=${_kmu_s//p/P}
      _kmu_s=${_kmu_s//q/Q}; _kmu_s=${_kmu_s//r/R}; _kmu_s=${_kmu_s//s/S}; _kmu_s=${_kmu_s//t/T}
      _kmu_s=${_kmu_s//u/U}; _kmu_s=${_kmu_s//v/V}; _kmu_s=${_kmu_s//w/W}; _kmu_s=${_kmu_s//x/X}
      _kmu_s=${_kmu_s//y/Y}; _kmu_s=${_kmu_s//z/Z}
      ;;
  esac
  printf -v "$1" '%s' "$_kmu_s"
}

# _kit_model_var_into <выход> <агент> <суффикс>: то же, что <выход>=$(kit_model_var <агент> <суффикс>), без форков для ASCII-имён.
_kit_model_var_into() {
  local _kmu_a
  if _kit_upper_into _kmu_a "$2"; then
    printf -v "$1" '%s_%s' "$_kmu_a" "$3"
  else
    printf -v "$1" '%s' "$(printf '%s_%s' "$(printf '%s' "$2" | tr '[:lower:]' '[:upper:]')" "$3")"
  fi
}

# _kit_role_var_into <выход> <агент> <роль>: имя ключа роли без форков; код 1 (ничего не выставлено), если агент или роль не ASCII.
_kit_role_var_into() {
  local _kmu_x _kmu_y
  if _kit_upper_into _kmu_x "$2" && _kit_upper_into _kmu_y "$3"; then
    printf -v "$1" '%s_MODEL_%s' "$_kmu_x" "$_kmu_y"
  else
    return 1
  fi
}

# kit_model_var <агент> <суффикс>: имя ключа kit.env вида AGY_MODEL / AGY_MODELS (суффикс MODEL или MODELS).
kit_model_var() {
  local _kmu_a
  if _kit_upper_into _kmu_a "$1"; then
    printf '%s_%s' "$_kmu_a" "$2"
  else
    printf '%s_%s' "$(printf '%s' "$1" | tr '[:lower:]' '[:upper:]')" "$2"
  fi
}

# Роли помощников с собственной моделью (менеджер идёт по <АГЕНТ>_MODEL и --model).
# shellcheck disable=SC2034  # читают lib/agents.sh, lib/runner.sh и run.sh
KIT_MODEL_ROLES="analyst auditor implementer verifier"

# kit_role_model_var <агент> <роль>: имя ключа kit.env вида AGY_MODEL_ANALYST.
kit_role_model_var() {
  local _kmu_v
  if _kit_role_var_into _kmu_v "$1" "$2"; then
    printf '%s' "$_kmu_v"
  else
    printf '%s_MODEL_%s' "$(printf '%s' "$1" | tr '[:lower:]' '[:upper:]')" "$(printf '%s' "$2" | tr '[:lower:]' '[:upper:]')"
  fi
}

# _kit_model_name_ok <значение>: имя модели — 1..100 знаков из ^[A-Za-z0-9._:/-]{1,100}$. Значение целиком из явного ASCII-набора
# и не длиннее 100 — годно без grep; любое иное (перевод строки, не-ASCII, пробел, битые байты, длина) решает grep, как раньше.
_kit_model_name_ok() {
  case "$1" in
    '' | *[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._:/-]*) ;;
    *) [ "${#1}" -le 100 ] && return 0 ;;
  esac
  printf '%s' "$1" | LC_ALL=C grep -Eq '^[A-Za-z0-9._:/-]{1,100}$'
}

# _kit_role_problem_into <выход> <агент> <роль>: причина из kit_role_model_problem в переменную <выход> (пусто — проблем нет), без форков.
_kit_role_problem_into() {
  local _kmu_var _kmu_val _kmu_l
  printf -v "$1" '%s' ""
  _kit_role_var_into _kmu_var "$2" "$3" || _kmu_var=$(kit_role_model_var "$2" "$3")
  _kmu_val="${!_kmu_var:-}"
  if [ -z "$_kmu_val" ]; then
    printf -v "$1" '%s пуста: модель роли %s не задана (обязательна для каждой роли)' "$_kmu_var" "$3"
  elif ! _kit_model_name_ok "$_kmu_val" || [ "${_kmu_val#-}" != "$_kmu_val" ]; then
    printf -v "$1" '%s: недопустимые знаки в имени модели' "$_kmu_var"
  elif ! kit_model_allowed "$2" "$_kmu_val"; then
    _kit_model_var_into _kmu_l "$2" MODELS
    printf -v "$1" '%s не входит в %s' "$_kmu_var" "$_kmu_l"
  fi
}

# kit_role_model_problem <агент> <роль>: пусто, если ключ роли задан и входит в <АГЕНТ>_MODELS (значение берётся из
# загруженной kit.env); иначе причина одной строкой. Одинаково для всех агентов; у agy ключ роли читает kit_gen
# (файл helper-models для kit-helper), а не шапка.
kit_role_model_problem() {
  local _kmu_m
  _kit_role_problem_into _kmu_m "$1" "$2"
  printf '%s' "$_kmu_m"
}

# kit_model_allowed <агент> <модель>: код 0, если модель — слово списка <АГЕНТ>_MODELS (точное совпадение, без масок).
# Неизвестный агент, пустая модель, пустой или незаданный список — отказ (код 1).
kit_model_allowed() {
  local agent="$1" model="$2" var list m
  local -a words
  case " $KIT_AGENTS " in *" $agent "*) ;; *) return 1 ;; esac
  [ -n "$model" ] || return 1
  _kit_model_var_into var "$agent" MODELS
  list="${!var:-}"
  read -r -a words <<<"$list" || true
  for m in ${words[@]+"${words[@]}"}; do
    [ "$m" = "$model" ] && return 0
  done
  return 1
}

# kit_env_get <файл> <KEY>: значение одного ключа (код 1, если ключа нет).
kit_env_get() {
  local file="$1" want="$2" line parsed
  parsed=$(kit_env_parse "$file") || return 1
  while IFS= read -r line; do
    if [ "${line%%=*}" = "$want" ]; then
      printf '%s\n' "${line#*=}"
      return 0
    fi
  done <<EOF2
$parsed
EOF2
  return 1
}

# kit_env_pick <разобранный текст kit_env_parse> <KEY> <выход>: как kit_env_get, но по уже разобранному тексту (без форков и без
# повторного разбора): первая строка с ключом целиком выигрывает, значение (в т. ч. пустое) кладётся в <выход>, код 0;
# ключа нет — код 1, <выход> не меняется.
kit_env_pick() {
  local _kep_line
  while IFS= read -r _kep_line; do
    if [ "${_kep_line%%=*}" = "$2" ]; then
      printf -v "$3" '%s' "${_kep_line#*=}"
      return 0
    fi
  done <<EOF2
$1
EOF2
  return 1
}

# _kit_env_val_into <выход> <KEY> <1|0> <разобранный текст>: значение ключа из $KIT_ROOT/kit.env в <выход> (пусто, если ключа нет),
# как <выход>=$(kit_env_get "$KIT_ROOT/kit.env" KEY || true). При 1 — берёт из разобранного текста (kit_env_pick, без форков);
# при 0 (разбор не удался) — прежним путём через kit_env_get (его stderr сохраняется).
_kit_env_val_into() {
  if [ "$3" = 1 ]; then
    kit_env_pick "$4" "$2" "$1" || printf -v "$1" '%s' ""
  else
    printf -v "$1" '%s' "$(kit_env_get "$KIT_ROOT/kit.env" "$2" || true)"
  fi
}

# Ключи kit.env, которые уходят в docker build как --build-arg (NPM_MIN_AGE_DAYS и NPM_BEFORE не входят: в Dockerfile
# они не используются, возраст версий обеспечен при построении lock-файлов).
KIT_BUILD_KEYS="BASE_IMAGE NODE_VERSION NODE_SHA256_ARM64 NODE_SHA256_AMD64 GITLEAKS_VERSION GITLEAKS_SHA256_ARM64 GITLEAKS_SHA256_AMD64 AGY_BUILD_ID AGY_INSTALLER_SHA256 AGY_TGZ_SHA256_ARM64 AGY_TGZ_SHA256_AMD64 AGY_BIN_SHA256_ARM64 AGY_BIN_SHA256_AMD64 OPENCODE_VERSION"

# kit_env_build_args <файл>: печатает по строке KEY=VALUE для ключей из KIT_BUILD_KEYS (вызывающий добавляет --build-arg).
kit_env_build_args() {
  local file="$1" line key k parsed
  parsed=$(kit_env_parse "$file") || return 1
  while IFS= read -r line; do
    key=${line%%=*}
    for k in $KIT_BUILD_KEYS; do
      if [ "$k" = "$key" ]; then
        printf '%s\n' "$line"
      fi
    done
  done <<EOF2
$parsed
EOF2
}

# ---------------------------------------------------------------------------
# Общие значения
# ---------------------------------------------------------------------------
if [ -z "${KIT_ROOT:-}" ]; then
  KIT_ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
fi
# shellcheck disable=SC2034  # используются в run.sh и тестах
KIT_AGENTS="agy opencode"
# shellcheck disable=SC2034  # используется в run.sh и тестах
KIT_IMAGE_TARGETS="base agy opencode try egress"
KIT_UID=10001

# kit_state_dir: каталог состояния (входы, секреты, gen, runs, журналы) — KIT_STATE, по умолчанию ~/.agent-kit/state.
# Путь должен быть абсолютным.
kit_state_dir() {
  local d="${KIT_STATE:-${HOME:-}/.agent-kit/state}"
  case "$d" in
    /*) printf '%s\n' "$d" ;;
    *) printf 'KIT_STATE: нужен абсолютный путь (получено «%s»)\n' "$d" >&2; return 1 ;;
  esac
}
# Ключи kit.env, без которых kit не работает (проверяет check).
# shellcheck disable=SC2034  # используется в run.sh и тестах
KIT_REQUIRED_KEYS="KIT_TIMEOUT KIT_TASK_TIMEOUT KIT_PIDS KIT_MEM KIT_CPUS KIT_EGRESS_MODE KIT_EGRESS_MAX_UP_MB KIT_GIT_AUTHOR BASE_IMAGE AGY_BUILD_ID AGY_INSTALLER_SHA256 OPENCODE_VERSION NPM_MIN_AGE_DAYS NPM_BEFORE"

kit_load() {
  kit_env_load "$KIT_ROOT/kit.env" || die "kit.env не читается"
}

# kit_run_id: идентификатор прогона, только [a-z0-9].
kit_run_id() {
  printf 'r%s%s\n' "$(date +%s)" "$$"
}

# kit_tmp_dir: новая временная папка внутри .tmp/ проекта.
kit_tmp_dir() {
  mkdir -p "$KIT_ROOT/.tmp"
  mktemp -d "$KIT_ROOT/.tmp/${1:-tmp}.XXXXXX"
}

# file_mode <путь>: права восьмеричным числом без нуля впереди (переносимо: GNU и BSD stat).
file_mode() {
  stat -c '%a' "$1" 2>/dev/null || stat -f '%Lp' "$1"
}

# ver_ge <a> <b>: код 0, если версия a >= версии b (числа через точку, хвост нечисловой отбрасывается).
ver_ge() {
  local xa ya i n xn yn
  IFS=. read -r -a xa <<<"$1"
  IFS=. read -r -a ya <<<"$2"
  n=${#xa[@]}
  [ "${#ya[@]}" -gt "$n" ] && n=${#ya[@]}
  i=0
  while [ "$i" -lt "$n" ]; do
    xn=${xa[$i]:-0}
    yn=${ya[$i]:-0}
    xn=${xn%%[!0-9]*}
    yn=${yn%%[!0-9]*}
    xn=$((10#${xn:-0}))
    yn=$((10#${yn:-0}))
    [ "$xn" -gt "$yn" ] && return 0
    [ "$xn" -lt "$yn" ] && return 1
    i=$((i + 1))
  done
  return 0
}

# kit_copy_path: абсолютный физический путь этой копии kit (метка kit.copy на контейнерах и сетях).
kit_copy_path() {
  cd -P "$KIT_ROOT" 2>/dev/null && pwd
}

# kit_image_tag: метка образов этой копии. KIT_IMAGE_TAG, если задана (допустимая метка docker); иначе короткий хеш
# коммита копии при чистом дереве (`git status --porcelain` пуст); иначе (грязное дерево, не git-каталог) — wip.
kit_image_tag() {
  local root top st h
  if [ -n "${KIT_IMAGE_TAG:-}" ]; then
    case "$KIT_IMAGE_TAG" in
      [!A-Za-z0-9_]* | *[!A-Za-z0-9_.-]*) die "KIT_IMAGE_TAG: допустимы A-Z a-z 0-9 _ . - (не с точки или дефиса), получено «${KIT_IMAGE_TAG}»" ;;
    esac
    [ "${#KIT_IMAGE_TAG}" -le 128 ] || die "KIT_IMAGE_TAG: не длиннее 128 символов"
    printf '%s\n' "$KIT_IMAGE_TAG"
    return 0
  fi
  root=$(kit_copy_path) || { printf 'wip\n'; return 0; }
  top=$(kit_git -C "$root" rev-parse --show-toplevel 2>/dev/null) && top=$(cd -P "$top" 2>/dev/null && pwd) || top=""
  if [ "$top" != "$root" ]; then printf 'wip\n'; return 0; fi
  st=$(kit_git -C "$root" status --porcelain 2>/dev/null) || { printf 'wip\n'; return 0; }
  if [ -n "$st" ]; then printf 'wip\n'; return 0; fi
  h=$(kit_git -C "$root" rev-parse --short HEAD 2>/dev/null) || { printf 'wip\n'; return 0; }
  printf '%s\n' "$h"
}

# kit_image <цель>: kit-<цель>:<метка копии>. Подмена в тестах — переопределением функции после source.
kit_image() { printf 'kit-%s:%s\n' "$1" "$(kit_image_tag)"; }

# ---------------------------------------------------------------------------
# Единый шаблон `docker create` (решение п. 00): все контейнеры kit строятся одной функцией, пользовательских флагов нет.
# ---------------------------------------------------------------------------
# kit_id_ok <id>: идентификатор прогона — только [a-z0-9], непустой.
kit_id_ok() {
  case "$1" in '' | *[!a-z0-9]*) return 1 ;; esac
  return 0
}

# kit_egress_limit_key <агент>: имя ключа, задающего предел исходящего объёма на прогон:
# KIT_EGRESS_MAX_UP_MB_<АГЕНТ> (agy, opencode), если непустой; иначе общий KIT_EGRESS_MAX_UP_MB.
# Агент пуст или неизвестен — общий. Печатает имя ключа; не падает при `set -u` (хост — bash 3.2, без `^^`).
kit_egress_limit_key() {
  case "${1:-}" in
    agy) [ -n "${KIT_EGRESS_MAX_UP_MB_AGY:-}" ] && { printf 'KIT_EGRESS_MAX_UP_MB_AGY'; return; } ;;
    opencode) [ -n "${KIT_EGRESS_MAX_UP_MB_OPENCODE:-}" ] && { printf 'KIT_EGRESS_MAX_UP_MB_OPENCODE'; return; } ;;
  esac
  printf 'KIT_EGRESS_MAX_UP_MB'
}

# kit_egress_limit <агент>: предел исходящего объёма на прогон, МиБ. Берёт значение ключа из kit_egress_limit_key.
# Пусто и не число — 0 («без предела»). Печатает число; не падает (вызывается в $(…), в том числе при `set -u`).
kit_egress_limit() {
  local k v
  k=$(kit_egress_limit_key "${1:-}")
  case "$k" in
    KIT_EGRESS_MAX_UP_MB_AGY) v="${KIT_EGRESS_MAX_UP_MB_AGY:-}" ;;
    KIT_EGRESS_MAX_UP_MB_OPENCODE) v="${KIT_EGRESS_MAX_UP_MB_OPENCODE:-}" ;;
    *) v="${KIT_EGRESS_MAX_UP_MB:-}" ;;
  esac
  case "$v" in '' | *[!0-9]*) v=0 ;; esac
  printf '%s' "$v"
}

# kit_egress_limit_check: общий предел и пределы движков (agy, opencode) — пусты или только цифры не длиннее 6 знаков; иначе die с именем ключа.
kit_egress_limit_check() {
  local k v
  for k in KIT_EGRESS_MAX_UP_MB KIT_EGRESS_MAX_UP_MB_AGY KIT_EGRESS_MAX_UP_MB_OPENCODE; do
    v="${!k:-}"
    [ -z "$v" ] && continue
    case "$v" in *[!0-9]*) die "$k: только число до 6 знаков, получено: $v" ;; esac
    if [ "${#v}" -gt 6 ]; then die "$k: только число до 6 знаков, получено: $v"; fi
  done
}

# container_args <run|login|try|probe|egress|egress-test> <агент> <id> [enforce|log]: заполняет массив CONTAINER_ARGS флагами
# `docker create` (без образа и команды). Четвёртый аргумент — режим kit-egress (только egress*, по умолчанию enforce).
# Монтирования — у видов run и probe (probe — как run, но сеть none, без прокси; проверка доступа в `check`): четыре `--mount type=bind,src=<физический путь>,dst=<…>,readonly` (склеенные шапки
# state/gen/<агент>, rules, system/<агент>, skills → /kit/…); каталога roles в контейнере нет. Нужна загруженная kit.env.
container_args() {
  local kind="${1:-}" agent="${2:-}" id="${3:-}" mode="${4:-enforce}" proxy
  case "$kind" in run | login | try | probe | egress | egress-test) ;; *) die "container_args: run, login, try, probe, egress или egress-test" ;; esac
  case " $KIT_AGENTS " in *" $agent "*) ;; *) die "container_args: неизвестный агент: $agent" ;; esac
  kit_id_ok "$id" || die "container_args: недопустимый id прогона: $id"
  case "$mode" in enforce | log) ;; *) die "режим kit-egress: enforce или log, получено: $mode" ;; esac
  kit_egress_limit_check
  CONTAINER_ARGS=(
    --pull never --label "kit.run=$id" --label "kit.copy=$(kit_copy_path)" -u "$KIT_UID:$KIT_UID"
    --cap-drop ALL --security-opt no-new-privileges
  )
  proxy="http://kit-egress-$id:3128"
  case "$kind" in
    egress | egress-test)
      CONTAINER_ARGS+=(
        --name "kit-egress-$id" --network "kit-agents-$id" --read-only --pids-limit 128 --memory 256m
        -e "EGRESS_ALLOW=/etc/kit-egress/allow/$agent.txt" -e "EGRESS_MODE=$mode"
        -e "EGRESS_MAX_UP_MB=${KIT_EGRESS_ROUND_MB:-$(kit_egress_limit "$agent")}"
      )
      # только тесты (внешняя сеть internal, подставной сервер в частной сети): отключает проверку адреса имени
      if [ "$kind" = "egress-test" ]; then CONTAINER_ARGS+=(-e "EGRESS_TEST_ALLOW_PRIVATE=1"); fi ;;
    try)
      CONTAINER_ARGS+=(
        --init --name "kit-try-$id" --label "kit.agent=$agent" --network none
        --pids-limit "${KIT_PIDS:-512}" --memory "${KIT_MEM:-4g}" --cpus "${KIT_CPUS:-2}"
      ) ;;
    probe)
      CONTAINER_ARGS+=(
        --init --name "kit-probe-$id" --label "kit.agent=$agent" --network none
        --pids-limit "${KIT_PIDS:-512}" --memory "${KIT_MEM:-4g}" --cpus "${KIT_CPUS:-2}"
      )
      _container_mounts "$agent" ;;
    run | login)
      CONTAINER_ARGS+=(
        --init --name "kit-$kind-$id" --label "kit.agent=$agent" --network "kit-agents-$id"
        --pids-limit "${KIT_PIDS:-512}" --memory "${KIT_MEM:-4g}" --cpus "${KIT_CPUS:-2}"
        -e "HTTPS_PROXY=$proxy" -e "https_proxy=$proxy" -e "HTTP_PROXY=$proxy" -e "http_proxy=$proxy"
        -e "NO_PROXY=" -e "no_proxy="
      )
      if [ "$kind" = "login" ]; then CONTAINER_ARGS+=(-it); fi
      if [ "$kind" = "run" ]; then _container_mounts "$agent"; fi ;;
  esac
}

# _container_mounts <агент>: дописывает в CONTAINER_ARGS четыре монтирования readonly (общие у run и probe).
_container_mounts() {
  local agent="$1" root st
  root=$(cd -P "$KIT_ROOT" && pwd) || die "container_args: KIT_ROOT не открывается"
  st=$(cd -P "$(kit_state_dir)" && pwd) || die "container_args: KIT_STATE не открывается"
  CONTAINER_ARGS+=(
    --mount "type=bind,src=$st/gen/$agent,dst=/kit/gen/$agent,readonly"
    --mount "type=bind,src=$root/rules,dst=/kit/rules,readonly"
    --mount "type=bind,src=$root/system/$agent,dst=/kit/system/$agent,readonly"
    --mount "type=bind,src=$root/skills,dst=/kit/skills,readonly"
  )
}

# kit_mount_perms <агент>: монтируемые в контейнер пути читаются под uid 10001 при любых правах и umask хоста: `chmod -R go+rX`
# ровно на $KIT_ROOT/rules, $KIT_ROOT/system/<агент>, $KIT_ROOT/skills и $KIT_STATE/gen/<агент> (если есть). state целиком,
# state/secrets, state/login и system/<другой агент> не трогаются. Ошибка chmod — сообщение и код 1.
kit_mount_perms() {
  local agent="$1" p st
  case " $KIT_AGENTS " in *" $agent "*) ;; *) die "kit_mount_perms: неизвестный агент: $agent" ;; esac
  st=$(kit_state_dir) || return 1
  for p in "$KIT_ROOT/rules" "$KIT_ROOT/system/$agent" "$KIT_ROOT/skills" "$st/gen/$agent"; do
    [ -d "$p" ] || continue
    chmod -R go+rX "$p" || { printf 'не удалось открыть на чтение монтируемый путь %s (chmod -R go+rX)\n' "$p" >&2; return 1; }
  done
}

# container_image <вид> <агент>: образ контейнера вида (egress — kit-egress, try — kit-try, иначе образ агента; probe — образ агента).
# Подмена образа в тестах — только переопределением функции kit_image после source.
container_image() {
  case "$1" in
    egress | egress-test) kit_image egress ;;
    try) kit_image try ;;
    *) kit_image "$2" ;;
  esac
}

# container_check <вид> <агент> <id> [режим]: строит CONTAINER_ARGS и проверяет check_flags; нарушение — die.
container_check() {
  local msg
  container_args "$@"
  if ! msg=$(check_flags "$1" "${CONTAINER_ARGS[@]}"); then
    die "флаги контейнера ($1) запрещены: $(printf '%s' "$msg" | tr '\n' ';')"
  fi
}

# container_create <вид> <агент> <id> <режим|""> [слова команды...]: container_check, затем единственный в kit
# `docker create` (образ — container_image). Печатает идентификатор контейнера.
container_create() {
  local kind="$1" agent="$2" id="$3" mode="${4:-enforce}"
  shift 4
  case "$kind" in run | login | probe) kit_mount_perms "$agent" || die "права монтируемых путей не выставлены" ;; esac
  container_check "$kind" "$agent" "$id" "$mode"
  docker create "${CONTAINER_ARGS[@]}" "$(container_image "$kind" "$agent")" ${1+"$@"}
}

# ---------------------------------------------------------------------------
# Сеть на прогон: kit-agents-<id> (internal), kit-ext-<id>, kit-egress-<id>; метка kit.run=<id>
# ---------------------------------------------------------------------------
# net_up <id> <agent> <enforce|log> [ext-internal]: четвёртый аргумент (непустой) делает внешнюю сеть тоже
# internal — нужен только тестам, чтобы не выходить в интернет.
net_up() {
  local id="$1" agent="$2" mode="$3" extint="${4:-}" lbl cplbl i kind
  lbl="kit.run=$id"
  cplbl="kit.copy=$(kit_copy_path)"
  case "$mode" in enforce | log) ;; *) die "режим kit-egress: enforce или log, получено: $mode" ;; esac
  [ -f "$KIT_ROOT/docker/egress/allow/$agent.txt" ] || die "нет списка хостов для агента: $agent"
  NET_IN="kit-agents-$id"
  NET_EXT="kit-ext-$id"
  NET_PROXY="kit-egress-$id"
  kind=egress
  if [ -n "$extint" ]; then kind=egress-test; fi
  container_check "$kind" "$agent" "$id" "$mode"
  docker network create --internal --label "$lbl" --label "$cplbl" "$NET_IN" >/dev/null || return 1
  if [ -n "$extint" ]; then
    docker network create --internal --label "$lbl" --label "$cplbl" "$NET_EXT" >/dev/null || return 1
  else
    docker network create --label "$lbl" --label "$cplbl" "$NET_EXT" >/dev/null || return 1
  fi
  container_create "$kind" "$agent" "$id" "$mode" >/dev/null || return 1
  docker network connect "$NET_EXT" "$NET_PROXY" || return 1
  docker start "$NET_PROXY" >/dev/null || return 1
  i=0
  until docker logs "$NET_PROXY" 2>&1 | grep -q '"event": "listening"'; do
    i=$((i + 1))
    if [ "$i" -gt 30 ] || [ "$(docker inspect -f '{{.State.Running}}' "$NET_PROXY" 2>/dev/null)" != "true" ]; then
      printf 'kit-egress не запустился:\n' >&2
      docker logs "$NET_PROXY" 2>&1 | tail -n 5 >&2
      return 1
    fi
    sleep 1
  done
}

# net_down <id> [файл журнала]: останавливает kit-egress (итог «summary» попадает в журнал), сохраняет журнал,
# удаляет по метке kit.run=<id> все контейнеры и сети прогона.
net_down() {
  local id="$1" logfile="${2:-}" c n
  if docker inspect "kit-egress-$id" >/dev/null 2>&1; then
    docker stop -t 10 "kit-egress-$id" >/dev/null 2>&1 || true
    if [ -n "$logfile" ]; then
      docker logs "kit-egress-$id" >"$logfile" 2>&1 || true
    fi
  fi
  for c in $(docker ps -aq --filter "label=kit.run=$id"); do
    docker rm -f "$c" >/dev/null 2>&1 || true
  done
  for n in $(docker network ls -q --filter "label=kit.run=$id"); do
    docker network rm "$n" >/dev/null 2>&1 || true
  done
}

# ---------------------------------------------------------------------------
# Проверка флагов `docker create` — закрытый список. check_flags <вид> <флаги...>: по строке на нарушение в stdout,
# код 1 при нарушениях. Разбор строго попарный (`--флаг значение`); формы `--x=y`, слитные короткие флаги, неизвестные
# флаги и лишние слова — отказ. Каждый обязательный флаг — ровно один раз.
# ---------------------------------------------------------------------------
_CF_OUT=""
_CF_SEEN=" "

_cf_v() { _CF_OUT="$_CF_OUT$*"$'\n'; }

# _cf_mem_ok <значение --memory, уже по ^[1-9][0-9]{0,8}[bkmg]?$>: не меньше 6 МиБ (нижний предел kit; что именно докер отвергает ниже, не проверялось).
_cf_mem_ok() {
  local v="$1" n u b
  u=${v#"${v%?}"}
  case "$u" in
    b | k | m | g) n=${v%?} ;;
    *) n=$v u=b ;;
  esac
  case "$u" in b) b=$n ;; k) b=$((n * 1024)) ;; m) b=$((n * 1048576)) ;; g) b=$((n * 1073741824)) ;; esac
  [ "$b" -ge 6291456 ]
}

# _cf_once <ключ>: фиксирует ключ; повтор — нарушение (код 1).
_cf_once() {
  case "$_CF_SEEN" in
    *" $1 "*) _cf_v "повтор флага: $1"; return 1 ;;
  esac
  _CF_SEEN="$_CF_SEEN$1 "
}

_cf_seen() { case "$_CF_SEEN" in *" $1 "*) return 0 ;; esac; return 1; }

# _cf_need <ключ> <описание>: обязательный флаг должен был встретиться.
_cf_need() { _cf_seen "$1" || _cf_v "нет обязательного флага: $2"; }

# _cf_env <вид> <id> <NAME=значение> <агент из метки kit.agent>: -e только из списка имён вида и только с ожидаемым значением.
_cf_env() {
  local kind="$1" id="$2" v="$3" cagent="${4:-}" name val agent
  case "$v" in
    *=*) ;;
    *) _cf_v "-e без значения (NAME=значение обязательно): $v"; return 0 ;;
  esac
  name=${v%%=*}
  val=${v#*=}
  case "$kind:$name" in
    run:HTTPS_PROXY | run:https_proxy | run:HTTP_PROXY | run:http_proxy | login:HTTPS_PROXY | login:https_proxy | login:HTTP_PROXY | login:http_proxy)
      if [ "$val" != "http://kit-egress-$id:3128" ]; then _cf_v "-e $name: значение не http://kit-egress-<id>:3128"; return 0; fi ;;
    run:NO_PROXY | run:no_proxy | login:NO_PROXY | login:no_proxy)
      if [ -n "$val" ]; then _cf_v "-e $name: значение должно быть пустым"; return 0; fi ;;
    egress:EGRESS_ALLOW | egress-test:EGRESS_ALLOW)
      agent=${val#/etc/kit-egress/allow/}
      agent=${agent%.txt}
      case "$val" in /etc/kit-egress/allow/*.txt) ;; *) _cf_v "-e EGRESS_ALLOW: путь вне /etc/kit-egress/allow/"; return 0 ;; esac
      case " $KIT_AGENTS " in *" $agent "*) ;; *) _cf_v "-e EGRESS_ALLOW: неизвестный агент в пути"; return 0 ;; esac ;;
    egress:EGRESS_MODE | egress-test:EGRESS_MODE)
      case "$val" in enforce | log) ;; *) _cf_v "-e EGRESS_MODE: enforce или log"; return 0 ;; esac ;;
    egress:EGRESS_MAX_UP_MB | egress-test:EGRESS_MAX_UP_MB)
      case "$val" in '' | *[!0-9]*) _cf_v "-e EGRESS_MAX_UP_MB: только число"; return 0 ;; esac
      if [ "${#val}" -gt 6 ]; then _cf_v "-e EGRESS_MAX_UP_MB: слишком длинное число"; return 0; fi ;;
    egress-test:EGRESS_TEST_ALLOW_PRIVATE)
      if [ "$val" != "1" ]; then _cf_v "-e EGRESS_TEST_ALLOW_PRIVATE: только значение 1"; return 0; fi ;;
    *) _cf_v "-e $name: имя вне списка вида $kind"; return 0 ;;
  esac
  _cf_once "env:$name" || true
}

# _cf_mount <вид> <значение --mount> <агент из метки kit.agent>: только `type=bind,src=<абс.путь>,dst=<…>,readonly`; src
# после `cd -P` совпадает с записанным (ни `..`, ни ссылок, ни `//`). Закрытый список из четырёх пар (src → dst):
# state/gen/<агент> → /kit/gen/<агент>, rules → /kit/rules, system/<агент> → /kit/system/<агент>, skills → /kit/skills;
# подпуть gen и system — строго /<агент> из метки, подпутей у rules и skills нет, `/kit/roles` не монтируется, повтор dst —
# отказ. Монтирования допустимы только у видов run и probe (обязательность всех четырёх — в check_flags).
_cf_mount() {
  local st kind="$1" v="$2" agent="${3:-}" commas f1 f2 f3 f4 src dst phys root top want wdst ok=0
  if [ "$kind" != "run" ] && [ "$kind" != "probe" ]; then _cf_v "--mount: монтирования не допускаются для вида $kind"; return 0; fi
  case "$v" in
    *$'\n'* | *$'\r'*) _cf_v "--mount: перевод строки в значении"; return 0 ;;
  esac
  commas=${v//[!,]/}
  if [ "${#commas}" -ne 3 ]; then _cf_v "--mount: нужно ровно type=bind,src=…,dst=…,readonly"; return 0; fi
  IFS=, read -r f1 f2 f3 f4 <<<"$v"
  if [ "$f1" != "type=bind" ] || [ "$f4" != "readonly" ]; then _cf_v "--mount: нужно ровно type=bind,src=…,dst=…,readonly"; return 0; fi
  case "$f2:$f3" in src=*:dst=*) ;; *) _cf_v "--mount: порядок полей type,src,dst,readonly"; return 0 ;; esac
  src=${f2#src=}
  dst=${f3#dst=}
  case "$src" in
    /*) ;;
    *) _cf_v "--mount: src не абсолютный путь"; return 0 ;;
  esac
  case "$src$dst" in *:*) _cf_v "--mount: «:» в пути"; return 0 ;; esac
  if [ -L "$src" ]; then _cf_v "--mount: src — символьная ссылка"; return 0; fi
  if [ -d "$src" ]; then
    phys=$(cd -P "$src" 2>/dev/null && pwd) || phys=""
  elif [ -f "$src" ]; then
    phys=$(cd -P "$(dirname "$src")" 2>/dev/null && pwd) || phys=""
    phys="${phys%/}/$(basename "$src")"
  else
    _cf_v "--mount: src не существует"
    return 0
  fi
  if [ "$phys" != "$src" ]; then _cf_v "--mount: src не совпадает с физическим путём (.., ссылка или //)"; return 0; fi
  root=$(cd -P "$KIT_ROOT" 2>/dev/null && pwd) || root=""
  st=$(kit_state_dir 2>/dev/null) && st=$(cd -P "$st" 2>/dev/null && pwd) || st=""
  case " $KIT_AGENTS " in
    *" $agent "*)
      for top in state/gen rules system skills; do
        case "$top" in
          state/gen) want="$st/gen/$agent"; wdst="/kit/gen/$agent" ;;
          system) want="$root/$top/$agent"; wdst="/kit/$top/$agent" ;;
          *) want="$root/$top"; wdst="/kit/$top" ;;
        esac
        if [ "$src" = "$want" ] && [ "$dst" = "$wdst" ]; then ok=1; fi
      done ;;
  esac
  if [ "$ok" -ne 1 ]; then _cf_v "--mount: src или dst вне списка kit (state/gen/<агент>, rules, system/<агент>, skills)"; return 0; fi
  case "$_CF_SEEN" in
    *" mnt:$dst "*) _cf_v "--mount: повтор dst $dst"; return 0 ;;
  esac
  _CF_SEEN="$_CF_SEEN""mnt:$dst "
}

check_flags() {
  local kind="${1:-}" id="" agent="" prev="" a v n i
  case "$kind" in
    run | login | try | probe | egress | egress-test) shift ;;
    *) printf 'check_flags: неизвестный вид «%s»\n' "$kind"; return 1 ;;
  esac
  _CF_OUT=""
  _CF_SEEN=" "
  # проход 1: id и агент из меток (остальное проверит проход 2)
  for a in "$@"; do
    if [ "$prev" = "--label" ]; then
      case "$a" in
        kit.run=*) [ -n "$id" ] || id=${a#kit.run=} ;;
        kit.agent=*) [ -n "$agent" ] || agent=${a#kit.agent=} ;;
      esac
    fi
    prev=$a
  done
  kit_id_ok "$id" || { _cf_v "нет допустимой метки --label kit.run=<id> ([a-z0-9])"; id="?"; }
  while [ $# -gt 0 ]; do
    a=$1
    shift
    case "$a" in
      --init)
        case "$kind" in run | login | try | probe) _cf_once "--init" || true ;; *) _cf_v "флаг --init допустим только у run, login, try и probe" ;; esac ;;
      -it)
        if [ "$kind" != "login" ]; then _cf_v "флаг -it допустим только у входа (login)"; else _cf_once "-it" || true; fi ;;
      --read-only)
        case "$kind" in egress | egress-test) _cf_once "--read-only" || true ;; *) _cf_v "флаг --read-only допустим только у kit-egress" ;; esac ;;
      --name | --pull | -u | --cap-drop | --security-opt | --pids-limit | --memory | --cpus | --network | --label | -e | --mount)
        if [ $# -eq 0 ]; then _cf_v "флаг $a без значения"; continue; fi
        v=$1
        shift
        case "$v" in *$'\n'* | *$'\r'*) _cf_v "перевод строки в значении $a"; continue ;; esac
        case "$a" in
          --name)
            case "$kind" in egress | egress-test) n="kit-egress-$id" ;; *) n="kit-$kind-$id" ;; esac
            if [ "$v" = "$n" ]; then _cf_once "--name" || true; else _cf_v "--name: ожидалось $n"; fi ;;
          --pull)
            if [ "$v" = "never" ]; then _cf_once "--pull" || true; else _cf_v "--pull: только never"; fi ;;
          -u)
            if [ "$v" = "$KIT_UID:$KIT_UID" ]; then _cf_once "-u" || true; else _cf_v "-u: только $KIT_UID:$KIT_UID (получено «${v}»)"; fi ;;
          --cap-drop)
            if [ "$v" = "ALL" ]; then _cf_once "--cap-drop" || true; else _cf_v "--cap-drop: только ALL"; fi ;;
          --security-opt)
            if [ "$v" = "no-new-privileges" ]; then _cf_once "--security-opt" || true; else _cf_v "--security-opt: допустимо только no-new-privileges (получено «${v}»)"; fi ;;
          --pids-limit)
            if [[ "$v" =~ ^[1-9][0-9]{0,5}$ ]]; then _cf_once "--pids-limit" || true; else _cf_v "--pids-limit: недопустимое значение «${v}»"; fi ;;
          --memory)
            if [[ "$v" =~ ^[1-9][0-9]{0,8}[bkmg]?$ ]] && _cf_mem_ok "$v"; then _cf_once "--memory" || true; else _cf_v "--memory: недопустимое значение «${v}»"; fi ;;
          --cpus)
            case "$kind" in
              egress | egress-test) _cf_v "--cpus: не допускается у kit-egress" ;;
              *) if [[ "$v" =~ ^([1-9][0-9]?(\.[0-9]{1,2})?|0\.[0-9]{1,2})$ ]]; then _cf_once "--cpus" || true; else _cf_v "--cpus: недопустимое значение «${v}»"; fi ;;
            esac ;;
          --network)
            case "$kind" in
              try | probe) n="none" ;;
              *) n="kit-agents-$id" ;;
            esac
            if [ "$v" = "$n" ]; then _cf_once "--network" || true; else _cf_v "--network: ожидалось $n (получено «${v}»)"; fi ;;
          --label)
            case "$v" in
              "kit.run=$id") _cf_once "label:kit.run" || true ;;
              "kit.copy=$(kit_copy_path)") _cf_once "label:kit.copy" || true ;;
              "kit.agent=$agent")
                case "$kind" in
                  egress | egress-test) _cf_v "--label kit.agent не допускается у kit-egress" ;;
                  *)
                    case " $KIT_AGENTS " in
                      *" $agent "*) _cf_once "label:kit.agent" || true ;;
                      *) _cf_v "--label kit.agent: неизвестный агент" ;;
                    esac ;;
                esac ;;
              *) _cf_v "--label: допустимо только kit.run=<id>, kit.copy=<путь копии> и kit.agent=<агент> (получено «${v}»)" ;;
            esac ;;
          -e) _cf_env "$kind" "$id" "$v" "$agent" ;;
          --mount) _cf_mount "$kind" "$v" "$agent" ;;
        esac ;;
      *) _cf_v "флаг или слово вне закрытого списка: $a" ;;
    esac
  done
  _cf_need "--name" "--name"
  _cf_need "--pull" "--pull never"
  _cf_need "-u" "-u $KIT_UID:$KIT_UID"
  _cf_need "--cap-drop" "--cap-drop ALL"
  _cf_need "--security-opt" "--security-opt no-new-privileges"
  _cf_need "--pids-limit" "--pids-limit"
  _cf_need "--memory" "--memory"
  _cf_need "--network" "--network"
  _cf_need "label:kit.run" "--label kit.run=<id>"
  _cf_need "label:kit.copy" "--label kit.copy=<путь копии>"
  case "$kind" in
    egress | egress-test)
      _cf_need "--read-only" "--read-only"
      for i in EGRESS_ALLOW EGRESS_MODE EGRESS_MAX_UP_MB; do _cf_need "env:$i" "-e $i"; done
      if [ "$kind" = "egress-test" ]; then _cf_need "env:EGRESS_TEST_ALLOW_PRIVATE" "-e EGRESS_TEST_ALLOW_PRIVATE=1"; fi ;;
    run | login | try | probe)
      _cf_need "--cpus" "--cpus"
      _cf_need "--init" "--init"
      _cf_need "label:kit.agent" "--label kit.agent=<агент>"
      if [ "$kind" = "login" ]; then _cf_need "-it" "-it"; fi
      if [ "$kind" = "run" ] || [ "$kind" = "probe" ]; then
        _cf_need "mnt:/kit/gen/$agent" "--mount state/gen/<агент> → /kit/gen/<агент>"
        _cf_need "mnt:/kit/rules" "--mount rules → /kit/rules"
        _cf_need "mnt:/kit/system/$agent" "--mount system/<агент> → /kit/system/<агент>"
        _cf_need "mnt:/kit/skills" "--mount skills → /kit/skills"
      fi
      if [ "$kind" = "run" ] || [ "$kind" = "login" ]; then
        for i in HTTPS_PROXY https_proxy HTTP_PROXY http_proxy NO_PROXY no_proxy; do _cf_need "env:$i" "-e $i"; done
      fi ;;
  esac
  if [ -n "$_CF_OUT" ]; then
    printf '%s' "$_CF_OUT"
    return 1
  fi
  return 0
}

# ---------------------------------------------------------------------------
# Копирование (без монтирований на запись)
# ---------------------------------------------------------------------------
# copy_in <контейнер> <каталог-на-хосте> <каталог-в-контейнере> <имена...>: tar-поток с uid:gid 10001.
copy_in() {
  local cid="$1" src="$2" dst="$3"
  shift 3
  COPYFILE_DISABLE=1 tar --no-xattrs --owner="$KIT_UID" --group="$KIT_UID" --numeric-owner -C "$src" -cf - "$@" |
    docker cp - "$cid:$dst/"
}

# tar_validate <файл.tar>: только обычные файлы и каталоги, без абсолютных путей, «..», ссылок.
# Печатает причину и возвращает 1, иначе 0.
tar_validate() {
  local f="$1" types names nt nn line
  types=$(tar -tvf "$f" 2>/dev/null | cut -c1) || { printf 'архив не читается\n'; return 1; }
  names=$(tar -tf "$f" 2>/dev/null) || { printf 'архив не читается\n'; return 1; }
  nt=$(printf '%s\n' "$types" | grep -c . || true)
  nn=$(printf '%s\n' "$names" | grep -c . || true)
  if [ "$nt" != "$nn" ]; then printf 'архив: имена с переводом строки или непонятный состав\n'; return 1; fi
  while IFS= read -r line; do
    case "$line" in
      - | d) ;;
      *) printf 'архив: недопустимый тип записи (%s): только файлы и каталоги\n' "$line"; return 1 ;;
    esac
  done <<EOF2
$types
EOF2
  while IFS= read -r line; do
    case "$line" in
      /* | ../* | */../* | */.. | ..) printf 'архив: недопустимый путь: абсолютный или с «..»\n'; return 1 ;;
    esac
  done <<EOF2
$names
EOF2
  return 0
}

# tar_extract_safe <файл.tar> <новая-пустая-папка>: проверка, затем распаковка без uid:gid и прав из архива.
tar_extract_safe() {
  local f="$1" dest="$2" msg
  [ -d "$dest" ] || { printf 'папка назначения не существует\n' >&2; return 1; }
  if [ -n "$(ls -A "$dest")" ]; then printf 'папка назначения не пуста\n' >&2; return 1; fi
  if ! msg=$(tar_validate "$f"); then printf '%s\n' "$msg" >&2; return 1; fi
  tar -x --no-same-owner --no-same-permissions -C "$dest" -f "$f" || return 1
  chmod -R go-rwx "$dest"
}

# Предел размера архива copy_out, байт (по умолчанию 16 МиБ; run.sh задаёт свой на каждый файл). Поток обрезается на лимит+1 байт ещё до записи на диск.
KIT_COPY_OUT_MAX=16777216

# copy_out <контейнер> <путь-в-контейнере> <новая-папка>: папку создаёт сама (если она уже есть — отказ);
# размер архива проверяется здесь, а не в tar_validate.
copy_out() {
  local cid="$1" path="$2" dest="$3" tarf rcf rc
  tarf="$dest.tar"
  rcf="$dest.rc"
  if ! mkdir "$dest" 2>/dev/null; then
    printf 'папка назначения уже существует или не создаётся: %s\n' "$dest" >&2
    return 1
  fi
  chmod 700 "$dest"
  rm -f "$rcf"
  { docker cp "$cid:$path" - 2>/dev/null || printf '%s' "$?" >"$rcf"; } | head -c $((KIT_COPY_OUT_MAX + 1)) >"$tarf"
  if [ "$(wc -c <"$tarf" | tr -d ' ')" -gt "$KIT_COPY_OUT_MAX" ]; then
    rm -f "$tarf" "$rcf"
    printf 'архив больше %s МиБ\n' $((KIT_COPY_OUT_MAX / 1048576)) >&2
    return 1
  fi
  if [ -e "$rcf" ]; then
    rm -f "$tarf" "$rcf"
    printf 'в контейнере нет: %s\n' "$path" >&2
    return 1
  fi
  tar_extract_safe "$tarf" "$dest" && rc=0 || rc=$?
  rm -f "$tarf"
  return "$rc"
}

# ---------------------------------------------------------------------------
# Файлы входа и секреты в state/
# ---------------------------------------------------------------------------
state_init() {
  local st
  st=$(kit_state_dir) || return 1
  umask 077
  mkdir -p "$st"
  chmod 700 "$st"
}

# state_migrate: одноразовый переезд прежнего $KIT_ROOT/state в каталог состояния (KIT_STATE). Каталога состояния нет,
# старый есть — mv с сообщением; оба есть — ошибка (die), ничего не трогается; старого нет — ничего.
state_migrate() {
  local st old pst pold
  st=$(kit_state_dir) || return 1
  old="$KIT_ROOT/state"
  [ -d "$old" ] || return 0
  if [ -d "$st" ]; then
    pst=$(cd -P "$st" && pwd)
    pold=$(cd -P "$old" && pwd)
    [ "$pst" != "$pold" ] || return 0
    die "есть и прежний каталог состояния $old, и новый $st: ничего не тронуто. Выберите один: перенесите нужное из $old в $st вручную и удалите $old, либо уберите $st"
  fi
  umask 077
  mkdir -p "$(dirname "$st")" || die "не создан каталог $(dirname "$st")"
  mv "$old" "$st" || die "не удалось перенести $old в $st"
  info "состояние перенесено: $old -> $st (один раз; входы и секреты теперь в $st)"
}

# login_validate <агент> <файл>: agy — JSON и размер ≤ 16 КиБ (содержимое не печатается); остальные — непусто.
login_validate() {
  local agent="$1" f="$2" size
  [ -f "$f" ] || { printf 'файла входа нет\n'; return 1; }
  size=$(wc -c <"$f" | tr -d ' ')
  [ "$size" -gt 0 ] || { printf 'файл входа пуст\n'; return 1; }
  if [ "$agent" = "agy" ]; then
    [ "$size" -le 16384 ] || { printf 'файл входа больше 16 КиБ\n'; return 1; }
    command -v jq >/dev/null 2>&1 || { printf 'на хосте нет jq (нужен для проверки файла входа)\n'; return 1; }
    jq -e . <"$f" >/dev/null 2>&1 || { printf 'файл входа не JSON\n'; return 1; }
  fi
  return 0
}

# login_save <агент> <файл> <имя-в-state>: проверка, затем mv в state/login/<агент>/<имя>; иначе старый файл не трогается.
login_save() {
  local agent="$1" f="$2" name="$3" msg dir
  if ! msg=$(login_validate "$agent" "$f"); then
    printf 'вход не сохранён: %s; прежний файл не изменён\n' "$msg" >&2
    return 1
  fi
  dir="$(kit_state_dir)/login/$agent"
  umask 077
  mkdir -p "$dir"
  chmod 700 "$(kit_state_dir)/login" "$dir"
  chmod 600 "$f"
  mv -f "$f" "$dir/$name"
}

# secret_name_ok <имя>: [a-z0-9._-], не начинается с точки, без «..».
secret_name_ok() {
  case "$1" in
    '' | .* | *..* | *[!a-z0-9._-]*) return 1 ;;
  esac
  return 0
}

# secret_set <имя>: значение со stdin (без эха на терминале), state/secrets/<имя> 0600.
secret_set() {
  local name="$1" val extra="" dir
  secret_name_ok "$name" || die "имя секрета: только a-z 0-9 . _ - (без точки в начале и без ..)"
  umask 077
  state_init
  dir="$(kit_state_dir)/secrets"
  mkdir -p "$dir"
  chmod 700 "$dir"
  if [ -t 0 ]; then
    printf 'Значение секрета %s (ввод не отображается): ' "$name" >&2
    IFS= read -rs val || true
    printf '\n' >&2
  else
    IFS= read -r val || true
    if IFS= read -r extra || [ -n "$extra" ]; then
      die "значение многострочное: ожидается одна строка; секрет не записан"
    fi
  fi
  [ -n "$val" ] || die "значение пусто, секрет не записан"
  printf '%s\n' "$val" >"$dir/$name.new"
  chmod 600 "$dir/$name.new"
  mv -f "$dir/$name.new" "$dir/$name"
  info "записан $(kit_state_dir)/secrets/$name (права 600)"
}

# ---------------------------------------------------------------------------
# Проверки check (каждая печатает нарушения по строке и возвращает 1, если они есть)
# ---------------------------------------------------------------------------
# check_state <корень>: state/ 0700, вне git, ни одного отслеживаемого файла, файлы входа и секретов 0600.
check_state() {
  local root="$1" bad=0 mode n f st phys rel
  st=$(kit_state_dir) || return 1
  if [ ! -d "$st" ]; then
    printf 'нет каталога состояния %s (KIT_STATE)\n' "$st"
    return 1
  fi
  mode=$(file_mode "$st")
  if [ "$mode" != "700" ]; then printf 'каталог состояния %s имеет права %s, нужны 700\n' "$st" "$mode"; bad=1; fi
  # «вне git» проверяется, только если каталог состояния лежит внутри копии kit
  phys=$(cd -P "$st" 2>/dev/null && pwd) || phys="$st"
  root=$(cd -P "$root" 2>/dev/null && pwd) || root="$1"
  case "$phys/" in
    "$root"/*)
      rel=${phys#"$root"/}
      if ! kit_git -C "$root" rev-parse --git-dir >/dev/null 2>&1; then
        printf 'каталог проекта не является git-репозиторием\n'
        return 1
      fi
      if ! kit_git -C "$root" check-ignore -q "$rel/probe" 2>/dev/null; then
        printf '%s/ не в .gitignore\n' "$rel"
        bad=1
      fi
      n=$(kit_git -C "$root" ls-files -- "$rel" | grep -c . || true)
      if [ "$n" -gt 0 ]; then printf '%s/ отслеживается git (файлов: %s)\n' "$rel" "$n"; bad=1; fi ;;
  esac
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    printf 'у файла в каталоге состояния права не 600: %s\n' "${f#"$st"/}"
    bad=1
  done <<EOF2
$(find "$st/login" "$st/secrets" -type f ! -perm 0600 2>/dev/null)
EOF2
  return "$bad"
}

# check_forbidden <корень>: слова из state/forbidden-names.txt (целые слова, с регистром) в файлах проекта
# (отслеживаемых и новых, не игнорируемых), кроме tasks/ (предупреждение) и AGENTS.md. Содержимое не печатается.
check_forbidden() {
  local root="$1" list tmp files nt rc
  list="$(kit_state_dir)/forbidden-names.txt"
  # список необязателен: нет файла — проверка пропускается (список запретных имён необязателен)
  [ -f "$list" ] || return 0
  mkdir -p "$root/.tmp"
  tmp=$(mktemp "$root/.tmp/forbidden.XXXXXX")
  tr -d '\r' <"$list" | grep -v '^[[:space:]]*$' >"$tmp" || true
  if [ ! -s "$tmp" ]; then
    rm -f "$tmp"
    printf '%s пуст\n' "$list"
    return 1
  fi
  # git grep: 0 — найдено, 1 — не найдено, больше — ошибка (не «чисто»).
  nt=$(kit_git -C "$root" grep --untracked -I -l -F -w -f "$tmp" -- tasks 2>/dev/null) && rc=0 || rc=$?
  if [ "$rc" -gt 1 ]; then
    rm -f "$tmp"
    printf 'проверка запретных имён не выполнилась (git grep, код %s)\n' "$rc"
    return 1
  fi
  nt=$(printf '%s\n' "$nt" | grep -c . || true)
  files=$(kit_git -C "$root" grep --untracked -I -l -F -w -f "$tmp" -- . ':(exclude)tasks' ':(exclude)AGENTS.md' 2>/dev/null) && rc=0 || rc=$?
  rm -f "$tmp"
  if [ "$rc" -gt 1 ]; then
    printf 'проверка запретных имён не выполнилась (git grep, код %s)\n' "$rc"
    return 1
  fi
  if [ "$nt" -gt 0 ]; then printf 'ПРЕДУПРЕЖДЕНИЕ: запретные имена в tasks/ (файлов: %s); каталог вырезается перед публикацией\n' "$nt" >&2; fi
  if [ -n "$files" ]; then
    printf 'запретные имена в файлах: %s\n' "$(printf '%s' "$files" | tr '\n' ' ')"
    return 1
  fi
  return 0
}

# Значения секретов kit для поиска в недоверенных данных: общий фильтр приёма (lib/accept.sh) и check_container_env.
# Значения короче 16 знаков, пустые и http(s)://-ссылки отбрасываются (иначе совпадали бы с любой строкой).
kit_secret_file_values() { # <файл>: подходящие значения, по одному в строке
  local f="$1" first
  first=$(head -c 1 "$f" 2>/dev/null | tr -d ' \t\r\n')
  case "$first" in
    '{' | '[')
      command -v jq >/dev/null 2>&1 || return 1
      if head -c 1048576 "$f" | jq -e . >/dev/null 2>&1; then
        head -c 1048576 "$f" | jq -r '.. | strings' 2>/dev/null | kit_secret_filter_values
        return 0
      fi
      ;;
  esac
  head -c 1048576 "$f" | kit_secret_filter_values
  return 0
}

kit_secret_filter_values() { # stdin → stdout: строки длиной ≥16 без http(s)://-ссылок
  local line
  while IFS= read -r line || [ -n "$line" ]; do
    line=${line%$'\r'}
    [ "${#line}" -ge 16 ] || continue
    case "$line" in http://* | https://*) continue ;; esac
    printf '%s\n' "$line"
  done
}

# check_container_env <корень>: в окружении контейнеров kit-* нет переменных с token/secret в имени
# и значений из state/secrets. Значения не печатаются.
check_container_env() {
  local root="$1" bad=0 c name envs sec pat blob
  mkdir -p "$root/.tmp"
  pat=$(mktemp "$root/.tmp/secvals.XXXXXX") || return 1
  for c in $(docker ps -aq --filter label=kit.run); do
    name=$(docker inspect -f '{{.Name}}' "$c" | sed 's|^/||')
    envs=$(docker inspect -f '{{range .Config.Env}}{{println .}}{{end}}' "$c")
    if printf '%s\n' "$envs" | sed 's/=.*//' | grep -qiE 'token|secret'; then
      printf 'в окружении контейнера %s есть переменная с token/secret в имени\n' "$name"
      bad=1
    fi
    # аргументы, команда, точка входа, метки и монтирования: путь к секретам и значения секретов не допускаются
    blob=$(docker inspect -f '{{json .Path}} {{json .Args}} {{json .Config.Cmd}} {{json .Config.Entrypoint}} {{json .Config.Labels}} {{json .HostConfig.Binds}} {{json .Mounts}}' "$c" 2>/dev/null || true)
    if printf '%s\n' "$blob" | grep -qF -e 'state/secrets' -e "$(kit_state_dir)/secrets"; then
      printf 'в аргументах, метках или монтированиях контейнера %s есть путь %s/secrets\n' "$name" "$(kit_state_dir)"
      bad=1
    fi
    for sec in "$(kit_state_dir)"/secrets/*; do
      [ -f "$sec" ] && [ -s "$sec" ] || continue
      # только значения длиной ≥ 16: пустая строка или короткое значение в -f совпали бы с любой строкой окружения
      kit_secret_file_values "$sec" >"$pat" 2>/dev/null || { printf 'не прочитан секрет %s (нужен jq для JSON)\n' "$sec"; bad=1; continue; }
      [ -s "$pat" ] || continue
      if printf '%s\n' "$envs" | grep -qF -f "$pat"; then
        printf 'в окружении контейнера %s есть значение секрета из %s\n' "$name" "$sec"
        bad=1
      fi
      if printf '%s\n' "$blob" | grep -qF -f "$pat"; then
        printf 'в аргументах, метках или монтированиях контейнера %s есть значение секрета из %s\n' "$name" "$sec"
        bad=1
      fi
    done
  done
  rm -f "$pat"
  return "$bad"
}
