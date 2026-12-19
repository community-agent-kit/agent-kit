#!/usr/bin/env bash
# demo/init.sh <каталог>: собрать демо-репозиторий — git-репозиторий из demo/project
# с файлами задач DEMO-1.md и DEMO-2.md в корне (kit требует, чтобы файл задачи лежал внутри репозитория).
# Каталог не должен существовать или должен быть пустым.
set -euo pipefail
DEMO=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
dst="${1:-}"
[ -n "$dst" ] || { printf 'использование: demo/init.sh <каталог>\n' >&2; exit 2; }
if [ -e "$dst" ] && [ -n "$(ls -A "$dst" 2>/dev/null)" ]; then
  printf 'каталог не пуст: %s\n' "$dst" >&2
  exit 1
fi
mkdir -p "$dst"
cp -R "$DEMO/project/." "$dst/"
cp "$DEMO/DEMO-1.md" "$DEMO/DEMO-2.md" "$dst/"
printf '.tmp/\n' >"$dst/.gitignore"
git -C "$dst" init -q -b main
git -C "$dst" add -- .
git -C "$dst" -c user.name=demo -c user.email=demo@example.invalid -c commit.gpgsign=false commit -q -m "demo: демо-проект"
printf 'демо-репозиторий: %s\n' "$(cd "$dst" && pwd)"
printf 'дальше: ./run.sh run agy %s %s/DEMO-1.md\n' "$dst" "$dst"
