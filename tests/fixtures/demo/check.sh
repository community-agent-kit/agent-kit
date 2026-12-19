#!/usr/bin/env bash
# Проверка учебного примера: код выхода 0 — зелёный.
set -eu
cd "$(dirname "$0")"
. ./hello.sh
[ "$(hello)" = "hello" ] || { echo "hello: неверный вывод" >&2; exit 1; }
echo "check: ok"
