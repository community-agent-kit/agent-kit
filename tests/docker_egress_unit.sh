#!/usr/bin/env bash
# Unit-тест логики kit-egress внутри образа kit-egress (разбор целей, нормализация, список, отказы).
# Использование: tests/docker_egress_unit.sh [образ]   (по умолчанию kit-egress:<метка>)
set -euo pipefail
# shellcheck source=lib/common.sh
KTAG=$(. "$(dirname "${BASH_SOURCE[0]}")/../lib/common.sh"; kit_image_tag) # метка образов этой копии
IMAGE=${1:-kit-egress:$KTAG}
out=$(docker run --rm --network none --entrypoint python3 -w /opt/kit-egress "$IMAGE" -m unittest -v test_egress 2>&1) && rc=0 || rc=$?
printf '%s\n' "$out" | tail -n 4
if [ "$rc" -eq 0 ]; then
  n=$(printf '%s\n' "$out" | sed -n 's/^Ran \([0-9]*\) tests.*/\1/p')
  printf 'PASS: egress unit (%s тестов)\n' "$n"
else
  printf 'FAIL: egress unit\n'
  exit 1
fi
