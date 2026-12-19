#!/usr/bin/env bash
# Строгий приём ветки агента (PLAN.md «Приём ветки»). Подключается через source после lib/common.sh.
# Всё на хосте; git — только с отключёнными хуками и fsmonitor и только в служебном bare-репо в .tmp/,
# никогда в копии, которую писал агент. Требует: kit_env_load (lib/common.sh), git, jq, grep/awk/sed/tr.
#
#   accept_branch <репо-проекта> <bundle> <id> <base-sha> [<путь файла задачи от корня репо>]
#       stdout: одна строка «ACCEPT_OK <tip-sha>» (код 0) или «ACCEPT_REJECT <КОД> <причина>» (код 1).
#       При отказе рабочая папка стирается, репо проекта не меняется. При успехе остаётся
#       $KIT_ROOT/.tmp/accept-<id>.d/r.git (объекты принятой ветки, alternates на репо проекта).
#   accept_make_try_bundle <репо> <id> <base> <tip> <выходной-файл>   bundle base..tip из принятого результата
#   accept_make_next_base_bundle <id> <tip> <выходной-файл>   полный bundle принятого результата (вход следующего круга)
#   accept_publish <репо> <id> <tip>   перенос принятого в репо проекта: refs/heads/agent/<id> одной транзакцией;
#                                      вызывать только после зелёного try; стирает рабочую папку
#   accept_discard <id>                стереть рабочую папку (красный try, отказ дальше по цепочке)
#   accept_signals <id>                печатает сигнал-коды принятого результата (AUTORUN_FILES_TOUCHED CI_CONFIG_SHADOW CI_SCRIPTS_TOUCHED INVISIBLE_CHAR
#                                      TESTS_REDUCED TESTS_REDUCED_ALLOWED; все, кроме первого, — теневые: только сигнал, без отказа; каждый код один раз);
#                                      только коды, без текста; вызывать до accept_publish/accept_discard
#
# Коды отказа: BAD_ARGS CONFIG BUNDLE_MISSING BUNDLE_HEADER BUNDLE_REFS BUNDLE_VERIFY BUNDLE_FSCK BUNDLE_PREREQ
# BASE_MISSING NO_COMMITS NOT_DESCENDANT MERGE_COMMIT AUTHOR COMMITTER GIT_META AGENT_CONFIG CI_CONFIG SYMLINK
# SUBMODULE COMMIT_ENCODING PATH_NON_ASCII BIDI_CHAR FILE_TOO_BIG BRANCH_TOO_BIG TOO_MANY_COMMITS TOO_MANY_OBJECTS TOO_MANY_DIFF_ENTRIES SECRET_VALUE TOKEN_PATTERN HARNESS_EDIT INTERNAL.
# NO_COMMITS — не ошибка приёма, а «в ветке нет новых коммитов» (задача не готова).

# Все git-вызовы приёма идут через hgit: без системного и пользовательского конфига, без хуков, без fsmonitor,
# с проверкой объектов, без replace-ссылок и без GIT_*-переменных окружения хоста.
hgit() {
  env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_OBJECT_DIRECTORY -u GIT_ALTERNATE_OBJECT_DIRECTORIES \
    -u GIT_ASKPASS -u SSH_ASKPASS -u SSL_CERT_DIR \
    GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_TERMINAL_PROMPT=0 \
    git -c core.hooksPath=/dev/null -c core.fsmonitor= -c transfer.fsckObjects=true -c fetch.fsckObjects=true \
    -c gc.auto=0 --no-replace-objects "$@"
}

ACCEPT_ID_RE='^[a-z0-9][a-z0-9-]{0,39}$'
ACCEPT_ZERO=0000000000000000000000000000000000000000

_acc_san() { # печатаемый ASCII, не длиннее 100 знаков
  printf '%s' "$1" | LC_ALL=C tr -c ' -~' '?' | LC_ALL=C cut -c1-100
}

_acc_reject() { # <КОД> <причина> [деталь из недоверенных данных]: печатает итог, выходит из подоболочки приёма
  if [ -n "${3:-}" ]; then printf 'ACCEPT_REJECT %s %s: %s\n' "$1" "$2" "$(_acc_san "$3")"; else printf 'ACCEPT_REJECT %s %s\n' "$1" "$2"; fi
  exit 1
}

# grep с проверкой кода: 0 — найдено, 1 — не найдено, больше 1 (ошибка grep) — отказ INTERNAL, а не «не найдено».
_acc_grep() { # <аргументы grep>
  local rc=0
  grep "$@" >/dev/null 2>&1 || rc=$?
  [ "$rc" -le 1 ] || _acc_reject INTERNAL "grep завершился с ошибкой"
  [ "$rc" -eq 0 ]
}

_acc_hex40() { case "$1" in *[!0-9a-f]* | '') return 1 ;; esac; [ "${#1}" -eq 40 ]; }
_acc_id_ok() { [[ $1 =~ $ACCEPT_ID_RE ]]; }
_acc_num_ok() { case "$1" in '' | *[!0-9]*) return 1 ;; esac; }

_acc_workdir() { printf '%s/.tmp/accept-%s.d' "$KIT_ROOT" "$1"; }

# Каталог объектов репо проекта (абсолютный).
_acc_objdir() { # <репо>
  local d
  d=$(hgit -C "$1" rev-parse --git-common-dir 2>/dev/null) || return 1
  (cd "$1" && cd "$d" && printf '%s/objects\n' "$(pwd -P)")
}

# ---------------------------------------------------------------------------
# Пути: код отказа по компонентам пути, без учёта регистра. Результат — в ACC_PCODE (пусто = можно).
# ---------------------------------------------------------------------------
_acc_path_code() { # <путь>
  local path="$1" c comps oldifs had=0
  ACC_PCODE=""
  shopt -q nocasematch && had=1
  shopt -s nocasematch
  oldifs=$IFS
  set -f
  IFS=/
  # shellcheck disable=SC2206  # намеренное разбиение по «/» при отключённом glob
  comps=($path)
  IFS=$oldifs
  set +f
  for c in ${comps[@]+"${comps[@]}"}; do
    # NTFS/HFS отбрасывают точки и пробелы в конце имени
    while :; do
      case "$c" in *. | *' ') c=${c%?} ;; *) break ;; esac
    done
    case "$c" in
      .git | git~1 | .gitattributes | .gitmodules | gitatt~1 | gitmod~1) ACC_PCODE=GIT_META ;;
      .claude | .mcp.json | opencode.json | .opencode | .gemini | .agents) ACC_PCODE=AGENT_CONFIG ;;
      .github | .gitlab-ci.yml | .gitlab) ACC_PCODE=CI_CONFIG ;;
    esac
    [ -z "$ACC_PCODE" ] || break
  done
  [ "$had" -eq 1 ] || shopt -u nocasematch
  return 0
}

# Общие части правил по содержимому: их используют и приём, и генератор скрипта самопроверки.
# Трейлер Co-Authored-By в сообщении коммита. stdin: сырой объект коммита (cat-file commit); код 0 — трейлер есть.
_acc_coauthor_in_commit() {
  sed '1,/^$/d' | grep -aiEq '^[[:space:]]*co-authored-by[[:space:]]*:'
}

# Заголовок encoding в объекте коммита (до первой пустой строки). stdin: сырой объект коммита; код 0 — заголовок есть.
_acc_encoding_in_commit() {
  local line
  while IFS= read -r line; do
    [ -n "$line" ] || break
    case "$line" in 'encoding '*) return 0 ;; esac
  done
  return 1
}

# Код 0 — в пути есть знак вне печатного ASCII.
_acc_path_non_ascii() { # <путь>
  case "$1" in *[!\ -~]*) return 0 ;; esac
  return 1
}

# Режим записи diff-tree -> код отказа в ACC_MCODE (SYMLINK для 120000, SUBMODULE для 160000, иначе пусто).
_acc_mode_code() { # <режим>
  ACC_MCODE=""
  case "$1" in
    120000) ACC_MCODE=SYMLINK ;;
    160000) ACC_MCODE=SUBMODULE ;;
  esac
  return 0
}

# Код 0 — файл двоичный (как git: NUL в первых 8000 байтах); bidi в нём не ищем.
_acc_blob_binary() { # <файл>
  local n
  n=$(head -c 8000 "$1" | tr -cd '\000' | wc -c)
  [ $((n)) -ne 0 ]
}

# Файлы, которые инструменты разработчика могут запускать сами (не запрещены: есть и в обычных проектах).
# Код 0 — путь из этого списка (по любому уровню вложенности, без учёта регистра).
_acc_autorun_path() { # <путь>
  local had=0 r=1
  shopt -q nocasematch && had=1
  shopt -s nocasematch
  case "$1" in
    .vscode/tasks.json | */.vscode/tasks.json | .pre-commit-config.yaml | */.pre-commit-config.yaml | \
      .envrc | */.envrc | CLAUDE.md | */CLAUDE.md | GEMINI.md | */GEMINI.md | AGENTS.md | */AGENTS.md) r=0 ;;
  esac
  [ "$had" -eq 1 ] || shopt -u nocasematch
  return "$r"
}

