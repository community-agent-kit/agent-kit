#!/usr/bin/env bash
# Тест копирования внутрь контейнера: tar-поток с владельцем 10001 через docker cp, без монтирований.
# Проверяет: владелец 10001:10001 в /work и /home/kit/.kit-login, kit пишет и удаляет, прав root не нужно;
# обратно (docker cp наружу) файл получает владельца пользователя хоста.
# Использование: tests/docker_copy.sh [образ]   (по умолчанию kit-base:<метка>). Код 0 — все проверки прошли.
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
# shellcheck source=lib/common.sh
KTAG=$(. "$ROOT/lib/common.sh"; kit_image_tag) # метка образов этой копии
IMAGE=${1:-kit-base:$KTAG}
mkdir -p "$ROOT/.tmp"
TMP=$(mktemp -d "$ROOT/.tmp/copy.XXXXXX")
CID=""
FAILS=0

cleanup() {
  if [ -n "$CID" ]; then docker rm -f "$CID" >/dev/null 2>&1 || true; fi
  rm -rf "$TMP"
}
trap cleanup EXIT

pass() { printf 'PASS: %s\n' "$1"; }
fail() { printf 'FAIL: %s\n' "$1"; FAILS=$((FAILS + 1)); }

# Поток для docker cp: владелец 10001, без атрибутов macOS. bsdtar и GNU tar принимают одни и те же флаги.
kit_tar_in() { # <каталог> <имена...>
  local dir="$1"
  shift
  COPYFILE_DISABLE=1 tar --no-xattrs --owner=10001 --group=10001 --numeric-owner -C "$dir" -cf - "$@"
}

mkdir -p "$TMP/work/proj/sub" "$TMP/login"
printf 'x\n' >"$TMP/work/proj/sub/file.txt"
printf 'y\n' >"$TMP/work/proj/a.txt"
chmod 600 "$TMP/work/proj/a.txt"
printf '{"k":1}\n' >"$TMP/login/cred.json"
chmod 600 "$TMP/login/cred.json"

# Внутри: отчёт о владельцах, запись и удаление пользователем kit.
# shellcheck disable=SC2016  # переменные раскрываются внутри контейнера
INNER='
set -e
stat -c "%u:%g %a %n" /work/proj /work/proj/sub /work/proj/sub/file.txt /work/proj/a.txt /home/kit/.kit-login/cred.json
echo "whoami $(id -u):$(id -g)"
echo changed >>/work/proj/a.txt
echo new >/work/proj/sub/new.txt
rm /work/proj/sub/file.txt
rm /home/kit/.kit-login/cred.json
mkdir -p /work/out && echo result >/work/out/res.txt
echo done
'
CID=$(docker create --network none -u 10001:10001 "$IMAGE" sh -c "$INNER")
kit_tar_in "$TMP/work" proj | docker cp - "$CID:/work/"
kit_tar_in "$TMP/login" cred.json | docker cp - "$CID:/home/kit/.kit-login/"
OUT=$(docker start -a "$CID" 2>&1) || { printf '%s\n' "$OUT"; fail "kit внутри пишет и удаляет"; }

case "$OUT" in *"done"*) pass "kit внутри пишет и удаляет скопированное" ;; *) fail "kit внутри пишет и удаляет скопированное" ;; esac
case "$OUT" in *"whoami 10001:10001"*) pass "контейнер работает под 10001:10001" ;; *) fail "контейнер работает под 10001:10001" ;; esac
bad=$(printf '%s\n' "$OUT" | grep -E '^[0-9]+:[0-9]+ ' | grep -vcE '^10001:10001 ' || true)
cnt=$(printf '%s\n' "$OUT" | grep -cE '^[0-9]+:[0-9]+ ' || true)
if [ "$cnt" = "5" ] && [ "$bad" = "0" ]; then pass "все 5 путей внутри принадлежат 10001:10001"; else fail "владельцы внутри ($cnt строк, не 10001: $bad)"; fi
case "$OUT" in *"600 /work/proj/a.txt"*) pass "права файла 0600 сохранены" ;; *) fail "права файла 0600 сохранены" ;; esac

# Наружу: в новую пустую папку, без владельца из архива.
mkdir "$TMP/outdir"
docker cp "$CID:/work/out" - | tar -x --no-same-owner --no-same-permissions -C "$TMP/outdir"
if [ -f "$TMP/outdir/out/res.txt" ] && [ -O "$TMP/outdir/out/res.txt" ]; then
  pass "результат забран наружу, владелец — пользователь хоста"
else
  fail "результат забран наружу, владелец — пользователь хоста"
fi

if [ "$FAILS" -eq 0 ]; then printf 'docker_copy: все проверки прошли\n'; else printf 'docker_copy: провалено %s\n' "$FAILS"; exit 1; fi
