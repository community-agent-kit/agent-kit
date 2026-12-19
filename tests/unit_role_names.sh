#!/usr/bin/env bash
# Unit-тесты имён файлов ролей: <роль>.md и номерные 0-manager.md … 4-auditor.md (kit_role_file, kit_roles_dir).
# Без Docker и сети.
# shellcheck disable=SC2016
set -uo pipefail
# shellcheck source=tests/harness.sh
. "$(dirname "${BASH_SOURCE[0]}")/harness.sh"
REAL_ROOT="$T_ROOT"
# shellcheck source=run.sh
. "$REAL_ROOT/run.sh"
trap t_cleanup_tmps EXIT
kit_load

D=$(t_mktmp)
mkdir -p "$D/ok"
for n in 0-manager 1-analyst 2-executor 3-reviewer 4-auditor; do printf 'x\n' >"$D/ok/$n.md"; done
ok "номерной набор принимается" env KIT_ROLES_DIR="$D/ok" bash -c '. "$0/run.sh"; kit_roles_dir' "$REAL_ROOT"
eq "manager" "$D/ok/0-manager.md" "$(kit_role_file "$D/ok" manager)"
eq "analyst" "$D/ok/1-analyst.md" "$(kit_role_file "$D/ok" analyst)"
eq "implementer" "$D/ok/2-executor.md" "$(kit_role_file "$D/ok" implementer)"
eq "verifier" "$D/ok/3-reviewer.md" "$(kit_role_file "$D/ok" verifier)"
eq "auditor" "$D/ok/4-auditor.md" "$(kit_role_file "$D/ok" auditor)"

mkdir -p "$D/plain"
printf 'x\n' >"$D/plain/manager.md"
eq "прямое имя главнее" "$D/plain/manager.md" "$(kit_role_file "$D/plain" manager)"

mkdir -p "$D/miss"
cp "$D/ok"/*.md "$D/miss/"
rm "$D/miss/3-reviewer.md"
nok "нет одной роли -> отказ" env KIT_ROLES_DIR="$D/miss" bash -c '. "$0/run.sh"; kit_roles_dir' "$REAL_ROOT"

mkdir -p "$D/sym"
cp "$D/ok"/*.md "$D/sym/"
rm "$D/sym/2-executor.md"
ln -s "$D/ok/2-executor.md" "$D/sym/2-executor.md"
nok "символьная ссылка -> отказ" env KIT_ROLES_DIR="$D/sym" bash -c '. "$0/run.sh"; kit_roles_dir' "$REAL_ROOT"

finish