# Шаблон байтов bidi-символов (U+202A–202E, U+2066–2069, U+200E/F, U+061C), по одному в строке.
_acc_bidi_patterns() { # <файл>
  local b
  : >"$1"
  for b in '\342\200\252' '\342\200\253' '\342\200\254' '\342\200\255' '\342\200\256' \
    '\342\201\246' '\342\201\247' '\342\201\250' '\342\201\251' '\342\200\216' '\342\200\217' '\330\234'; do
    # shellcheck disable=SC2059  # b — восьмеричные коды, не данные
    printf "$b\n" >>"$1"
  done
}

# Шаблон байтов невидимых символов (U+200B/C/D, U+2060, U+FEFF, U+E0000–E007F), по одному в строке. Теневой сигнал INVISIBLE_CHAR.
_acc_invisible_patterns() { # <файл>
  local b i
  : >"$1"
  for b in '\342\200\213' '\342\200\214' '\342\200\215' '\342\201\240' '\357\273\277'; do
    # shellcheck disable=SC2059  # b — восьмеричные коды, не данные
    printf "$b\n" >>"$1"
  done
  for i in 0 1 2 3 4 5 6 7; do
    for b in 0 1 2 3 4 5 6 7; do
      # U+E0000–E003F: F3 A0 80 80–BF; U+E0040–E007F: F3 A0 81 80–BF
      # shellcheck disable=SC2059  # коды собраны из цифр, не данные
      printf "\363\240\200\2${i}${b}\n" >>"$1"
      # shellcheck disable=SC2059
      printf "\363\240\201\2${i}${b}\n" >>"$1"
    done
  done
}

# Теневой сигнал: дописать код в $S/signals, если такой строки там ещё нет (каждый код один раз).
_acc_signal() { # <КОД>
  _acc_grep -Fxq -- "$1" "$S/signals" || printf '%s\n' "$1" >>"$S/signals"
}

# Теневые сигналы по пути (без отказа): CI_CONFIG_SHADOW — компонент на «.gitlab-ci.yml», не равный ему;
# CI_SCRIPTS_TOUCHED — первый компонент «ci». Разбор и обрезка точек/пробелов — как в _acc_path_code.
_acc_ci_shadow_path() { # <путь>
  local path="$1" c comps oldifs had=0 first=1 shadow=0 ci=0
  shopt -q nocasematch && had=1
  shopt -s nocasematch
  oldifs=$IFS
  set -f
  IFS=/
  # shellcheck disable=SC2206  # намеренное разбиение по «/» при отключённом glob
  comps=($path)
  IFS=$oldifs
  set +f
  for c in ${comps[@]+"${comps[@]}"}; do
    while :; do
      case "$c" in *. | *' ') c=${c%?} ;; *) break ;; esac
    done
    case "$c" in
      .gitlab-ci.yml) ;;
      *.gitlab-ci.yml) shadow=1 ;;
    esac
    if [ "$first" -eq 1 ]; then
      first=0
      case "$c" in ci) ci=1 ;; esac
    fi
  done
  [ "$had" -eq 1 ] || shopt -u nocasematch
  if [ "$shadow" -eq 1 ]; then _acc_signal CI_CONFIG_SHADOW; fi
  if [ "$ci" -eq 1 ]; then _acc_signal CI_SCRIPTS_TOUCHED; fi
  return 0
}

# ---------------------------------------------------------------------------
# Теневой сигнал TESTS_REDUCED : «тесты тихо уменьшили». Только сигнал, отказов нет; любая ошибка git или
# чтения при вычислении — без сигнала (не отказ). Функции ниже не входят в скрипт самопроверки. Нет _acc_reject и _acc_grep.
# ---------------------------------------------------------------------------
# Строка с вызовом проверки (ERE без \b, \s, \w — для BSD grep).
ACC_CHECK_RE='(^|[^A-Za-z0-9_])(assert[A-Za-z_]*|check|ok|eq|expect_[a-z_]+)([^A-Za-z0-9_]|$)'
# Маркеры «тест выключен»: skip, xfail (как слово), markTestSkipped, skipTest, assert True; без учёта регистра (grep -i).
ACC_MARKER_RE='(^|[^A-Za-z0-9_])(skip|xfail)([^A-Za-z0-9_]|$)|markTestSkipped|skipTest|(^|[^A-Za-z0-9_])assert[[:space:]]+True([^A-Za-z0-9_]|$)'

# Строка без \r и без пробелов по краям: печатает в ACC_TRIM.
_acc_trim() { # <строка>
  local v="$1"
  v=${v%$'\r'}
  v=${v#"${v%%[![:space:]]*}"}
  v=${v%"${v##*[![:space:]]}"}
  ACC_TRIM=$v
}

# Режим обычного файла (blob).
_acc_regular_mode() { case "$1" in 100644 | 100755) return 0 ;; esac; return 1; }

# Обычный blob по пути в ревизии: sha в ACC_BLOB. Код 0 — есть; 1 — нет (нет пути, не обычный файл); 2 — ошибка git.
_acc_tree_blob() { # <репо> <ревизия> <путь>
  local ent mode type sha rest
  ACC_BLOB=""
  ent=$(hgit -C "$1" ls-tree -z "$2" -- "$3" 2>/dev/null | tr '\0' '\n'; exit "${PIPESTATUS[0]}") || return 2
  [ -n "$ent" ] || return 1
  case "$ent" in *$'\n'*) return 1 ;; esac
  read -r mode type sha _ <<<"$ent"
  rest=${ent#*$'\t'}
  [ "$rest" = "$3" ] || return 1
  [ "$type" = blob ] && _acc_regular_mode "$mode" || return 1
  ACC_BLOB=$sha
  return 0
}

# Шаблоны «цепочки тестов» из base:ci/test-paths.txt (только base) в файл, по одному в строке; нет файла или шаблонов — tests/**.
# Код 0 — файл готов; иначе — ошибка git.
_acc_test_paths() { # <репо> <base> <выходной-файл>
  local rc line
  : >"$3" || return 1
  _acc_tree_blob "$1" "$2" ci/test-paths.txt
  rc=$?
  [ "$rc" -ne 2 ] || return 1
  if [ "$rc" -eq 0 ]; then
    hgit -C "$1" cat-file blob "$ACC_BLOB" >"$3.raw" 2>/dev/null || return 1
    while IFS= read -r line || [ -n "$line" ]; do
      _acc_trim "$line"
      case "$ACC_TRIM" in '' | '#'*) continue ;; esac
      printf '%s\n' "$ACC_TRIM" >>"$3"
    done <"$3.raw"
  fi
  [ -s "$3" ] || printf '%s\n' 'tests/**' >"$3"
  return 0
}

# Код 0 — путь подходит под один из шаблонов файла (bash case: * — любые знаки, в том числе «/»), без учёта регистра выключен.
_acc_in_chain() { # <путь> <файл шаблонов>
  local pat had=0 found=1
  shopt -q nocasematch && had=1
  shopt -u nocasematch
  while IFS= read -r pat || [ -n "$pat" ]; do
    # shellcheck disable=SC2254  # шаблон из файла — намеренно glob
    case "$1" in $pat) found=0; break ;; esac
  done <"$2"
  [ "$had" -eq 0 ] || shopt -s nocasematch
  return "$found"
}

# Число строк с вызовом проверки в blob: в ACC_CNT (двоичный — 0). Код 0 — посчитано.
_acc_check_count() { # <репо> <sha>
  local n rc
  ACC_CNT=0
  hgit -C "$1" cat-file blob "$2" >"$S/tr.blob" 2>/dev/null || return 1
  if _acc_blob_binary "$S/tr.blob"; then return 0; fi
  n=$(grep -aEc "$ACC_CHECK_RE" "$S/tr.blob")
  rc=$?
  [ "$rc" -le 1 ] || return 1
  n=${n:-0}
  _acc_num_ok "$n" || return 1
  ACC_CNT=$n
  return 0
}

