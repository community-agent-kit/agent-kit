#!/usr/bin/env bash
# Проверки проекта без сети (задача 002, блок E). Подключается через source после lib/common.sh и lib/accept.sh.
# Совместимо с bash 3.2 и bash 5.
#
# kit_try <репо> <id> <bundle-принятого> <base>
#   Код 0 — зелёный. Иначе красный; в stdout одна короткая строка итога (читает run.sh, печатает в сводке).
#   Коды: 0 зелёный; 1 красный (команда проверок вернула не 0); 2 отказ до запуска (нет раздела Harness, плохие
#   аргументы, нет образа kit-try); 3 таймаут KIT_TASK_TIMEOUT; 4 сбой самого kit (контейнер, копирование).
#   <bundle-принятого> собирает хост (accept_make_try_bundle или cmd_try): коммиты base..ветка, не bundle агента.
#   Команда проверок берётся из раздела «## Harness» файла AGENTS.md в base (из репо на хосте), не из ветки агента.
#   Строка итога строится только самим kit: код выхода, имя причины и команда проверок из base (≤ 120 знаков).
#   Текст, который пишут проверки (код ветки агента), в итог не попадает. Если задана KIT_TRY_LOG (путь), туда
#   пишется хвост вывода проверок (печатный ASCII, \t, \n и кириллица UTF-8 без bidi и C1 — «_try_sanitize», ≤ 200 строк): run.sh кладёт файл в папку прогона
#   (state/runs/<id>/try.log), `./run.sh try` выводит его в stderr.
#   Какие строки считаются упавшими (недоверенный вывод проверок; отбор по байтам, регистр точный): строка, начинающаяся
#   с «FAIL» или «not ok», и итог «N failed» с N ≥ 1 («unit_x.sh: 12 passed, 1 failed»; между числом и «failed» один пробел,
#   после «failed» конец строки или знак не из [A-Za-z0-9_]; перебираются все вхождения: «0 failed, 2 failed» — упавшая).
#   Строки «PASS…», «ok …» и итоги «0 failed» не отбираются никогда, даже если в тексте есть FAIL или failed.
#   Пояснение: за каждой строкой «FAIL»/«not ok» идут до 5 следующих строк вывода (ожидалось/получено, код, сообщение).
#   Пояснение обрывается на строке «FAIL»/«not ok» (она начинает свой блок), «PASS», «ok …» и на любом итоге «N failed»;
#   пустые строки пропускаются (не считаются и не обрывают). У итога «N failed» пояснения нет.
#   Блок: «  упало: <строка>» и под ней строки пояснения с префиксом «    »; всего до 60 строк (первые; поздний итог после
#   длинной серии FAIL может не поместиться), текст строки (без префикса) — до 200 знаков, всё через «_try_sanitize».
#   Вывод проверок идёт в два места — хвост 16 КиБ (try.log) и отдельный файл отобранных строк (первые 60): так строка FAIL,
#   оказавшаяся в начале длинного вывода, не теряется. Метку «упавшая строка/пояснение» ставит только kit (первый байт записи).
#   Запасной блок: код проверок не 0 (красный или таймаут), а упавших строк нет — «  упало: тесты не назвали упавший
#   (таймаут | код N)» и под ней последние 20 строк вывода проверок (те же очистка и лимит 200 знаков, префикс «    »).
#   Пустого «упало» без объяснения не бывает. Код 2 (отказ до запуска), код 4 (сбой kit) и зелёный запуск блока не дают.
#   Единый блок: глобал TRY_FAILED_LINES (≤ 60 строк, строки уже с префиксами) читает run_try_stage_line (лог задания), тот же
#   текст лежит в «$KIT_TRY_LOG.failed» (если KIT_TRY_LOG задана; права 600; читает run_round_task — второй круг).
#   Устаревший .failed прошлого круга удаляется в начале каждого запуска.
#   При коде 1 или 3 kit_try после строки итога печатает в stderr заголовок «try: упавшие проверки (до 20 строк):» и первые
#   20 строк того же блока. Блок — вывод кода ветки (недоверенный): только stderr, не в строку итога, не в stdout, не в KIT_TRY_LOG.
#   Сигналы: docker start идёт в фоне, wait в цикле (kit_wait_pid); обработчик TERM/INT/HUP в run.sh убивает контейнер.
# Формат раздела: docs/harness-section.md.

