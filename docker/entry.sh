#!/bin/bash
# kit-entry: точка входа прогона внутри контейнера (не ENTRYPOINT образа; запускается командой контейнера).
# Использование: kit-entry <id> <base-sha> <таймаут> <автор git "Имя <почта>"> <агент> -- <команда агента...>
# Что делает: репозиторий из /work/in/base.bundle без remote -> ветка agent/<id> от base -> конфиги агентов не
# попадают в рабочую копию (sparse-checkout) -> вход агента -> агент под timeout -> инкрементный bundle в /work/out.
# Необязательный файл /work/in/origin (одна строка, 40 hex) — исходная база прогона. Он есть во втором круге, где base —
# принятая ветка прошлого круга: итоговый bundle строится от origin (^origin), а не от base, и приём на хосте проверяет весь
# диапазон origin..tip. Файл читается и проверяется до запуска агента (агент работает под тем же uid). Нет файла: origin = base.
# По таймауту агента (код 124, а после kill -k — 137) kit сам коммитит незакоммиченное дерево, кроме .tmp/ на любой глубине
# (сообщение «wip: run timed out», автор — KIT_GIT_AUTHOR), до сборки bundle; нет изменений — нет коммита.
# KIT_WORK_DIR — только для unit-тестов на хосте (рабочий каталог вместо /work); в контейнере не задаётся.
# Дедлайн прогона: если TMO разобран (число, Ns, Nm, Nh), перед запуском агента kit экспортирует KIT_DEADLINE (epoch, секунды)
# и пишет его в $W/in/deadline; kit-helper (agy) берёт остаток лимита оттуда. TMO не разобран — дедлайна нет, код не меняется.
# Код выхода: код агента (124 — таймаут); собственные отказы: 64 аргументы, 65 репозиторий (в т. ч. неверный origin), 66 вход.
# Вывод агента — в /work/out/events.jsonl. Всё из /work/out хост считает недоверенным.
# Только opencode: после агента (при любом коде, в том числе по таймауту) kit берёт sessionID из первого события, где он есть,
# и сохраняет `opencode session export <sessionID>` в /work/out/session.json (до 30 с). Ошибка экспорта код выхода не меняет;
# нет sessionID или экспорт не удался — файла нет.
set -u

fail() { exit "$1"; }

[ "$#" -ge 7 ] || fail 64
ID="$1"
BASE="$2"
TMO="$3"
AUTHOR="$4"
AGENT="$5"
[ "$6" = "--" ] || fail 64
shift 6

case "$ID" in '' | *[!a-z0-9]*) fail 64 ;; esac
case "$BASE" in '' | *[!0-9a-f]*) fail 64 ;; esac
[ "${#BASE}" -eq 40 ] || fail 64
case "$TMO" in '' | *[!0-9smh]*) fail 64 ;; esac
case "$AGENT" in agy | opencode) ;; *) fail 64 ;; esac
case "$AUTHOR" in *" <"*">") ;; *) fail 64 ;; esac
NAME=${AUTHOR%% <*}
MAIL=${AUTHOR#*<}
MAIL=${MAIL%>}
[ -n "$NAME" ] && [ -n "$MAIL" ] || fail 64

BR="agent/$ID"
W=${KIT_WORK_DIR:-/work}
OUT="$W/out"
IN="$W/in"
mkdir -p "$OUT" || fail 65

# origin: до запуска агента; только обычный файл (не ссылка) ровно из одной строки «40 hex + перевод строки»
ORIGIN="$BASE"
if [ -e "$IN/origin" ] || [ -L "$IN/origin" ]; then
  { [ -f "$IN/origin" ] && [ ! -L "$IN/origin" ]; } || fail 65
  [ "$(LC_ALL=C wc -c <"$IN/origin" | LC_ALL=C tr -d ' ')" = 41 ] || fail 65
  ORIGIN=$(LC_ALL=C head -n 1 "$IN/origin") || fail 65
  case "$ORIGIN" in '' | *[!0-9a-f]*) fail 65 ;; esac
  [ "${#ORIGIN}" -eq 40 ] || fail 65
fi

# Репозиторий: без clone (в образе protocol.file.allow=never), без remote.
mkdir -p "$W/repo" || fail 65
cd "$W/repo" || fail 65
git init -q . || fail 65
git bundle unbundle "$IN/base.bundle" >/dev/null || fail 65
git cat-file -e "$BASE^{commit}" || fail 65
if [ "$ORIGIN" != "$BASE" ]; then
  git cat-file -e "$ORIGIN^{commit}" || fail 65
  git merge-base --is-ancestor "$ORIGIN" "$BASE" || fail 65