# Код 0 — в файле задачи (путь от корня репо) в коммите base есть строка «Разрешено приёмом: TESTS_REDUCED».
_acc_task_allows() { # <репо> <base> <путь>
  local line
  case "$3" in '' | /* | -* | */) return 1 ;; esac
  case "/$3/" in */../* | */./* | *//*) return 1 ;; esac
  _acc_tree_blob "$1" "$2" "$3" || return 1
  hgit -C "$1" cat-file blob "$ACC_BLOB" >"$S/tr.task" 2>/dev/null || return 1
  while IFS= read -r line || [ -n "$line" ]; do
    _acc_trim "$line"
    [ "$ACC_TRIM" != "Разрешено приёмом: TESTS_REDUCED" ] || return 0
  done <"$S/tr.task"
  return 1
}

# Код 0 — в добавленных строках новой версии есть маркер. Старая версия: sha или пусто (новый файл / нет обычной старой).
# Код 1 — нет; код 2 — ошибка.
_acc_added_marker() { # <репо> <старый sha или ''> <новый sha>
  local rc
  if [ -n "$2" ]; then
    hgit -C "$1" diff -U0 --no-ext-diff --no-textconv "$2" "$3" >"$S/tr.diff" 2>/dev/null || return 2
    awk '/^@@/ {f = 1; next} f && /^\+/ {print substr($0, 2)}' "$S/tr.diff" >"$S/tr.added" || return 2
  else
    hgit -C "$1" cat-file blob "$3" >"$S/tr.added" 2>/dev/null || return 2
  fi
  grep -aEiq "$ACC_MARKER_RE" "$S/tr.added"
  rc=$?
  [ "$rc" -le 1 ] || return 2
  return "$rc"
}

# Вычисление сигнала по диапазону base..tip (net-разница деревьев). Правила (любое — «сработало»): удалён файл цепочки;
# изменён (не добавлен) tests/run.sh; сумма строк с вызовом проверки по файлам цепочки уменьшилась; в добавленных строках
# файлов цепочки есть маркер. Сработало: TESTS_REDUCED_ALLOWED, если файл задачи в base разрешает, иначе TESTS_REDUCED.
_acc_tests_reduced() { # <репо> <base> <tip> <путь файла задачи или ''>
  local R="$1" base="$2" tip="$3" taskrel="${4:-}"
  local hdrrec path m1 m2 s1 s2 st delta=0 hit=0 old rc
  hgit -C "$R" diff-tree -r -z --no-renames --raw --no-abbrev --no-ext-diff --no-textconv "$base" "$tip" >"$S/tr.changes" 2>/dev/null || return 0
  _acc_test_paths "$R" "$base" "$S/tr.pat" || return 0
  # разбор по позиции: «:режимы…» (заголовок), затем ровно один путь
  while IFS= read -r -d '' hdrrec; do
    IFS= read -r -d '' path || return 0
    case "$hdrrec" in :*) ;; *) return 0 ;; esac
    read -r m1 m2 s1 s2 st <<<"${hdrrec#:}"
    if [ "$path" = tests/run.sh ] && [ "$st" != A ]; then hit=1; fi
    _acc_in_chain "$path" "$S/tr.pat" || continue
    if [ "$st" = D ] && _acc_regular_mode "$m1"; then hit=1; fi
    if _acc_regular_mode "$m1" && [ "$st" != A ]; then
      _acc_check_count "$R" "$s1" || return 0
      delta=$((delta - ACC_CNT))
    fi
    if _acc_regular_mode "$m2" && [ "$st" != D ]; then
      _acc_check_count "$R" "$s2" || return 0
      delta=$((delta + ACC_CNT))
      if [ "$hit" -eq 0 ] && ! _acc_blob_binary "$S/tr.blob"; then
        old=""
        if [ "$st" = M ] || { [ "$st" = T ] && _acc_regular_mode "$m1"; }; then
          old=$s1
          # старый blob двоичный: diff строк «+» не даст, маркеры — по всему новому blob, как для A
          hgit -C "$R" cat-file blob "$s1" >"$S/tr.old" 2>/dev/null || return 0
          if _acc_blob_binary "$S/tr.old"; then old=""; fi
        fi
        _acc_added_marker "$R" "$old" "$s2"
        rc=$?
        case "$rc" in 0) hit=1 ;; 1) ;; *) return 0 ;; esac
      fi
    fi
  done <"$S/tr.changes"
  if [ "$delta" -lt 0 ]; then hit=1; fi
  [ "$hit" -eq 1 ] || return 0
  if _acc_task_allows "$R" "$base" "$taskrel"; then _acc_signal TESTS_REDUCED_ALLOWED; else _acc_signal TESTS_REDUCED; fi
  return 0
}

_acc_token_patterns() { # <файл>
  cat >"$1" <<'EOF'
glpat-[A-Za-z0-9_-]{10,}
sk-ant-[A-Za-z0-9_-]{10,}
gh[pousr]_[A-Za-z0-9]{20,}
github_pat_[A-Za-z0-9_]{20,}
AIza[0-9A-Za-z_-]{30,}
AKIA[0-9A-Z]{16}
xox[baprs]-[0-9A-Za-z-]{10,}
-----BEGIN [A-Z ]*PRIVATE KEY-----
EOF
}

# Значения секретов kit: строки файлов state/secrets/** и строковые значения файлов входа агентов (agent_login_host_path;
# не всё дерево state/login: журналы входа лежат в state/logs/login и не читаются).
# Короткие (<16) и пустые отбрасываются, ссылки http(s):// тоже. Содержимое наружу не печатается.
_acc_collect_secrets() { # <выходной файл шаблонов>
  local out="$1" list f n=0 a
  type agent_login_host_path >/dev/null 2>&1 || return 1
  : >"$out"
  list="$out.list"
  : >"$list"
  if [ -d "$(kit_state_dir)/secrets" ]; then
    find "$(kit_state_dir)/secrets" -type f -print0 >>"$list" 2>/dev/null || true
  fi
  for a in $KIT_AGENTS; do
    f=$(agent_login_host_path "$a") || continue
    if [ -f "$f" ] && [ ! -L "$f" ]; then printf '%s\0' "$f" >>"$list"; fi
  done
  while IFS= read -r -d '' f; do
    n=$((n + 1))
    [ "$n" -le 2000 ] || break
    kit_secret_file_values "$f" >>"$out" || return 1
  done <"$list"
  rm -f "$list"
  return 0
}

# Раздел «## Harness» из корневых AGENTS.md (любой регистр имени) указанной ревизии.
_acc_harness() { # <репо-bare> <ревизия>
  local R="$1" rev="$2" rec sha name had=0 found=""
  shopt -q nocasematch && had=1
  shopt -s nocasematch
  while IFS= read -r -d '' rec; do
    name=${rec#*$'\t'}
    case "$name" in
      AGENTS.md)
        read -r _ _ sha _ <<<"${rec%%$'\t'*}"
        found="$found$(hgit -C "$R" cat-file blob "$sha" 2>/dev/null | awk '/^## Harness[ \t]*$/ {f=1; print; next} /^## / {f=0} f')"
        found="$found
--
"
        ;;
    esac
  done < <(hgit -C "$R" ls-tree -z "$rev" 2>/dev/null)
  [ "$had" -eq 1 ] || shopt -u nocasematch
  printf '%s' "$found"
}

# Коммиты-слияния диапазона в файл (по одному sha в строке). Код 0 — rev-list выполнен (файл может быть пустым).
_acc_merge_commits() { # <репо> <диапазон> <выходной-файл>
  hgit -C "$1" rev-list --min-parents=2 "$2" >"$3" 2>/dev/null
}

# ---------------------------------------------------------------------------
# Приём
# ---------------------------------------------------------------------------
accept_branch() { # <репо> <bundle> <id> <base> [<путь файла задачи>]
  local repo="${1:-}" bundle="${2:-}" id="${3:-}" base="${4:-}" taskrel="${5:-}" rc
  if ! type kit_env_load >/dev/null 2>&1 || [ -z "${KIT_ROOT:-}" ]; then
    printf 'ACCEPT_REJECT CONFIG lib/common.sh не подключён\n'
    return 1
  fi
  if ! _acc_id_ok "$id"; then
    printf 'ACCEPT_REJECT BAD_ARGS id не соответствует шаблону\n'
    return 1
  fi
  if ! _acc_hex40 "$base" || [ -z "$repo" ] || [ -z "$bundle" ]; then
    printf 'ACCEPT_REJECT BAD_ARGS base должен быть 40 hex, нужны репо и bundle\n'
    return 1
  fi
  case "$bundle" in /*) ;; *) bundle="$PWD/$bundle" ;; esac
  case "$repo" in /*) ;; *) repo="$PWD/$repo" ;; esac
  (
    export LC_ALL=C
    umask 077 # папка приёма 0700, secrets.pat 0600; только подоболочка, глобальный umask хоста не меняется
    W=$(_acc_workdir "$id")
    trap '_acc_cleanup "$W"' EXIT
    trap 'exit 1' INT TERM HUP
    _acc_main "$repo" "$bundle" "$id" "$base" "$W" "$taskrel"
  )
  rc=$?
  return "$rc"
}

_acc_cleanup() { # <рабочая папка>: при успехе остаётся только r.git
  if [ -f "$1/ok" ]; then
    rm -rf "$1/s"
  else
    rm -rf "$1"
  fi
}

_acc_main() { # <репо> <bundle> <id> <base> <W> [<путь файла задачи>]   (в подоболочке; _acc_reject завершает её)
  local repo="$1" bundle="$2" id="$3" base="$4" W="$5" taskrel="${6:-}"
  local R="$W/r.git" S="$W/s" objdir hdr line hline=0 blank=0
  local nrefs=0 nprereq=0 ref_sha="" ref_name="" prereq_sha="" tip c n meta tok
  local nm hdrrec cnt bsize max_file max_branch hdrbytes

  kit_env_load "$KIT_ROOT/kit.env" 2>/dev/null || _acc_reject CONFIG "kit.env не читается"
  _acc_num_ok "${KIT_MAX_FILE_KB:-}" && _acc_num_ok "${KIT_MAX_BRANCH_MB:-}" && _acc_num_ok "${KIT_MAX_OBJECTS:-}" &&
    _acc_num_ok "${KIT_MAX_COMMITS:-}" && _acc_num_ok "${KIT_MAX_DIFF_ENTRIES:-}" && [ -n "${KIT_GIT_AUTHOR:-}" ] ||
    _acc_reject CONFIG "в kit.env нет KIT_MAX_FILE_KB, KIT_MAX_BRANCH_MB, KIT_MAX_OBJECTS, KIT_MAX_COMMITS, KIT_MAX_DIFF_ENTRIES или KIT_GIT_AUTHOR"
  max_file=$((KIT_MAX_FILE_KB * 1024))
  max_branch=$((KIT_MAX_BRANCH_MB * 1048576))

  [ -f "$bundle" ] && [ ! -L "$bundle" ] || _acc_reject BUNDLE_MISSING "bundle не найден или не обычный файл"
  bsize=$(wc -c <"$bundle") || _acc_reject INTERNAL "не прочитан размер bundle"
  bsize=$((bsize))
  [ "$bsize" -le "$max_branch" ] || _acc_reject BRANCH_TOO_BIG "bundle больше KIT_MAX_BRANCH_MB"

  rm -rf "$W" || _acc_reject INTERNAL "не очищена рабочая папка"
  mkdir -p "$S" || _acc_reject INTERNAL "не создана рабочая папка"

  # 1. Шапка bundle: ровно одна ссылка refs/heads/agent/<id>, не больше одной prerequisite
  hdr=$(head -c 8192 "$bundle" | tr -d '\000' | sed '/^$/q'; printf E) || _acc_reject BUNDLE_HEADER "шапка не читается"
  hdr=${hdr%E}
  while IFS= read -r line; do
    hline=$((hline + 1))
    if [ "$hline" -eq 1 ]; then
      case "$line" in '# v2 git bundle' | '# v3 git bundle') ;; *) _acc_reject BUNDLE_HEADER "это не git bundle" ;; esac
      continue
    fi
    case "$line" in
      '') blank=1; break ;;
      '@object-format=sha1') ;;
      '@'*) _acc_reject BUNDLE_HEADER "неподдерживаемая возможность bundle" ;;
      -*)
        nprereq=$((nprereq + 1))
        prereq_sha=${line#-}
        prereq_sha=${prereq_sha%% *}
        ;;
      *)
        nrefs=$((nrefs + 1))
        ref_sha=${line%% *}
        ref_name=${line#* }
        ;;
    esac
  done <<<"$hdr"
  [ "$blank" -eq 1 ] || _acc_reject BUNDLE_HEADER "шапка bundle не закончена"
  if [ "$nrefs" -ne 1 ] || [ "$ref_name" != "refs/heads/agent/$id" ] || ! _acc_hex40 "$ref_sha"; then
    _acc_reject BUNDLE_REFS "в bundle должна быть ровно одна ссылка refs/heads/agent/<id> (без HEAD и других)"
  fi

  # 2. Временный bare-репо с alternates на объекты проекта
  objdir=$(_acc_objdir "$repo") && [ -d "$objdir" ] || _acc_reject INTERNAL "репо проекта не найден"
  hgit init --bare -q "$R" >/dev/null 2>&1 || _acc_reject INTERNAL "не создан временный репо"
  printf '%s\n' "$objdir" >"$R/objects/info/alternates" || _acc_reject INTERNAL "не записан alternates"
  hgit -C "$R" cat-file -e "$base^{commit}" >/dev/null 2>&1 || _acc_reject BASE_MISSING "base нет в репо проекта"

  hgit -C "$R" bundle verify "$bundle" >"$S/verify.out" 2>&1 ||
    _acc_reject BUNDLE_VERIFY "git bundle verify отказал (нет prerequisite или повреждён)"
  # git 2.43 не делает fsck при fetch из bundle (проверено в kit-base), поэтому пакет из bundle (всё после шапки)
  # распаковывается сам: index-pack --strict проверяет только объекты этого пакета и связи от них (объекты проекта
  # через alternates не проверяются: старые репо с zeroPaddedFilemode и т. п. не дают ложного отказа).
  hdrbytes=$(printf '%s' "$hdr" | wc -c) || _acc_reject INTERNAL "не посчитана длина шапки"
  tail -c +$((hdrbytes + 1)) "$bundle" >"$S/pack" 2>/dev/null || _acc_reject INTERNAL "пакет bundle не выделен"
  hgit -C "$R" index-pack --stdin --fix-thin --strict <"$S/pack" >"$S/idx.out" 2>&1 ||
    _acc_reject BUNDLE_FSCK "пакет bundle не прошёл index-pack --strict (объекты повреждены или не проходят проверку)"
  rm -f "$S/pack"
  hgit -C "$R" cat-file -e "$ref_sha^{commit}" >/dev/null 2>&1 || _acc_reject BUNDLE_FSCK "tip из шапки не коммит или его нет"
  hgit -C "$R" update-ref "refs/kit/$id" "$ref_sha" >/dev/null 2>&1 || _acc_reject INTERNAL "не создана ссылка refs/kit"
  tip=$(hgit -C "$R" rev-parse --verify -q "refs/kit/$id^{commit}") || _acc_reject BUNDLE_FSCK "tip не коммит"
  [ "$tip" = "$ref_sha" ] || _acc_reject BUNDLE_HEADER "tip не совпал со ссылкой в шапке"

  # 3. Есть новые коммиты, tip — потомок base, prerequisite ровно base, слияний нет
  [ "$tip" != "$base" ] || _acc_reject NO_COMMITS "в ветке нет новых коммитов"
  hgit -C "$R" merge-base --is-ancestor "$base" "$tip" >/dev/null 2>&1 ||
    _acc_reject NOT_DESCENDANT "tip не потомок base (история переписана)"
  [ "$nprereq" -eq 1 ] && [ "$prereq_sha" = "$base" ] ||
    _acc_reject BUNDLE_PREREQ "prerequisite bundle должна быть ровно base"
  hgit -C "$R" rev-list --reverse "$base..$tip" >"$S/commits" 2>/dev/null || _acc_reject INTERNAL "rev-list не выполнен"
  [ -s "$S/commits" ] || _acc_reject NO_COMMITS "в ветке нет новых коммитов"
  _acc_merge_commits "$R" "$base..$tip" "$S/merges" || _acc_reject INTERNAL "rev-list не выполнен"
  [ ! -s "$S/merges" ] || _acc_reject MERGE_COMMIT "в ветке есть коммит-слияние"
  # пределы числа коммитов и объектов — до построчных проверок (каждая запускает отдельные процессы)
  cnt=$(wc -l <"$S/commits") || _acc_reject INTERNAL "не посчитаны коммиты"
  [ $((cnt)) -le "$KIT_MAX_COMMITS" ] || _acc_reject TOO_MANY_COMMITS "новых коммитов больше KIT_MAX_COMMITS"
  hgit -C "$R" rev-list --objects "$tip" "^$base" >"$S/objs.raw" 2>/dev/null || _acc_reject INTERNAL "rev-list --objects не выполнен"
  cnt=$(wc -l <"$S/objs.raw") || _acc_reject INTERNAL "не посчитаны объекты"
  [ $((cnt)) -le "$KIT_MAX_OBJECTS" ] || _acc_reject TOO_MANY_OBJECTS "новых объектов больше KIT_MAX_OBJECTS"

  # 4. Автор и коммиттер каждого нового коммита — ровно KIT_GIT_AUTHOR
  local re='^(.*) [0-9]+ [+-][0-9]{4}$' na nc a cm
  while IFS= read -r c; do
    meta=$(hgit -C "$R" cat-file commit "$c" 2>/dev/null) || _acc_reject INTERNAL "коммит не читается"
    na=0 nc=0 a="" cm=""
    while IFS= read -r line; do
      [ -n "$line" ] || break
      case "$line" in
        'author '*) na=$((na + 1)); if [[ ${line#author } =~ $re ]]; then a=${BASH_REMATCH[1]}; else a="?"; fi ;;
        'committer '*) nc=$((nc + 1)); if [[ ${line#committer } =~ $re ]]; then cm=${BASH_REMATCH[1]}; else cm="?"; fi ;;
      esac
    done <<<"$meta"
    _acc_encoding_in_commit <<<"$meta" && _acc_reject COMMIT_ENCODING "в коммите заголовок encoding" "${c%"${c#????????}"}"
    # «na -eq 1» тестом не достижим: коммит с двумя author или без author отвергает index-pack --strict (BUNDLE_FSCK) раньше;
    # проверка оставлена как страховка (см. TECH_DEBT.md)
    [ "$na" -eq 1 ] && [ "$a" = "$KIT_GIT_AUTHOR" ] || _acc_reject AUTHOR "автор коммита не KIT_GIT_AUTHOR" "${c%"${c#????????}"}"
    [ "$nc" -eq 1 ] && [ "$cm" = "$KIT_GIT_AUTHOR" ] || _acc_reject COMMITTER "коммиттер коммита не KIT_GIT_AUTHOR" "${c%"${c#????????}"}"
  done <"$S/commits"

  # 4а. Трейлер Co-Authored-By в сообщении коммита (AGENTS.md запрещает)
  while IFS= read -r c; do
    hgit -C "$R" cat-file commit "$c" 2>/dev/null | _acc_coauthor_in_commit &&
      _acc_reject CO_AUTHOR_TRAILER "в сообщении коммита трейлер Co-Authored-By" "${c%"${c#????????}"}"
  done <"$S/commits"

  # 5. Размер ветки (все новые объекты в распакованном виде)
  cut -d' ' -f1 "$S/objs.raw" >"$S/objs"
  hgit -C "$R" cat-file --batch-check='%(objecttype) %(objectname) %(objectsize)' <"$S/objs" >"$S/objs.info" 2>/dev/null ||
    _acc_reject INTERNAL "cat-file --batch-check не выполнен"
  if _acc_grep -q ' missing$' "$S/objs.info"; then _acc_reject BUNDLE_FSCK "в ветке не хватает объектов"; fi
  cnt=$(awk '{s += $3} END {printf "%.0f", s}' "$S/objs.info") || _acc_reject INTERNAL "сумма размеров не посчитана"
  [ "$cnt" -le "$max_branch" ] || _acc_reject BRANCH_TOO_BIG "ветка в распакованном виде больше KIT_MAX_BRANCH_MB"
  # размер каждого блоба
  while read -r tok c n; do
    [ "$tok" = "blob" ] || continue
    [ "$n" -le "$max_file" ] || _acc_reject FILE_TOO_BIG "есть файл больше KIT_MAX_FILE_KB"
  done <"$S/objs.info"

  # 6. Изменения по каждому коммиту: пути, режимы
  : >"$S/changes"
  # предел суммарного числа записей (вывод -z: на запись два NUL-поля, заголовок и путь) — до построчного цикла ниже,
  # где каждая запись стоит нескольких процессов; считается по выводу каждого коммита одним tr|wc
  local nent=0 ncur
  while IFS= read -r c; do
    hgit -C "$R" diff-tree -r -t -z --no-renames --no-commit-id --raw --no-abbrev --no-ext-diff --no-textconv "$c" >"$S/change.one" 2>/dev/null ||
      _acc_reject INTERNAL "diff-tree не выполнен"
    ncur=$(LC_ALL=C tr -cd '\000' <"$S/change.one" | wc -c) || _acc_reject INTERNAL "не посчитаны записи diff-tree"
    nent=$((nent + $((ncur)) / 2))
    [ "$nent" -le "$KIT_MAX_DIFF_ENTRIES" ] || _acc_reject TOO_MANY_DIFF_ENTRIES "записей diff-tree больше KIT_MAX_DIFF_ENTRIES"
    cat "$S/change.one" >>"$S/changes" || _acc_reject INTERNAL "не записаны изменения"
  done <"$S/commits"
  : >"$S/signals"
  _acc_bidi_patterns "$S/bidi.pat"
  _acc_invisible_patterns "$S/invis.pat"
  if _acc_grep -aFq -f "$S/bidi.pat" "$S/changes"; then _acc_reject BIDI_CHAR "в пути есть bidi-символ"; fi
  # теневой сигнал: невидимый знак в пути (на практике путь потом отвергается PATH_NON_ASCII; новых отказов сигнал не добавляет)
  if _acc_grep -aFq -f "$S/invis.pat" "$S/changes"; then _acc_signal INVISIBLE_CHAR; fi
  nm=""
  : >"$S/paths"
  # -t: записи деревьев (в т. ч. ссылки на пустое поддерево, у которого нет блобов) тоже дают путь и проходят все проверки;
  # вывод diff-tree -z разбирается строго по позиции: «:режимы…» (заголовок), затем ровно один путь (--no-renames);
  # путь может начинаться с «:», поэтому первый символ данных ничего не решает
  while IFS= read -r -d '' hdrrec; do
    IFS= read -r -d '' tok || _acc_reject INTERNAL "вывод diff-tree оборван"
    case "$hdrrec" in :*) ;; *) _acc_reject INTERNAL "вывод diff-tree не разобран" ;; esac
    read -r _ nm _ <<<"${hdrrec#:}"
    if _acc_path_non_ascii "$tok"; then _acc_reject PATH_NON_ASCII "путь не из печатного ASCII"; fi
    printf '%s\n' "$tok" >>"$S/paths" # путь без перевода строки (проверено выше: только печатный ASCII)
    if _acc_autorun_path "$tok"; then _acc_signal AUTORUN_FILES_TOUCHED; fi
    _acc_ci_shadow_path "$tok"
    _acc_path_code "$tok"
    [ -z "$ACC_PCODE" ] || _acc_reject "$ACC_PCODE" "запрещённый путь" "$tok"
    _acc_mode_code "$nm"
    case "$ACC_MCODE" in
      SYMLINK) _acc_reject SYMLINK "в ветке символическая ссылка" "$tok" ;;
      SUBMODULE) _acc_reject SUBMODULE "в ветке подмодуль" "$tok" ;;
    esac
  done <"$S/changes"

  # 7. Содержимое новых блобов и коммитов: токены, значения секретов, bidi; невидимые знаки — только сигнал INVISIBLE_CHAR
  _acc_token_patterns "$S/tok.re"
  _acc_collect_secrets "$S/secrets.pat" || _acc_reject CONFIG "не прочитаны секреты kit (нужен jq для JSON-файлов входа)"
  # пути файлов — те же два поиска, что и по содержимому
  if _acc_grep -aEq -f "$S/tok.re" "$S/paths"; then _acc_reject TOKEN_PATTERN "в пути файла есть строка, похожая на токен"; fi
  if [ -s "$S/secrets.pat" ] && _acc_grep -aFq -f "$S/secrets.pat" "$S/paths"; then
    _acc_reject SECRET_VALUE "в пути файла есть настоящее значение секрета kit"
  fi
  awk '$1 == "blob" || $1 == "commit" {print $2}' "$S/objs.info" >"$S/content.list"
  hgit -C "$R" cat-file --batch <"$S/content.list" >"$S/stream" 2>/dev/null || _acc_reject INTERNAL "cat-file --batch не выполнен"
  if _acc_grep -aEq -f "$S/tok.re" "$S/stream"; then _acc_reject TOKEN_PATTERN "в ветке есть строка, похожая на токен"; fi
  if [ -s "$S/secrets.pat" ] && _acc_grep -aFq -f "$S/secrets.pat" "$S/stream"; then
    _acc_reject SECRET_VALUE "в ветке есть настоящее значение секрета kit"
  fi
  while read -r tok c n; do
    case "$tok" in blob | commit) ;; *) continue ;; esac
    hgit -C "$R" cat-file "$tok" "$c" >"$S/obj" 2>/dev/null || _acc_reject INTERNAL "объект не читается"
    if [ "$tok" = "blob" ]; then
      # как git: NUL в первых 8000 байтах — двоичный файл, bidi в нём не ищем
      if _acc_blob_binary "$S/obj"; then continue; fi
    fi
    if _acc_grep -aFq -f "$S/bidi.pat" "$S/obj"; then _acc_reject BIDI_CHAR "в содержимом или сообщении коммита есть bidi-символ"; fi
    if ! _acc_grep -Fxq INVISIBLE_CHAR "$S/signals" && _acc_grep -aFq -f "$S/invis.pat" "$S/obj"; then _acc_signal INVISIBLE_CHAR; fi
  done <"$S/objs.info"

  # 8. Раздел «## Harness» в AGENTS.md не меняется
  if [ "$(_acc_harness "$R" "$base")" != "$(_acc_harness "$R" "$tip")" ]; then
    _acc_reject HARNESS_EDIT "изменён раздел ## Harness в AGENTS.md"
  fi

  # 9. Теневой сигнал TESTS_REDUCED (после всех проверок отказа: при отказе сигналов не остаётся)
  _acc_tests_reduced "$R" "$base" "$tip" "$taskrel"

  cp "$S/signals" "$W/signals" 2>/dev/null || : >"$W/signals"
  : >"$W/ok" || _acc_reject INTERNAL "не записан признак приёма"
  printf 'ACCEPT_OK %s\n' "$tip"
  return 0
}

# ---------------------------------------------------------------------------
# Скрипт самопроверки: правила приёма по содержимому ветки, без секретов kit
# ---------------------------------------------------------------------------
# accept_selfcheck_script <выходной-файл>: пишет самостоятельный bash-скрипт «selfcheck.sh <репо> <base-sha>», который
# проверяет коммиты base..HEAD по тем же правилам, что приём на хосте (кроме SECRET_VALUE, bundle, автора/коммиттера,
# размеров и лимитов). Тела функций правил берутся из этого файла через declare -f, шаблоны токенов и bidi — из
# _acc_token_patterns/_acc_bidi_patterns в момент генерации: второй копии правил нет. Значения секретов и kit.env в
# скрипт не попадают; KIT_ROOT не нужен. Ошибка записи — код 1; файл получает права 0755.
# shellcheck disable=SC2016  # в printf — текст генерируемого скрипта, не раскрывается здесь
accept_selfcheck_script() { # <выходной-файл>
  local out="${1:-}" d line codes
  if [ -z "$out" ]; then
    printf 'accept_selfcheck_script: нужен выходной файл\n' >&2
    return 1
  fi
  d=$(mktemp -d "${TMPDIR:-/tmp}/selfcheck-gen.XXXXXX") || return 1
  _acc_token_patterns "$d/tok.re" && _acc_bidi_patterns "$d/bidi.pat" || {
    rm -rf "$d"
    return 1
  }
  {
    printf '#!/usr/bin/env bash\n'
    printf '# Самопроверка правил приёма ветки (сгенерировано kit: accept_selfcheck_script). Не редактировать.\n'
    printf '# shellcheck disable=SC2317,SC2206  # SC2317: вызовы косвенные (_sc_records); SC2206: намеренное разбиение пути по «/» в _acc_path_code\n'
    printf '# Использование: selfcheck.sh <репо> <base-sha>. Вывод: SELFCHECK OK (код 0) или строки SELFCHECK FAIL <КОД>: ... (код 1);\n'
    printf '# ошибка самого скрипта — SELFCHECK ERROR в stderr, код 2. Нужны только bash, git, grep, awk, sed, coreutils.\n'
    declare -f hgit _acc_san _acc_hex40 _acc_grep _acc_merge_commits _acc_path_code _acc_harness \
      _acc_coauthor_in_commit _acc_encoding_in_commit _acc_path_non_ascii _acc_mode_code _acc_blob_binary
    printf '_sc_token_patterns() {\n  cat >"$1" <<'"'"'SELFCHECK_TOKENS_END'"'"'\n'
    cat "$d/tok.re"
    printf 'SELFCHECK_TOKENS_END\n}\n'
    printf '_sc_bidi_patterns() {\n  {\n'
    while IFS= read -r line; do
      codes=$(printf '%s' "$line" | od -An -v -to1 | tr -d '\n' | sed 's/ /\\/g')
      printf '    printf '"'"'%s\\n'"'"'\n' "$codes"
    done <"$d/bidi.pat"
    printf '  } >"$1"\n}\n'
    cat <<'SELFCHECK_DRIVER_END'
# Ошибка самого скрипта (в приёме на этом месте отказ INTERNAL): код 2.
_acc_reject() { # <КОД> <причина>
  printf 'SELFCHECK ERROR %s: %s\n' "$1" "$2" >&2
  exit 2
}

# Общие с приёмом функции вызывают cut, tr, awk, head, sed, wc в конвейерах и в $(...): сбой такой команды они не видят
# (приём их не меняет). В скрипте эти команды обёрнуты: код не 0 — метка в $W/cmd.fail; перед итогом метка даёт код 2.
_sc_guard() { # <команда> <аргументы…>
  local c="$1" rc=0
  shift
  command "$c" "$@" || rc=$?
  [ "$rc" -eq 0 ] || { [ -z "${W:-}" ] || : >"$W/cmd.fail"; }
  return "$rc"
}
cut() { _sc_guard cut "$@"; }
tr() { _sc_guard tr "$@"; }
awk() { _sc_guard awk "$@"; }
head() { _sc_guard head "$@"; }
sed() { _sc_guard sed "$@"; }
wc() { _sc_guard wc "$@"; }

_sc_clean() { [ -z "${W:-}" ] || rm -rf "$W"; }

# Условие в текущей оболочке: код 0 и 1 — как есть, больше 1 (сбой команды) — ошибка скрипта, а не «нет».
_sc_test() { # <команда…>
  local rc=0
  "$@" || rc=$?
  [ "$rc" -le 1 ] || _acc_reject INTERNAL "команда проверки завершилась с ошибкой"
  [ "$rc" -eq 0 ]
}

# Описание пути без токена в SC_DESC: путь, похожий на токен, заменяется сообщением; иначе — _acc_san.
# Данные идут через файлы, а не через конвейер или $(...): отказ _acc_grep должен завершать сам скрипт, а не подоболочку.
_sc_pdesc() { # <путь> <коммит8>
  local s
  s=$(_acc_san "$1")
  printf '%s\n' "$1" >"$W/pd.raw" || _acc_reject INTERNAL "не записан файл описания пути"
  printf '%s\n' "$s" >"$W/pd.san" || _acc_reject INTERNAL "не записан файл описания пути"
  if _acc_grep -aEq -f "$W/tok.re" "$W/pd.raw" || _acc_grep -aEq -f "$W/tok.re" "$W/pd.san"; then
    SC_DESC="<путь скрыт, коммит $2>"
  else
    SC_DESC=$s
  fi
}

# Строка нарушения в файл этапа: _sc_fail <этап> <КОД> <причина> <деталь>
_sc_fail() {
  printf 'SELFCHECK FAIL %s: %s (%s)\n' "$2" "$3" "$4" >>"$W/out.$1" || _acc_reject INTERNAL "не записана строка FAIL"
}

# Разбор вывода diff-tree -z по позиции, как в приёме: «:режимы…» (заголовок), затем ровно один путь.
# Для каждой записи вызывает <функцию> <коммит8> <новый режим> <новый sha> <путь>.
_sc_records() { # <функция>
  local fn="$1" f c8 i=0 hdrrec tok nm nsha om osha st
  while IFS= read -r c8; do
    i=$((i + 1))
    f="$W/change.$i"
    while IFS= read -r -d '' hdrrec; do
      IFS= read -r -d '' tok || _acc_reject INTERNAL "вывод diff-tree оборван"
      case "$hdrrec" in :*) ;; *) _acc_reject INTERNAL "вывод diff-tree не разобран" ;; esac
      read -r om nm osha nsha st <<<"${hdrrec#:}"
      : "$om" "$osha" "$st"
      "$fn" "$c8" "$nm" "$nsha" "$tok"
    done <"$f"
  done <"$W/commits8"
}

_sc_rec_main() { # <коммит8> <режим> <sha> <путь>
  local c8="$1" nm="$2" nsha="$3" p="$4" desc
  _sc_pdesc "$p" "$c8"
  desc=$SC_DESC
  case "$nsha" in
    *[!0]*) printf '%s\t%s\n' "$nsha" "$desc" >>"$W/blobpath" || _acc_reject INTERNAL "не записан список путей блобов" ;;
  esac
  printf '%s' "$p" >"$W/p.raw" || _acc_reject INTERNAL "не записан файл пути"
  if [ "$BIDI_HIT" -eq 1 ] && _acc_grep -aFq -f "$W/bidi.pat" "$W/p.raw"; then
    _sc_fail 3 BIDI_CHAR "в пути есть bidi-символ" "$desc"
    return 0
  fi
  if _acc_path_non_ascii "$p"; then
    _sc_fail 4 PATH_NON_ASCII "путь не из печатного ASCII" "$desc"
    return 0
  fi
  _acc_path_code "$p"
  if [ -n "$ACC_PCODE" ]; then
    _sc_fail 4 "$ACC_PCODE" "запрещённый путь" "$desc"
    return 0
  fi
  _acc_mode_code "$nm"
  case "$ACC_MCODE" in
    SYMLINK) _sc_fail 4 SYMLINK "в ветке символическая ссылка" "$desc" ;;
    SUBMODULE) _sc_fail 4 SUBMODULE "в ветке подмодуль" "$desc" ;;
  esac
}

_sc_rec_token() { # <коммит8> <режим> <sha> <путь>
  printf '%s\n' "$4" >"$W/p.raw" || _acc_reject INTERNAL "не записан файл пути"
  if _acc_grep -aEq -f "$W/tok.re" "$W/p.raw"; then
    _sc_pdesc "$4" "$1"
    _sc_fail 5 TOKEN_PATTERN "в пути файла есть строка, похожая на токен" "$SC_DESC"
  fi
}

# Номера строк объекта, где есть совпадение с шаблонами (сами строки не печатаются), через запятую, не больше 5, — в SC_LINES.
# Код grep больше 1 — ошибка скрипта.
_sc_lines() { # <файл> <файл шаблонов> <флаги grep>
  local rc=0
  grep -an"$3" -f "$2" "$1" >"$W/lines.raw" 2>/dev/null || rc=$?
  [ "$rc" -le 1 ] || _acc_reject INTERNAL "grep завершился с ошибкой"
  head -n 5 "$W/lines.raw" >"$W/lines.h" || _acc_reject INTERNAL "head не выполнен"
  cut -d: -f1 "$W/lines.h" >"$W/lines.n" || _acc_reject INTERNAL "cut не выполнен"
  tr '\n' ',' <"$W/lines.n" >"$W/lines.t" || _acc_reject INTERNAL "tr не выполнен"
  sed 's/,$//' "$W/lines.t" >"$W/lines.s" || _acc_reject INTERNAL "sed не выполнен"
  SC_LINES=$(<"$W/lines.s")
}

# Описание блоба в SC_BDESC (не через $(...): отказ должен завершать сам скрипт).
_sc_blob_desc() { # <sha>
  local d
  awk -F'\t' -v s="$1" '$1 == s {print $2; exit}' "$W/blobpath" >"$W/bd.out" || _acc_reject INTERNAL "awk не выполнен"
  d=$(<"$W/bd.out")
  if [ -n "$d" ]; then SC_BDESC=$d; else SC_BDESC="<блоб ${1%"${1#????????}"}>"; fi
}

# Корневые AGENTS.md ревизии (любой регистр имени) читаются: ls-tree -z и каждый cat-file blob — код 0, иначе INTERNAL.
_sc_harness_readable() { # <репо> <ревизия>
  local rec sha had=0
  hgit -C "$1" ls-tree -z "$2" >"$W/lst" 2>/dev/null || _acc_reject INTERNAL "ls-tree не выполнен"
  shopt -q nocasematch && had=1
  shopt -s nocasematch
  while IFS= read -r -d '' rec; do
    case "${rec#*$'\t'}" in
      AGENTS.md)
        read -r _ _ sha _ <<<"${rec%%$'\t'*}"
        hgit -C "$1" cat-file blob "$sha" >"$W/lst.blob" 2>/dev/null || _acc_reject INTERNAL "AGENTS.md не читается"
        ;;
    esac
  done <"$W/lst"
  [ "$had" -eq 1 ] || shopt -u nocasematch
  return 0
}

_sc_main() { # <репо> <base>
  local repo="$1" base="$2" tip c c8 i sha type lines stage
  _acc_hex40 "$base" || { printf 'SELFCHECK ERROR BAD_ARGS: base должен быть 40 hex\n' >&2; exit 2; }
  [ -d "$repo" ] && hgit -C "$repo" rev-parse --git-dir >/dev/null 2>&1 ||
    { printf 'SELFCHECK ERROR BAD_ARGS: %s не git-репозиторий\n' "$(_acc_san "$repo")" >&2; exit 2; }
  hgit -C "$repo" cat-file -e "$base^{commit}" >/dev/null 2>&1 ||
    { printf 'SELFCHECK ERROR BAD_ARGS: base не коммит этого репо\n' >&2; exit 2; }
  tip=$(hgit -C "$repo" rev-parse --verify -q 'HEAD^{commit}' 2>/dev/null) ||
    { printf 'SELFCHECK ERROR BAD_ARGS: у репо нет HEAD\n' >&2; exit 2; }
  hgit -C "$repo" merge-base --is-ancestor "$base" "$tip" >/dev/null 2>&1 ||
    { printf 'SELFCHECK ERROR NOT_DESCENDANT: base не предок HEAD\n' >&2; exit 2; }

  W=$(mktemp -d "${TMPDIR:-/tmp}/selfcheck.XXXXXX") || { printf 'SELFCHECK ERROR INTERNAL: нет временной папки\n' >&2; exit 2; }
  trap _sc_clean EXIT
  trap 'exit 2' INT TERM HUP
  _sc_token_patterns "$W/tok.re" || _acc_reject INTERNAL "не записаны шаблоны токенов"
  _sc_bidi_patterns "$W/bidi.pat" || _acc_reject INTERNAL "не записаны шаблоны bidi"
  : >"$W/blobpath" || _acc_reject INTERNAL "не создан файл списка путей"
  : >"$W/changes" || _acc_reject INTERNAL "не создан файл изменений"

  hgit -C "$repo" rev-list --reverse "$base..$tip" >"$W/commits" 2>/dev/null || _acc_reject INTERNAL "rev-list не выполнен"
  if [ ! -s "$W/commits" ]; then
    printf 'SELFCHECK OK\n'
    return 0
  fi
  while IFS= read -r c; do printf '%s\n' "${c%"${c#????????}"}"; done <"$W/commits" >"$W/commits8" ||
    _acc_reject INTERNAL "не записан список коротких sha"

  # MERGE_COMMIT
  _acc_merge_commits "$repo" "$base..$tip" "$W/merges" || _acc_reject INTERNAL "rev-list не выполнен"
  while IFS= read -r c; do
    _sc_fail 0 MERGE_COMMIT "в ветке есть коммит-слияние" "коммит ${c%"${c#????????}"}"
  done <"$W/merges"

  # COMMIT_ENCODING, CO_AUTHOR_TRAILER; коммиты целиком — в файлы для поиска токенов и bidi
  i=0
  while IFS= read -r c; do
    i=$((i + 1))
    c8=${c%"${c#????????}"}
    hgit -C "$repo" cat-file commit "$c" >"$W/commit.$i" 2>/dev/null || _acc_reject INTERNAL "коммит не читается"
    if _sc_test _acc_encoding_in_commit <"$W/commit.$i"; then
      _sc_fail 1 COMMIT_ENCODING "в коммите заголовок encoding" "коммит $c8"
    fi
    if _sc_test _acc_coauthor_in_commit <"$W/commit.$i"; then
      _sc_fail 2 CO_AUTHOR_TRAILER "в сообщении коммита трейлер Co-Authored-By" "коммит $c8"
    fi
  done <"$W/commits"

  # изменения по каждому коммиту
  i=0
  while IFS= read -r c; do
    i=$((i + 1))
    c8=${c%"${c#????????}"}
    hgit -C "$repo" diff-tree -r -t -z --no-renames --no-commit-id --raw --no-abbrev --no-ext-diff --no-textconv "$c" \
      >"$W/change.$i" 2>/dev/null || _acc_reject INTERNAL "diff-tree не выполнен"
    cat "$W/change.$i" >>"$W/changes" || _acc_reject INTERNAL "не записаны изменения"
  done <"$W/commits"
  BIDI_HIT=0
  if _acc_grep -aFq -f "$W/bidi.pat" "$W/changes"; then BIDI_HIT=1; fi
  _sc_records _sc_rec_main

  # TOKEN_PATTERN: пути, затем содержимое новых блобов и коммитов (по записям пути, объектам rev-list --objects)
  if _acc_grep -aEq -f "$W/tok.re" "$W/changes"; then _sc_records _sc_rec_token; fi
  hgit -C "$repo" rev-list --objects "$tip" "^$base" >"$W/objs.raw" 2>/dev/null || _acc_reject INTERNAL "rev-list --objects не выполнен"
  cut -d' ' -f1 "$W/objs.raw" >"$W/objs" || _acc_reject INTERNAL "cut не выполнен"
  hgit -C "$repo" cat-file --batch-check='%(objecttype) %(objectname)' <"$W/objs" >"$W/objs.info" 2>/dev/null ||
    _acc_reject INTERNAL "cat-file --batch-check не выполнен"
  awk '$1 == "blob" || $1 == "commit" {print $2}' "$W/objs.info" >"$W/content.list" || _acc_reject INTERNAL "awk не выполнен"
  hgit -C "$repo" cat-file --batch <"$W/content.list" >"$W/stream" 2>/dev/null || _acc_reject INTERNAL "cat-file --batch не выполнен"
  TOK_HIT=0
  BIDI_STREAM=0
  if _acc_grep -aEq -f "$W/tok.re" "$W/stream"; then TOK_HIT=1; fi
  if _acc_grep -aFq -f "$W/bidi.pat" "$W/stream"; then BIDI_STREAM=1; fi
  # блобы: этап 6 (токены) и 8 (bidi); коммиты: 7 и 8
  if [ "$TOK_HIT" -eq 1 ] || [ "$BIDI_STREAM" -eq 1 ]; then
    while read -r type sha; do
      [ "$type" = "blob" ] || continue
      hgit -C "$repo" cat-file blob "$sha" >"$W/obj" 2>/dev/null || _acc_reject INTERNAL "объект не читается"
      if [ "$TOK_HIT" -eq 1 ] && _acc_grep -aEq -f "$W/tok.re" "$W/obj"; then
        _sc_lines "$W/obj" "$W/tok.re" E
        lines=$SC_LINES
        _sc_blob_desc "$sha"
        _sc_fail 6 TOKEN_PATTERN "в файле есть строка, похожая на токен" "$SC_BDESC:$lines"
      fi
      if [ "$BIDI_STREAM" -eq 1 ] && ! _acc_blob_binary "$W/obj" && _acc_grep -aFq -f "$W/bidi.pat" "$W/obj"; then
        _sc_lines "$W/obj" "$W/bidi.pat" F
        lines=$SC_LINES
        _sc_blob_desc "$sha"
        _sc_fail 8 BIDI_CHAR "в содержимом файла есть bidi-символ" "$SC_BDESC:$lines"
      fi
    done <"$W/objs.info"
  fi
  i=0
  while IFS= read -r c; do
    i=$((i + 1))
    c8=${c%"${c#????????}"}
    if _acc_grep -aEq -f "$W/tok.re" "$W/commit.$i"; then
      _sc_fail 7 TOKEN_PATTERN "в объекте коммита есть строка, похожая на токен" "коммит $c8"
    fi
    if _acc_grep -aFq -f "$W/bidi.pat" "$W/commit.$i"; then
      _sc_fail 8 BIDI_CHAR "в сообщении коммита есть bidi-символ" "коммит $c8"
    fi
  done <"$W/commits"

  # HARNESS_EDIT
  # сбой git внутри _acc_harness даёт пустые равные строки: до сравнения каждая ревизия читается здесь, с проверкой кода
  _sc_harness_readable "$repo" "$base"
  _sc_harness_readable "$repo" "$tip"
  if [ "$(_acc_harness "$repo" "$base")" != "$(_acc_harness "$repo" "$tip")" ]; then
    _sc_fail 9 HARNESS_EDIT "изменён раздел ## Harness в AGENTS.md" "AGENTS.md"
  fi

  [ ! -e "$W/cmd.fail" ] || _acc_reject INTERNAL "команда в общей функции завершилась с ошибкой"
  : >"$W/all" || _acc_reject INTERNAL "не создан итоговый файл"
  for stage in 0 1 2 3 4 5 6 7 8 9; do
    if [ -f "$W/out.$stage" ]; then cat "$W/out.$stage" >>"$W/all" || _acc_reject INTERNAL "не прочитан файл этапа"; fi
  done
  if [ -s "$W/all" ]; then
    awk '!seen[$0]++' "$W/all" >"$W/final" || _acc_reject INTERNAL "awk не выполнен"
    cat "$W/final" || _acc_reject INTERNAL "не выведен итог"
    return 1
  fi
  printf 'SELFCHECK OK\n'
  return 0
}

umask 077
export LC_ALL=C
# репо в контейнере может принадлежать другому пользователю; hgit эти переменные не снимает
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=safe.directory GIT_CONFIG_VALUE_0='*'
W=""
if [ "${1:-}" = "--dump-patterns" ] && [ $# -eq 2 ]; then # служебный режим тестов: записать шаблоны в <папка>/tok.re и bidi.pat
  { _sc_token_patterns "$2/tok.re" && _sc_bidi_patterns "$2/bidi.pat"; } 2>/dev/null ||
    { printf 'SELFCHECK ERROR INTERNAL: не записаны шаблоны в %s\n' "$(_acc_san "$2")" >&2; exit 2; }
  exit 0
fi
if [ $# -ne 2 ]; then
  printf 'SELFCHECK ERROR BAD_ARGS: нужны два аргумента: <репо> <base-sha>\n' >&2
  exit 2
fi
_sc_main "$1" "$2"
exit $?
SELFCHECK_DRIVER_END
  } >"$out" || {
    rm -rf "$d"
    return 1
  }
  rm -rf "$d"
  chmod 755 "$out" || return 1
}

# ---------------------------------------------------------------------------
# bundle для try и публикация
# ---------------------------------------------------------------------------
_acc_accepted_repo() { # <id> <tip>: печатает путь к r.git, если там принятый tip
  local R
  R="$(_acc_workdir "$1")/r.git"
  [ -f "$(_acc_workdir "$1")/ok" ] || return 1
  [ "$(hgit -C "$R" rev-parse --verify -q "refs/kit/$1^{commit}" 2>/dev/null)" = "$2" ] || return 1
  printf '%s\n' "$R"
}

accept_make_try_bundle() { # <репо> <id> <base> <tip> <выходной файл>
  local repo="${1:-}" id="${2:-}" base="${3:-}" tip="${4:-}" out="${5:-}" R
  _acc_id_ok "$id" && _acc_hex40 "$base" && _acc_hex40 "$tip" && [ -n "$out" ] && [ -n "$repo" ] || {
    printf 'accept_make_try_bundle: неверные аргументы\n' >&2
    return 1
  }
  R=$(_acc_accepted_repo "$id" "$tip") || {
    printf 'accept_make_try_bundle: принятого результата нет (нужен accept_branch)\n' >&2
    return 1
  }
  hgit -C "$R" update-ref "refs/heads/agent/$id" "$tip" || return 1
  hgit -C "$R" bundle create -q "$out" "refs/heads/agent/$id" "^$base" >/dev/null 2>&1 || {
    printf 'accept_make_try_bundle: bundle не создан\n' >&2
    return 1
  }
}


# accept_make_next_base_bundle <id> <tip> <выходной-файл>: самодостаточный (полный, без prerequisite) bundle ветки принятого
# результата из r.git — вход следующего круга (рабочая копия = принятая ветка). Приём не меняет: это только упаковка
# уже принятого; сам результат следующего круга проходит приём заново по всему диапазону base0..tip.
accept_make_next_base_bundle() {
  local id="${1:-}" tip="${2:-}" out="${3:-}" R
  _acc_id_ok "$id" && _acc_hex40 "$tip" && [ -n "$out" ] || {
    printf 'accept_make_next_base_bundle: неверные аргументы\n' >&2
    return 1
  }
  R=$(_acc_accepted_repo "$id" "$tip") || {
    printf 'accept_make_next_base_bundle: принятого результата нет (нужен accept_branch)\n' >&2
    return 1
  }
  hgit -C "$R" update-ref "refs/heads/agent/$id" "$tip" || return 1
  hgit -C "$R" bundle create -q "$out" "refs/heads/agent/$id" >/dev/null 2>&1 || {
    printf 'accept_make_next_base_bundle: bundle не создан\n' >&2
    return 1
  }
}
accept_publish() { # <репо> <id> <tip>
  local repo="${1:-}" id="${2:-}" tip="${3:-}" R
  _acc_id_ok "$id" && _acc_hex40 "$tip" && [ -n "$repo" ] || {
    printf 'accept_publish: неверные аргументы\n' >&2
    return 1
  }
  R=$(_acc_accepted_repo "$id" "$tip") || {
    printf 'accept_publish: принятого результата нет (нужен accept_branch)\n' >&2
    return 1
  }
  hgit -C "$repo" fetch --no-tags --no-write-fetch-head -q "$R" "refs/kit/$id" >/dev/null 2>&1 || {
    printf 'accept_publish: объекты не перенесены\n' >&2
    return 1
  }
  printf 'start\nupdate refs/heads/agent/%s %s %s\ncommit\n' "$id" "$tip" "$ACCEPT_ZERO" |
    hgit -C "$repo" update-ref --stdin >/dev/null 2>&1 || {
    printf 'accept_publish: ссылка refs/heads/agent/%s не создана (уже есть?)\n' "$id" >&2
    return 1
  }
  rm -rf "$(_acc_workdir "$id")"
}

accept_discard() { # <id>
  _acc_id_ok "${1:-}" || return 1
  rm -rf "$(_acc_workdir "$1")"
}

accept_signals() { # <id>: сигнал-коды принятого результата (только коды)
  local f
  _acc_id_ok "${1:-}" || return 1
  f="$(_acc_workdir "$1")/signals"
  [ -f "$f" ] || return 0
  sort -u "$f" | tr '\n' ' ' | sed 's/ $//'
}