TRY_CID=""
TRY_TMP=""
TRY_WD=""
TRY_START_PID=""
TRY_FAILED=""
TRY_FAILED_LINES=""

# try_harness_parse: читает AGENTS.md со stdin, печатает команду проверок. Нет или неверно — причина в stderr, код 1.
try_harness_parse() {
  local sect lines n cmd bad
  sect=$(LC_ALL=C awk '/^## Harness[ \t]*$/ {f=1; next} /^## / {f=0} f') || return 1
  lines=$(printf '%s\n' "$sect" | LC_ALL=C grep '^- проверки: ') || true
  if [ -z "$lines" ]; then
    # shellcheck disable=SC2016
    printf 'нет раздела ## Harness со строкой «- проверки: `команда`» в AGENTS.md базы (формат: docs/harness-section.md)\n' >&2
    return 1
  fi
  n=$(printf '%s\n' "$lines" | grep -c .)
  if [ "$n" -ne 1 ]; then
    printf 'в разделе ## Harness несколько строк «- проверки:» (нужна одна)\n' >&2
    return 1
  fi
  # shellcheck disable=SC2016
  cmd=$(printf '%s\n' "$lines" | LC_ALL=C sed -n 's/^- проверки: `\(.*\)`[ 	]*$/\1/p')
  if [ -z "$cmd" ]; then
    printf 'строка «- проверки:» должна содержать команду в обратных кавычках\n' >&2
    return 1
  fi
  case "$cmd" in *'`'*) printf 'в команде проверок нельзя обратные кавычки\n' >&2; return 1 ;; esac
  bad=$(printf '%s' "$cmd" | LC_ALL=C tr -d ' -~')
  if [ -n "$bad" ]; then
    printf 'команда проверок: только печатный ASCII\n' >&2
    return 1
  fi
  if [ "${#cmd}" -gt 500 ]; then
    printf 'команда проверок длиннее 500 знаков\n' >&2
    return 1
  fi
  printf '%s\n' "$cmd"
}

# try_harness_cmd <репо> <base-sha>: команда проверок из AGENTS.md коммита base (никогда из ветки).
try_harness_cmd() {
  local repo="$1" base="$2"
  _acc_hex40 "$base" || { printf 'try: base не sha\n' >&2; return 1; }
  if ! hgit -C "$repo" cat-file -e "$base:AGENTS.md" 2>/dev/null; then
    printf 'в базе нет файла AGENTS.md: у try нет раздела ## Harness\n' >&2
    return 1
  fi
  hgit -C "$repo" cat-file blob "$base:AGENTS.md" | head -c 262144 | try_harness_parse
}

# _try_sanitize: stdin → stdout. Оставляет только печатный ASCII, табуляцию, перевод строки и валидную кириллицу UTF-8
# (U+0400–U+04FF: ведущий байт 0xD0–0xD3 и один байт 0x80–0xBF); всё остальное — по одному «?» на байт. Так не проходят
# bidi (U+202A–202E, U+2066–2069, U+200E/F, U+061C), C1 (U+0080–009F, в т. ч. CSI U+009B), ESC и оборванные последовательности.
# NUL и CR удаляются. Между записями — перевод строки, после последней его нет. Побайтово (LC_ALL=C), awk есть на macOS и Linux.
_try_sanitize() {
  LC_ALL=C tr -d '\000\r' | LC_ALL=C awk '
    BEGIN { for (i = 1; i < 256; i++) o[sprintf("%c", i)] = i }
    {
      n = length($0); r = ""; i = 1
      while (i <= n) {
        c = substr($0, i, 1); k = o[c]
        if (k == 9 || (k >= 32 && k <= 126)) { r = r c }
        else if (k >= 208 && k <= 211 && i < n && o[substr($0, i + 1, 1)] >= 128 && o[substr($0, i + 1, 1)] <= 191) {
          r = r c substr($0, i + 1, 1); i++
        } else { r = r "?" }
        i++
      }
      if (NR > 1) printf "\n"
      printf "%s", r
    }'
}

