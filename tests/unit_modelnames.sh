#!/usr/bin/env bash
# Unit-тест check_model_names и исключения results/: имена моделей в results/ — факт прогона и проверкой имён не считаются;
# те же имена вне results/ по-прежнему проблема (ловушка).
# Имена моделей в самом тесте собраны из частей: tests/ проверкой имён не исключён.
# shellcheck disable=SC2016,SC2034
set -uo pipefail
# shellcheck source=tests/harness.sh
. "$(dirname "${BASH_SOURCE[0]}")/harness.sh"
REAL_ROOT="$T_ROOT"
trap t_cleanup_tmps EXIT
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1

NAME="gemini-""4-fixture-low"   # подпадает под правило gemini-<цифра>
K=$(t_mktmp)/kit
mkdir -p "$K/.tmp" "$K/state"
cp -R "$REAL_ROOT/run.sh" "$REAL_ROOT/lib" "$REAL_ROOT/heads" "$REAL_ROOT/rules" "$REAL_ROOT/system" "$REAL_ROOT/skills" "$REAL_ROOT/docker" "$REAL_ROOT/kit.env" "$K/"
git -C "$K" init -q
probs() { KIT_STATE="$K/state" bash -c '. "$1/run.sh" >/dev/null 2>&1 || exit 9; PROBLEMS=""; check_model_names; printf "%s" "$PROBLEMS"' _ "$K" 2>&1; }

eq "контроль: чистое дерево — имён моделей вне kit.env нет" "" "$(probs)"

mkdir -p "$K/results/n4/r1"
printf '{"model":"%s"}\n' "$NAME" >"$K/results/n4/r1/summary.json"
printf 'model %s\n' "$NAME" >"$K/results/n4/r1/task.md"
eq "имя модели в results/ — не проблема" "" "$(probs)"

printf '%s\n' "$NAME" >"$K/heads/agy/zz-fixture.txt"
out=$(probs)
has "то же имя вне results/ — проблема (ловушка)" "$out" "heads/agy/zz-fixture.txt"
hasnt "и results/ в проблемах не названо" "$out" "results/"
rm -f "$K/heads/agy/zz-fixture.txt"

printf '%s\n' "$NAME" >"$K/results-fixture.txt"
has "файл вне каталога results/ с похожим именем — проблема" "$(probs)" "results-fixture.txt"
rm -f "$K/results-fixture.txt"
mkdir -p "$K/docs/results"
printf '%s\n' "$NAME" >"$K/docs/results/x.txt"
# docs и так исключён правилом; вложенный results/ в другом каталоге исключаться не должен
mkdir -p "$K/roles/results"
printf '%s\n' "$NAME" >"$K/roles/results/x.txt"
has "вложенный каталог results/ внутри roles/ — проблема" "$(probs)" "roles/results/x.txt"
finish