fi
git update-ref "refs/heads/$BR" "$BASE" || fail 65
git symbolic-ref HEAD "refs/heads/$BR" || fail 65
git reset -q --hard || fail 65
git config user.name "$NAME"
git config user.email "$MAIL"
# Конфиги агентов проекта в рабочую копию не попадают (удалять rm нельзя: удаление ушло бы в коммит).
# Шаблоны без ведущего «/»: исключаются и вложенные конфиги (вложенные каталоги настроек агентов); проверено в kit-base (git 2.43).
git sparse-checkout set --no-cone '/*' '!.claude/' '!.mcp.json' '!opencode.json' '!.opencode/' '!.gemini/' '!.agents/' || fail 65

export GIT_AUTHOR_NAME="$NAME" GIT_AUTHOR_EMAIL="$MAIL" GIT_COMMITTER_NAME="$NAME" GIT_COMMITTER_EMAIL="$MAIL"

# Вход: opencode — импорт файла и его удаление; agy — файл уже лежит по пути агента.
case "$AGENT" in
  opencode)
    opencode auth import /home/kit/.kit-login/auth.json >/dev/null 2>&1 || fail 66
    rm -f /home/kit/.kit-login/auth.json
    ;;
esac

# Дедлайн прогона для kit-helper: только при разобранном TMO; любая неудача записи дедлайн не создаёт и код не меняет.
TMO_N=""
case "$TMO" in
  *[0-9]s | *[0-9]m | *[0-9]h) TMO_N=${TMO%?} ;;
  *) TMO_N=$TMO ;;
esac
case "$TMO_N" in
  '' | *[!0-9]*) ;;
  *)
    if [ "${#TMO_N}" -le 9 ]; then
      case "$TMO" in
        *m) TMO_N=$((TMO_N * 60)) ;;
        *h) TMO_N=$((TMO_N * 3600)) ;;
      esac
      KIT_DEADLINE=$(($(date +%s) + TMO_N))
      export KIT_DEADLINE
      printf '%s\n' "$KIT_DEADLINE" >"$IN/deadline" 2>/dev/null || true
    fi
    ;;
esac

# Агент под timeout (подоболочка).
(
  exec timeout -k 30s "$TMO" "$@" >"$OUT/events.jsonl" 2>/dev/null
)
RC=$?

# opencode: экспорт сессии (в событиях потока модели нет). Файл, подложенный агентом, удаляется до экспорта. sessionID — недоверенная
# строка: только [A-Za-z0-9_][A-Za-z0-9_-]{0,99}. Любая неудача — без файла; RC не меняется.
if [ "$AGENT" = opencode ]; then
  rm -f "$OUT/session.json"
  SID=$(jq -R -r 'fromjson? | objects | (.part.sessionID? // .sessionID?) | strings' "$OUT/events.jsonl" 2>/dev/null | head -n 1)
  case "$SID" in
    '' | -* | *[!A-Za-z0-9_-]*) SID="" ;;
  esac
  [ "${#SID}" -le 100 ] || SID=""
  if [ -n "$SID" ]; then
    timeout -k 5s 30s opencode session export "$SID" >"$OUT/session.json" 2>/dev/null </dev/null || rm -f "$OUT/session.json"
    [ -s "$OUT/session.json" ] || rm -f "$OUT/session.json"
  fi
fi

# Таймаут: сохраняем сделанное. Хуки, fsmonitor и подпись отключены (конфиг репозитория правил агент); .gitignore уважается;
# .tmp/ исключается в корне и на любой глубине. Устаревший index.lock от убитого git убирается.
if [ "$RC" -eq 124 ] || [ "$RC" -eq 137 ]; then
  if cd "$W/repo" 2>/dev/null; then
    rm -f .git/index.lock
    WIPGIT="git -c core.hooksPath=/dev/null -c core.fsmonitor= -c commit.gpgsign=false -c gc.auto=0"
    # shellcheck disable=SC2086  # WIPGIT — фиксированные слова
    {
      $WIPGIT add -A -- . ':(exclude,glob).tmp/**' ':(exclude,glob)**/.tmp/**' >/dev/null 2>&1 &&
        { $WIPGIT diff --cached --quiet >/dev/null 2>&1 || $WIPGIT commit -q -m "wip: run timed out" >/dev/null 2>&1; }
    } || true
  fi
fi

# Инкрементный bundle: только коммиты после origin (без файла origin — после base). Нет новых коммитов — файла нет.
cd "$W/repo" 2>/dev/null &&
  git -c core.hooksPath=/dev/null -c core.fsmonitor= bundle create "$OUT/branch.bundle" "refs/heads/$BR" "^$ORIGIN" >/dev/null 2>&1
exit "$RC"