# Печатный ASCII и кириллица, одна строка, ≤ N символов-байтов (недоверенный вывод проверок).
_try_line() { # <текст> [N]
  printf '%s' "$1" | _try_sanitize | tr '\n' ' ' | LC_ALL=C cut -c1-"${2:-120}" | _try_sanitize
}

# _try_failed_build <failed.raw>: stdout — готовый блок упавших. Запись файла — метка (T строка упавшего теста или итог,
# E пояснение; ставит awk конвейера _try_run) и текст. Очистка, первые 60 записей, текст ≤ 200 байт (после обрезки повторная
# очистка: осколок двухбайтной кириллицы на границе становится «?»), метка → префикс «  упало: » / «    ». Нет записей — пусто.
_try_failed_build() {
  _try_sanitize <"$1" 2>/dev/null | head -n 60 | LC_ALL=C awk '{ print substr($0, 1, 201) }' | _try_sanitize |
    LC_ALL=C awk '{ m = substr($0, 1, 1); t = substr($0, 2); if (m == "T") print "  упало: " t; else print "    " t }'
}

# _try_tail_block <лог> <причина>: запасной блок — «  упало: тесты не назвали упавший (<причина>)» и последние 20 строк
# вывода проверок (замыкающие пустые строки не считаются; очистка, ≤ 200 знаков, префикс «    »).
_try_tail_block() {
  printf '  упало: тесты не назвали упавший (%s)\n' "$2"
  _try_sanitize <"$1" 2>/dev/null | LC_ALL=C awk '{ a[NR] = $0; if ($0 != "") last = NR }
    END { s = last - 19; if (s < 1) s = 1; for (i = s; i <= last; i++) print a[i] }' |
    LC_ALL=C cut -c1-200 | _try_sanitize | LC_ALL=C sed 's/^/    /'
}

try_cleanup() {
  if [ -n "$TRY_CID" ]; then docker rm -f "$TRY_CID" >/dev/null 2>&1 || true; TRY_CID=""; fi
  if [ -n "$TRY_WD" ]; then run_watchdog_stop; TRY_WD=""; fi
  if [ -n "$TRY_TMP" ]; then rm -rf "$TRY_TMP"; TRY_TMP=""; fi
}

