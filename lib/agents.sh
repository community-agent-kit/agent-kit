#!/usr/bin/env bash
# Командные строки агентов (agy, opencode). Совместимо с bash 3.2: слова печатаются по одному в строке.
# Флаги сверены с `<агент> --help` внутри образа (тест docker_flags.sh); расхождения — в docs/architecture.md.

# agent_cmd <агент> [запрос] [роль] [модель] [файл-настроек]: командная строка безлюдного режима.
# Пустая модель — флаг модели не выводится (модель агента по умолчанию).
agent_cmd() {
  local agent="$1" prompt="${2:-PROMPT}" role="${3-ROLE}" model="${4:-}" settings="${5:-}"
  case "$agent" in
    agy)
      printf '%s\n' agy -p "$prompt"
      [ -z "$role" ] || printf '%s\n' --agent "$role"
      [ -z "$model" ] || printf '%s\n' --model "$model"
      printf '%s\n' --settings "${settings:-/kit/system/agy/settings.json}" --mode accept-edits \
        --output-format stream-json --log-file /tmp/agy.log
      ;;
    opencode)
      printf '%s\n' opencode run --standalone --format json --auto
      [ -z "$role" ] || printf '%s\n' --agent "$role"
      [ -z "$model" ] || printf '%s\n' --model "$model"
      printf '%s\n' "$prompt"
      ;;
    *) return 1 ;;
  esac
}

# agent_help_cmd <агент>: команда, чей вывод содержит флаги безлюдного режима.
agent_help_cmd() {
  case "$1" in
    agy) printf '%s\n' agy --help ;;
    opencode) printf '%s\n' opencode run --help ;;
    *) return 1 ;;
  esac
}

# agent_login_cmd <агент>: команда интерактивного входа внутри контейнера.
agent_login_cmd() {
  case "$1" in
    agy) printf '%s\n' agy ;;
    opencode) printf '%s\n' sh -c 'umask 077; opencode auth login && opencode auth export > /home/kit/.kit-login/auth.json' ;;
    *) return 1 ;;
  esac
}

# agent_login_file <агент>: путь файла входа в контейнере (пусто — файл не забирается).
# При отсутствии файла login записывает `docker diff` для разбора.
agent_login_file() {
  case "$1" in
    agy) printf '%s\n' /home/kit/.gemini/antigravity-cli/antigravity-oauth-token ;;
    opencode) printf '%s\n' /home/kit/.kit-login/auth.json ;;
    *) return 1 ;;
  esac
}

# agent_login_host_path <агент>: путь файла входа агента на хосте (в state/ kit); его читают login, run и check.
agent_login_host_path() {
  case "$1" in
    agy | opencode) printf '%s/login/%s/%s\n' "$(kit_state_dir)" "$1" "$(basename "$(agent_login_file "$1")")" ;;
    *) return 1 ;;
  esac
}

# ---------------------------------------------------------------------------
# Роли, шапки и склейка. Одна роль — один текст: <KIT_ROLES_DIR>/<роль>.md; шапка — формат агента:
# heads/<агент>/<роль>.head. Склейка кладёт результат в state/gen/<агент>/agents/<роль>.md (в контейнер — только чтение).
# ---------------------------------------------------------------------------
KIT_ROLES="manager analyst implementer verifier auditor"

# kit_role_file <каталог> <роль>: печатает путь к файлу роли: <каталог>/<роль>.md, а если его нет — файл с номером
# (manager→0-manager.md, analyst→1-analyst.md, implementer→2-executor.md, verifier→3-reviewer.md, auditor→4-auditor.md).
# Годится только обычный файл, не символьная ссылка; иначе код 1 (путь первого кандидата печатается для сообщения).
kit_role_file() {
  local d="$1" r="$2" alias_=""
  case "$r" in
    manager) alias_="0-manager.md" ;;
    analyst) alias_="1-analyst.md" ;;
    implementer) alias_="2-executor.md" ;;
    verifier) alias_="3-reviewer.md" ;;
    auditor) alias_="4-auditor.md" ;;
  esac
  if [ -e "$d/$r.md" ] || [ -L "$d/$r.md" ] || [ -z "$alias_" ]; then
    printf '%s\n' "$d/$r.md"
  else
    printf '%s\n' "$d/$alias_"
  fi
  return 0
}