# Шаг «ci/ из базы» (задача 115): выполняется bash-ом в корне git-репо с веткой refs/heads/base, без аргументов; тот же текст
# идёт в TRY_SCRIPT и в тесты на хосте. Рабочий каталог ci/ (в т. ч. файл или симлинк с этим именем) убирается, затем, если в
# base ci — каталог, каждый его blob записывается как есть (git cat-file blob; симлинк — ln -s; режим 100755 — chmod +x, прочие
# права по umask): атрибуты и фильтры ветки (.gitattributes: eol, working-tree-encoding, ident) не применяются, версия git не
# важна. Gitlink (type commit) пропускается. Индекс и коммиты не меняются. Список файлов читается с -z (любые имена).
# Без ветки base — сообщение в stderr и код 1; ошибка записи — код 1. Внутри нет одинарных кавычек (текст вставляется в '...' TRY_SCRIPT).
# shellcheck disable=SC2016  # переменные раскрывает оболочка контейнера
TRY_CI_STEP='_tcs_b=$(git rev-parse -q --verify "refs/heads/base^{commit}") || { echo "try: нет ветки base" >&2; exit 1; }
rm -rf ci
if [ "$(git cat-file -t "$_tcs_b:ci" 2>/dev/null)" = tree ]; then
  _tcs_l="$(git rev-parse --git-dir)/tcs-ci.lst"
  git ls-tree -r -z "$_tcs_b" -- ci >"$_tcs_l" || exit 1
  _tcs_t=$(printf "\t")
  _tcs_n=0
  while IFS= read -r -d "" _tcs_r; do
    _tcs_m=${_tcs_r%% *}
    _tcs_x=${_tcs_r#* }
    _tcs_y=${_tcs_x%% *}
    _tcs_x=${_tcs_x#* }
    _tcs_s=${_tcs_x%%"$_tcs_t"*}
    _tcs_p=${_tcs_r#*"$_tcs_t"}
    [ "$_tcs_y" = commit ] && continue
    mkdir -p "${_tcs_p%/*}" || exit 1
    if [ "$_tcs_m" = 120000 ]; then
      ln -s -- "$(git cat-file blob "$_tcs_s")" "$_tcs_p" || exit 1
    else
      git cat-file blob "$_tcs_s" >"$_tcs_p" || exit 1
      if [ "$_tcs_m" = 100755 ]; then chmod +x "$_tcs_p" || exit 1; fi
    fi
    _tcs_n=$((_tcs_n + 1))
  done <"$_tcs_l"
  rm -f "$_tcs_l"
  echo "try: ci/ из базы $(printf "%.8s" "$_tcs_b") (файлов $_tcs_n)"
else
  echo "try: ci/ в базе нет — каталог ci/ ветки убран"
fi'

# Скрипт контейнера: фиксированный текст (не данные). Аргументы после имени: id, tip, срок, команда проверок, base.
# shellcheck disable=SC2016  # переменные раскрывает оболочка контейнера
TRY_SCRIPT='set -eu
mkdir -p /work/repo && cd /work/repo
git init -q .
git bundle unbundle /work/in/try.bundle >/dev/null
git update-ref refs/heads/base "$5"
git update-ref "refs/heads/agent/$1" "$2"
git symbolic-ref HEAD "refs/heads/agent/$1"
git reset -q --hard
'"$TRY_CI_STEP"'
git config user.name kit-try
git config user.email kit-try@localhost
exec timeout -k 10s "$3" bash -c "$4"'

# _try_run: итог — в TRY_NOTE (одна строка), код — возвращаемый. Не печатает (чтобы cleanup видел глобальные TRY_*).
_try_run() { # <репо> <id> <bundle> <base>
  local repo="${1:-}" id="${2:-}" bundle="${3:-}" base="${4:-}" cmd err tip tmo secs T heads log rcf rc agent fraw rc_to failed=""
  TRY_NOTE=""
  TRY_FAILED=""
  TRY_FAILED_LINES=""
  if [ -n "${KIT_TRY_LOG:-}" ]; then rm -f "$KIT_TRY_LOG.failed"; fi
  _acc_id_ok "$id" && _acc_hex40 "$base" && [ -n "$repo" ] && [ -d "$repo" ] && [ -f "$bundle" ] || {
    TRY_NOTE="отказ: неверные аргументы try"
    return 2
  }
  mkdir -p "$KIT_ROOT/.tmp"
  TRY_TMP="$KIT_ROOT/.tmp/try-$id.d"
  rm -rf "$TRY_TMP"
  mkdir -p "$TRY_TMP" || { TRY_NOTE="сбой: не создана временная папка"; return 4; }
  err="$TRY_TMP/err"
  if ! cmd=$(try_harness_cmd "$repo" "$base" 2>"$err"); then
    TRY_NOTE="отказ: $(_try_line "$(cat "$err")" 200)"
    return 2
  fi
  tmo="${KIT_TASK_TIMEOUT:-15m}"
  secs=$(run_secs "$tmo") || { TRY_NOTE="отказ: KIT_TASK_TIMEOUT: ожидается число с s, m или h"; return 2; }
  command -v docker >/dev/null 2>&1 || { TRY_NOTE="отказ: docker не найден"; return 2; }
  docker image inspect "$(container_image try x)" >/dev/null 2>&1 || {
    TRY_NOTE="отказ: нет образа $(container_image try x) (./run.sh build)"
    return 2
  }
  # Полный bundle (base и ветка): распаковка во временный bare-репо с alternates на объекты проекта.
  T="$TRY_TMP/t.git"
  hgit init -q --bare "$T" >/dev/null 2>&1 || { TRY_NOTE="сбой: bare-репо не создан"; return 4; }
  mkdir -p "$T/objects/info"
  _acc_objdir "$repo" >"$T/objects/info/alternates" || { TRY_NOTE="сбой: нет каталога объектов репо"; return 4; }
  heads=$(hgit -C "$T" bundle list-heads "$bundle" 2>/dev/null) || { TRY_NOTE="отказ: bundle не читается"; return 2; }
  [ "$(printf '%s\n' "$heads" | grep -c .)" -eq 1 ] || { TRY_NOTE="отказ: в bundle должна быть ровно одна ссылка"; return 2; }
  tip=${heads%% *}
  _acc_hex40 "$tip" || { TRY_NOTE="отказ: bundle: неверная ссылка"; return 2; }
  hgit -C "$T" bundle unbundle "$bundle" >/dev/null 2>&1 || { TRY_NOTE="сбой: bundle не распакован"; return 4; }
  hgit -C "$T" update-ref "refs/heads/agent/$id" "$tip" >/dev/null 2>&1 || { TRY_NOTE="сбой: ссылка ветки не создана"; return 4; }
  hgit -C "$T" update-ref refs/heads/base "$base" >/dev/null 2>&1 || { TRY_NOTE="сбой: base отсутствует в репозитории"; return 4; }
  mkdir -p "$TRY_TMP/stage/in"
  hgit -C "$T" bundle create -q "$TRY_TMP/stage/in/try.bundle" "refs/heads/agent/$id" refs/heads/base >/dev/null 2>&1 ||
    { TRY_NOTE="сбой: полный bundle не создан"; return 4; }
  # Контейнер: сеть none, лимиты шаблона (container_create), проверки идут без записи хоста и без сети.
  agent="${KIT_AGENTS%% *}" # метка kit.agent у try не используется; нужен допустимый агент для шаблона
  TRY_CID=$(container_create try "$agent" "$id" "" bash -c "$TRY_SCRIPT" kit-try "$id" "$tip" "$tmo" "$cmd" "$base" 2>"$err") ||
    { TRY_NOTE="сбой: контейнер не создан: $(_try_line "$(cat "$err")" 100)"; return 4; }
  copy_in "$TRY_CID" "$TRY_TMP/stage" /work in >/dev/null 2>&1 || { TRY_NOTE="сбой: копирование внутрь не удалось"; return 4; }
  log="$TRY_TMP/log"
  rcf="$TRY_TMP/rc"
  TRY_WD="$TRY_TMP/watchdog.flag"
  run_watchdog_start $((secs + 60)) "$TRY_CID" "$TRY_WD"
  # в фоне, чтобы TERM/INT/HUP обрабатывались сразу (trap оболочки не ждёт конца переднего плана)
  # Поток идёт дальше целиком; awk попутно пишет в failed.raw не более 60 записей «метка + текст ≤ 400 байт»: T — упавший тест
  # или итог «N failed» (N ≥ 1), E — пояснение (до 5 строк после FAIL/not ok; правила — в шапке файла). Отбор — как после
  # _try_sanitize: без CR и NUL; пустые строки пропускаются. Длина строки до awk ограничена (fold -b -w 65536): без \n awk держал бы
  # всю строку в памяти. Ни tee, ни head в ветке потока: они оборвали бы вывод проверок.
  fraw="$TRY_TMP/failed.raw"
  { docker start -a "$TRY_CID" 2>&1; echo "$?" >"$rcf"; } | LC_ALL=C tr -d '\000' | LC_ALL=C fold -b -w 65536 | LC_ALL=C awk -v f="$fraw" '
    # итог «N failed»: 1 — есть вхождение с N ≥ 1; 0 — только нулевые; -1 — нет (число слева от « failed» через один пробел)
    function fm(s,   p, i, c, nz, res, post) {
      res = -1
      while ((p = index(s, " failed")) > 0) {
        post = substr(s, p + 7, 1)
        if (p > 1 && substr(s, p - 1, 1) ~ /[0-9]/ && (post == "" || post !~ /[A-Za-z0-9_]/)) {
          nz = 0; i = p - 1
          while (i >= 1 && substr(s, i, 1) ~ /[0-9]/) { if (substr(s, i, 1) != "0") nz = 1; i-- }
          if (nz) return 1
          res = 0
        }
        s = substr(s, p + 7)
      }
      return res
    }
    function emit(m, t) { print m substr(t, 1, 400) >f; n++ }
    BEGIN { printf "" >f }
    { print
      if (n >= 60) next
      t = $0; gsub(/\r/, "", t)
      if (t == "") next
      if (t ~ /^FAIL/ || t ~ /^not ok/) { emit("T", t); ex = 5; next }
      if (t ~ /^PASS/ || t ~ /^ok /) { ex = 0; next }
      m = fm(t)
      if (m == 1) { emit("T", t); ex = 0 }
      else if (m == 0) ex = 0
      else if (ex > 0) { emit("E", t); ex-- }
    }
    END { close(f) }' | tail -c 16384 >"$log" &
  TRY_START_PID=$!
  kit_wait_pid "$TRY_START_PID"
  TRY_START_PID=""
  run_watchdog_stop
  rc=$(cat "$rcf" 2>/dev/null) || rc=""
  case "$rc" in '' | *[!0-9]*) rc=255 ;; esac
  if [ -n "${KIT_TRY_LOG:-}" ]; then
    { _try_sanitize <"$log" | tail -n 200; echo; } >"$KIT_TRY_LOG" 2>/dev/null || true
  fi
  if [ "$rc" -eq 0 ]; then
    TRY_NOTE="проверки зелёные: $(_try_line "$cmd" 80)"
    return 0
  fi
  # Красный или таймаут: единый блок (упавшие строки; нет их — запасной с причиной и хвостом 20 строк)
  if [ -e "$TRY_WD" ] || [ "$rc" -eq 124 ]; then rc_to=1; else rc_to=0; fi
  failed=$(_try_failed_build "$fraw") || true
  if [ -z "$failed" ]; then
    if [ "$rc_to" -eq 1 ]; then failed=$(_try_tail_block "$log" "таймаут"); else failed=$(_try_tail_block "$log" "код $rc"); fi
  fi
  TRY_FAILED_LINES="$failed"
  TRY_FAILED=$(printf '%s\n' "$failed" | head -n 20) || true
  if [ -n "${KIT_TRY_LOG:-}" ]; then (umask 077; printf '%s\n' "$failed" >"$KIT_TRY_LOG.failed") 2>/dev/null || true; fi
  if [ "$rc_to" -eq 1 ]; then
    TRY_NOTE="таймаут проверок (KIT_TASK_TIMEOUT=$tmo)"
    return 3
  fi
  TRY_NOTE="проверки красные (код $rc): $(_try_line "$cmd" 120)"
  return 1
}

kit_try() { # <репо> <id> <bundle> <base>
  local rc=0
  TRY_NOTE=""
  TRY_FAILED=""
  # shellcheck disable=SC2034  # читает run_try_stage_line (lib/runner.sh)
  TRY_FAILED_LINES=""
  _try_run "$@" || rc=$?
  try_cleanup
  printf '%s\n' "$TRY_NOTE"
  if [ -n "$TRY_FAILED" ]; then printf 'try: упавшие проверки (до 20 строк):\n%s\n' "$TRY_FAILED" >&2; fi
  return "$rc"
}

# try_parse <аргументы try>: заполняет TP_REPO TP_BRANCH; нарушение — die. Имя ветки — латиница, цифры, . _ / -.
# shellcheck disable=SC2034  # TP_* читает cmd_try в run.sh
try_parse() {
  local n=0 a
  TP_REPO="" TP_BRANCH=""
  while [ $# -gt 0 ]; do
    a="$1"
    case "$a" in
      -*) die "неизвестный флаг: $a" ;;
      *)
        n=$((n + 1))
        case "$n" in 1) TP_REPO="$a" ;; 2) TP_BRANCH="$a" ;; *) die "лишний аргумент: $a" ;; esac ;;
    esac
    shift
  done
  [ "$n" -eq 2 ] || die "использование: ./run.sh try <путь-к-репо> <ветка>"
  printf '%s' "$TP_BRANCH" | LC_ALL=C grep -Eq '^[A-Za-z0-9][A-Za-z0-9._/-]{0,99}$' || die "ветка: латиница, цифры, . _ / - (до 100 знаков, не с «-» и не с «/»)"
  case "$TP_BRANCH" in *..* | */ | *.lock | */.* | *//*) die "ветка: недопустимое имя" ;; esac
}