# kit_roles_dir: путь к каталогу с файлами ролей (<роль>.md или номерные 0-manager.md … 4-auditor.md). Своих ролей у kit нет:
# если KIT_ROLES_DIR пусто — отказ с подсказкой (код 1); иначе — абсолютный путь (с раскрытием ~/), существующий каталог (не символьная ссылка) со всеми 5 ролями.
kit_roles_dir() {
  local d="${KIT_ROLES_DIR:-}" r home_dir f
  if [ -z "$d" ]; then
    printf 'KIT_ROLES_DIR не задан: у kit нет своих ролей. Склонируйте https://github.com/community-agent-kit/agents-jobs (git clone https://github.com/community-agent-kit/agents-jobs ~/agents-jobs) и задайте в kit.env KIT_ROLES_DIR=~/agents-jobs/roles\n' >&2
    return 1
  else
    case "$d" in
      '~')
        [ -n "${HOME:-}" ] || { printf 'KIT_ROLES_DIR: HOME не задан для ~\n' >&2; return 1; }
        d="${HOME:-}"
        ;;
      '~/'*)
        [ -n "${HOME:-}" ] || { printf 'KIT_ROLES_DIR: HOME не задан для ~/\n' >&2; return 1; }
        home_dir="${HOME:-}"
        d="${home_dir%/}/${d#??}"
        ;;
    esac
    while [ "${#d}" -gt 1 ] && [ "${d%/}" != "$d" ]; do d="${d%/}"; done
    case "$d" in
      /*) ;;
      *) printf 'KIT_ROLES_DIR: нужен абсолютный путь (получено «%s»)\n' "$d" >&2; return 1 ;;
    esac
  fi
  [ ! -L "$d" ] || { printf 'KIT_ROLES_DIR: %s — символьная ссылка\n' "$d" >&2; return 1; }
  [ -d "$d" ] || { printf 'KIT_ROLES_DIR: каталог не найден: %s\n' "$d" >&2; return 1; }
  for r in $KIT_ROLES; do
    f=$(kit_role_file "$d" "$r")
    [ -f "$f" ] || { printf 'KIT_ROLES_DIR: нет роли %s (файл %s)\n' "$r" "$f" >&2; return 1; }
    [ ! -L "$f" ] || { printf 'KIT_ROLES_DIR: %s — символьная ссылка\n' "$f" >&2; return 1; }
  done
  printf '%s\n' "$d"
}

# Инструменты agy, разрешённые в шапках: объединение списков tools из heads/agy/*.head. Веб-инструментов (search_web)
# нет: check отвергает шапку agy с инструментом вне этого списка.
# shellcheck disable=SC2034  # читает check в run.sh
AGY_TOOLS="read_file edit_file write_file run_command manage_task send_message"
# Закрытый список ключей frontmatter шапок agy (между первой и второй ---); читает check в run.sh.
# shellcheck disable=SC2034
AGY_HEAD_KEYS="name description tools mainAgent subagent model commandExecutionPolicy"

_kit_gen_dir() { # <каталог>: создать (если нет) с правами 755; ссылка вместо каталога — отказ
  [ ! -L "$1" ] || { printf 'kit_gen: %s — символьная ссылка\n' "$1" >&2; return 1; }
  mkdir -p "$1" && chmod 755 "$1"
}

# _kit_gen_head <агент> <шапка> <политика-agy> <модель-роли>: печатает шапку; в agy подставляется политика, при непустой
# модели роли — модель (agy: замена `model: inherit`; opencode: вставка после первой строки `---`).
# Модель уже проверена по белому набору знаков [A-Za-z0-9._:/-] (список *_MODELS), для sed разделитель «|» безопасен.
_kit_gen_head() {
  local agent="$1" head="$2" pol="$3" m="$4" expr="s/^model: inherit\$/model: inherit/"
  [ -z "$m" ] || expr="s|^model:[[:space:]]*(inherit)?[[:space:]]*\$|model: $m|"
  case "$agent" in
    agy) sed -E -e "s/__AGY_EXEC_POLICY__/$pol/g" -e "$expr" "$head" ;;
    opencode)
      if [ -n "$m" ]; then awk -v m="$m" 'NR == 1 { print; if ($0 == "---") print "model: " m; next } { print }' "$head"; else cat "$head"; fi ;;
  esac
}

# kit_gen <агент>: склейка heads/<агент>/<роль>.head + пустая строка + <KIT_ROLES_DIR>/<роль>.md в state/gen/<агент>/agents/<роль>.md.
# В шапках agy __AGY_EXEC_POLICY__ заменяется значением AGY_EXEC_POLICY (auto|eager, иначе отказ).
# Модель роли помощника (analyst auditor implementer verifier) берётся из <АГЕНТ>_MODEL_<РОЛЬ> (kit.env, должна входить в
# <АГЕНТ>_MODELS, иначе отказ) и ставится вместо заглушки: у agy подстановки нет (шапки остаются `model: inherit`: поле принимает только уровни), вместо неё пишется
# файл state/gen/agy/helper-models (строки `<роль> <модель>`), из которого kit-helper берёт модель роли; opencode — строка `model: <модель>` вставляется сразу после первой `---` (в исходной шапке её нет).
# Шапка менеджера не меняется: его модель задаёт флаг --model команды агента.
# Запись идемпотентна (временный файл, cmp -s, mv): неизменный файл не переписывается; права каталогов 755, файлов 644.
# Нет шапки или роли (в т. ч. ошибка KIT_ROLES_DIR), неверная политика — код 1 с причиной в stderr, ничего не записано. Нужны KIT_ROOT и kit_load.
kit_gen() {
  local agent="${1:-}" r head role roles_dir out dir tmp pol="" root="${KIT_ROOT:-}" keep f st pol_msg mvar rm_=""
  case " $KIT_AGENTS " in *" $agent "*) ;; *) printf 'kit_gen: неизвестный агент: %s\n' "$agent" >&2; return 1 ;; esac
  [ -n "$root" ] || { printf 'kit_gen: KIT_ROOT не задан\n' >&2; return 1; }
  if [ "$agent" = "agy" ]; then
    pol="${AGY_EXEC_POLICY:-}"
    case "$pol" in auto | eager) ;; *) printf 'kit_gen: AGY_EXEC_POLICY (kit.env): допустимо auto, eager\n' >&2; return 1 ;; esac
  fi
  for r in $KIT_MODEL_ROLES; do
    pol_msg=$(kit_role_model_problem "$agent" "$r")
    [ -z "$pol_msg" ] || { printf 'kit_gen: kit.env: %s\n' "$pol_msg" >&2; return 1; }
  done
  roles_dir=$(kit_roles_dir) || return 1
  for r in $KIT_ROLES; do
    [ -f "$root/heads/$agent/$r.head" ] || { printf 'kit_gen: нет шапки heads/%s/%s.head\n' "$agent" "$r" >&2; return 1; }
  done
  st=$(kit_state_dir) || return 1
  [ -d "$st" ] || { mkdir -p "$st" && chmod 700 "$st"; }
  dir="$st/gen/$agent/agents"
  _kit_gen_dir "$st/gen" && _kit_gen_dir "$st/gen/$agent" && _kit_gen_dir "$dir" || return 1
  for r in $KIT_ROLES; do
    head="$root/heads/$agent/$r.head"
    role=$(kit_role_file "$roles_dir" "$r")
    out="$dir/$r.md"
    tmp=$(mktemp "$dir/.gen.XXXXXX") || return 1
    rm_=""
    case " $KIT_MODEL_ROLES " in *" $r "*) if [ "$agent" != "agy" ]; then mvar=$(kit_role_model_var "$agent" "$r"); rm_="${!mvar}"; fi ;; esac
    {
      _kit_gen_head "$agent" "$head" "$pol" "$rm_"
      printf '\n'
      cat "$role"
    } >"$tmp" || { rm -f "$tmp"; return 1; }
    if [ -n "$rm_" ] && ! grep -qx "model: $rm_" "$tmp"; then
      printf 'kit_gen: в шапке heads/%s/%s.head не удалось поставить модель роли (нет строки model: inherit или пустой model:)\n' "$agent" "$r" >&2
      rm -f "$tmp"
      return 1
    fi
    if [ -f "$out" ] && [ ! -L "$out" ] && cmp -s "$tmp" "$out"; then
      rm -f "$tmp"
    else
      chmod 644 "$tmp" || { rm -f "$tmp"; return 1; }
      mv -f "$tmp" "$out" || { rm -f "$tmp"; return 1; }
    fi
    chmod 644 "$out"
  done
  if [ "$agent" = "agy" ]; then
    tmp=$(mktemp "$st/gen/agy/.hm.XXXXXX") || return 1
    for r in $KIT_MODEL_ROLES; do
      mvar=$(kit_role_model_var agy "$r")
      printf '%s %s\n' "$r" "${!mvar}"
    done >"$tmp" || { rm -f "$tmp"; return 1; }
    chmod 644 "$tmp" || { rm -f "$tmp"; return 1; }
    mv -f "$tmp" "$st/gen/agy/helper-models" || { rm -f "$tmp"; return 1; }
    # модель для kit-opencode (вызов opencode run из agy): одна строка OPENCODE_MODEL из kit.env, только вида opencode/<имя>;
    # пустая OPENCODE_MODEL — файла нет (kit-opencode откажет кодом 65), старый файл удаляется
    case "${OPENCODE_MODEL:-}" in
      '') rm -f "$st/gen/agy/opencode-model" ;;
      opencode/?*)
        tmp=$(mktemp "$st/gen/agy/.om.XXXXXX") || return 1
        printf '%s\n' "$OPENCODE_MODEL" >"$tmp" || { rm -f "$tmp"; return 1; }
        chmod 644 "$tmp" || { rm -f "$tmp"; return 1; }
        mv -f "$tmp" "$st/gen/agy/opencode-model" || { rm -f "$tmp"; return 1; } ;;
      *) printf 'kit_gen: OPENCODE_MODEL должна быть вида opencode/<имя>\n' >&2; return 1 ;;
    esac
  fi
  # файлы снятых ролей не остаются
  for f in "$dir"/*.md; do
    [ -e "$f" ] || continue
    keep=""
    for r in $KIT_ROLES; do [ "$f" = "$dir/$r.md" ] && keep=1; done
    [ -n "$keep" ] || rm -f "$f"
  done
  return 0
}
