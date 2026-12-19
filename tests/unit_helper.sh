#!/usr/bin/env bash
# Unit-тесты kit-helper (docker/helper.sh): запуск agy отдельным процессом с флагом модели, отказы без запуска agy,
# реестр вызовов, поток событий, ответ помощника, лимит времени. Подставной agy в PATH. Имена моделей вымышлены
# (fixture-model-N): настоящие имена в tests/ писать нельзя.
# shellcheck disable=SC2016,SC2030,SC2031,SC2181,SC2034
set -uo pipefail
# shellcheck source=tests/harness.sh
. "$(dirname "${BASH_SOURCE[0]}")/harness.sh"
REAL_ROOT="$T_ROOT"
trap t_cleanup_tmps EXIT
H="$REAL_ROOT/docker/helper.sh"

ok "helper.sh: синтаксис bash" bash -n "$H"
ok "Dockerfile: COPY kit-helper" grep -qF "docker/helper.sh /home/kit/.local-agent-kit/bin/kit-helper" "$REAL_ROOT/docker/Dockerfile"

# mk: рабочий каталог, подставной agy (argv — по одному слову в строке в $B/argv.N; ответ — событие result), файл моделей
B=$(t_mktmp)
mkdir -p "$B/bin" "$B/w/repo" "$B/w/in" "$B/w/out"
cat >"$B/bin/agy" <<'EOS'
#!/bin/bash
n=$(ls "$FAKE_DIR" | grep -c '^argv\.' || true)
[ -z "${FAKE_PAR:-}" ] || n="p$$"
[ -n "${FAKE_PAR:-}" ] && k="$n" || k=$((n + 1))
printf '%s\n' "$@" >"$FAKE_DIR/argv.$k"
pwd >"$FAKE_DIR/cwd.$k"
if [ -n "${FAKE_EVENTS:-}" ]; then cat "$FAKE_EVENTS"; exit "${FAKE_RC:-0}"; fi
printf '%s\n' '{"type":"text","text":"partial"}'
printf '%s\n' '{"type":"result","result":{"text":"answer from fake"}}'
exit "${FAKE_RC:-0}"
EOS
chmod +x "$B/bin/agy"
mkdir -p "$B/fake"
printf 'analyst fixture-model-1\nimplementer fixture-model-2\nverifier fixture-model-3\nauditor fixture-model-4\n' >"$B/models"
printf 'do the work\nline two\n' >"$B/prompt.md"
export FAKE_DIR="$B/fake"
export KIT_WORK_DIR="$B/w" KIT_HELPER_MODELS="$B/models"
unset KIT_DEADLINE KIT_HELPER_MAX_CALLS
run_h() { PATH="$B/bin:$PATH" bash "$H" "$@"; }
nfake() { find "$B/fake" -name 'argv.*' | grep -c . || true; }

# ---------- успешный вызов ----------
out=$(run_h implementer "$B/prompt.md" 2>"$B/err") && rc=0 || rc=$?
eq "kit-helper: код 0" 0 "$rc"
eq "kit-helper: stdout — ответ помощника" "answer from fake" "$out"
A=$(cat "$B/fake/argv.1")
has "agy: -p с текстом файла" "$A" "do the work"
has "agy: --agent implementer" "$A" "--agent
implementer"
has "agy: --model из файла моделей" "$A" "--model
fixture-model-2"
has "agy: настройки как у менеджера" "$A" "--settings
/kit/system/agy/settings.json"
has "agy: режим accept-edits" "$A" "--mode
accept-edits"
has "agy: stream-json" "$A" "--output-format
stream-json"
eq "agy: рабочий каталог — repo" "$B/w/repo" "$(cat "$B/fake/cwd.1")"
ok "поток событий: helpers/1-implementer.jsonl" test -s "$B/w/out/helpers/1-implementer.jsonl"
has "поток событий: события agy" "$(cat "$B/w/out/helpers/1-implementer.jsonl")" '"type":"result"'
eq "реестр: строка вызова" '{"n":1,"role":"implementer","model":"fixture-model-2","code":0}' "$(cat "$B/w/out/helpers.jsonl")"

# ---------- второй вызов: счётчик и код agy ----------
out=$(FAKE_RC=3 run_h auditor "$B/prompt.md" 2>/dev/null) && rc=0 || rc=$?
eq "код выхода — код agy" 3 "$rc"
ok "второй поток: 2-auditor.jsonl" test -s "$B/w/out/helpers/2-auditor.jsonl"
eq "реестр: вторая строка" '{"n":2,"role":"auditor","model":"fixture-model-4","code":3}' "$(sed -n 2p "$B/w/out/helpers.jsonl")"

# ---------- параллельные вызовы: номера уникальны ----------
for i in 1 2 3 4; do FAKE_PAR=1 run_h analyst "$B/prompt.md" >/dev/null 2>&1 & done
wait
eq "параллельно: четыре уникальных номера" 4 "$(sed -n '3,$p' "$B/w/out/helpers.jsonl" | jq -r .n | sort -u | grep -c .)"
eq "параллельно: всего шесть строк реестра" 6 "$(grep -c . "$B/w/out/helpers.jsonl")"

# ---------- отказы без запуска agy ----------
refuse() { # <имя> <код> <команда...>: отказ с кодом, строкой в stderr, без запуска agy и без записи в реестр
  local name="$1" want="$2" before after lines_before lines_after rc2 err
  shift 2
  before=$(nfake)
  lines_before=$(grep -c . "$B/w/out/helpers.jsonl")
  "$@" >/dev/null 2>"$B/err2" && rc2=0 || rc2=$?
  err=$(cat "$B/err2")
  after=$(nfake)
  lines_after=$(grep -c . "$B/w/out/helpers.jsonl")
  eq "$name: код $want" "$want" "$rc2"
  [ -n "$err" ] && pass "$name: строка в stderr" || fail "$name: строка в stderr"
  eq "$name: agy не запущен" "$before" "$after"
  eq "$name: реестр не изменён" "$lines_before" "$lines_after"
}
refuse "неизвестная роль" 64 run_h manager "$B/prompt.md"
refuse "роль с путём" 64 run_h ../x "$B/prompt.md"
refuse "нет аргументов" 64 run_h
refuse "лишний аргумент" 64 run_h analyst "$B/prompt.md" extra
refuse "нет файла промпта" 66 run_h analyst "$B/nope.md"
mkdir "$B/dir"
refuse "промпт — каталог" 66 run_h analyst "$B/dir"
printf 'analyst \nimplementer fixture-model-2\n' >"$B/models-empty"
refuse "пустая модель" 65 env KIT_HELPER_MODELS="$B/models-empty" PATH="$B/bin:$PATH" bash "$H" analyst "$B/prompt.md"
refuse "роли нет в файле моделей" 65 env KIT_HELPER_MODELS="$B/models-empty" PATH="$B/bin:$PATH" bash "$H" verifier "$B/prompt.md"
refuse "нет файла моделей" 65 env KIT_HELPER_MODELS="$B/absent" PATH="$B/bin:$PATH" bash "$H" analyst "$B/prompt.md"
printf 'analyst bad;model\n' >"$B/models-bad"
refuse "модель вне белого набора" 65 env KIT_HELPER_MODELS="$B/models-bad" PATH="$B/bin:$PATH" bash "$H" analyst "$B/prompt.md"
printf 'analyst --evil\n' >"$B/models-dash"
refuse "модель с ведущим дефисом" 65 env KIT_HELPER_MODELS="$B/models-dash" PATH="$B/bin:$PATH" bash "$H" analyst "$B/prompt.md"

# ---------- лимит времени ----------
refuse "дедлайн прошёл" 67 env KIT_DEADLINE=1 PATH="$B/bin:$PATH" bash "$H" analyst "$B/prompt.md"
printf '1\n' >"$B/w/in/deadline"
refuse "дедлайн из файла прошёл" 67 run_h analyst "$B/prompt.md"
rm -f "$B/w/in/deadline"
# дедлайн в будущем и мусорный дедлайн — запуск идёт
n0=$(nfake)
KIT_DEADLINE=$(($(date +%s) + 600)) run_h analyst "$B/prompt.md" >/dev/null 2>&1 && rc=0 || rc=$?
eq "дедлайн в будущем: запуск" $((n0 + 1)) "$(nfake)"
KIT_DEADLINE=junk run_h analyst "$B/prompt.md" >/dev/null 2>&1 && rc=0 || rc=$?
eq "мусорный дедлайн: запуск с лимитом по умолчанию" $((n0 + 2)) "$(nfake)"

# мусорный KIT_DEADLINE: берётся файл $W/in/deadline (прошедший — отказ 67), без файла — 1200 с (запуск)
printf '1\n' >"$B/w/in/deadline"
refuse "мусорный KIT_DEADLINE, файл с прошедшим дедлайном — 67" 67 env KIT_DEADLINE=junk PATH="$B/bin:$PATH" bash "$H" analyst "$B/prompt.md"
printf '%s\n' $(($(date +%s) + 600)) >"$B/w/in/deadline"
n0=$(nfake)
KIT_DEADLINE=junk run_h analyst "$B/prompt.md" >/dev/null 2>&1 && rc=0 || rc=$?
eq "мусорный KIT_DEADLINE, файл с будущим дедлайном: запуск" $((n0 + 1)) "$(nfake)"
rm -f "$B/w/in/deadline"

# исчерпание номеров вызова — код 68 (не 66); предел — KIT_HELPER_MAX_CALLS, доступны номера 1…предел−1
unset KIT_HELPER_MAX_CALLS
slot_dir() { # <K>: изолированный рабочий каталог (w/out/helpers, w/repo, fake) с занятыми .n1…nK; путь — в $SX
  local k="$1" i=1 paths=()
  SX=$(t_mktmp)
  mkdir -p "$SX/w/out/helpers" "$SX/w/repo" "$SX/fake"
  while [ "$i" -le "$k" ]; do paths+=("$SX/w/out/helpers/.n$i"); i=$((i + 1)); done
  if [ "$k" -gt 0 ]; then mkdir "${paths[@]}"; fi
}
slot_run() { # <значение|-> : один запуск в $SX; «-» — переменная не задана
  if [ "$1" = "-" ]; then
    env -u KIT_HELPER_MAX_CALLS FAKE_DIR="$SX/fake" KIT_WORK_DIR="$SX/w" PATH="$B/bin:$PATH" bash "$H" analyst "$B/prompt.md" >/dev/null
  else
    env KIT_HELPER_MAX_CALLS="$1" FAKE_DIR="$SX/fake" KIT_WORK_DIR="$SX/w" PATH="$B/bin:$PATH" bash "$H" analyst "$B/prompt.md" >/dev/null
  fi
}
slot_ok() { # <имя> <значение|-> <занято до K> <ожидаемый номер>: успех, файл потока, пустой stderr
  local rc3
  slot_dir "$3"
  slot_run "$2" 2>"$SX/err" && rc3=0 || rc3=$?
  eq "$1: код 0" 0 "$rc3"
  ok "$1: номер $4" test -s "$SX/w/out/helpers/$4-analyst.jsonl"
  eq "$1: stderr пуст" "" "$(cat "$SX/err")"
}
slot_full() { # <имя> <значение> <занято до K>: отказ 68 без запуска agy
  slot_dir "$3"
  refuse "$1" 68 slot_run "$2"
  eq "$1: argv в своём FAKE_DIR — 0" 0 "$(find "$SX/fake" -name 'argv.*' | grep -c . || true)"
  nok "$1: реестр в своём каталоге не создан" test -e "$SX/w/out/helpers.jsonl"
}
slot_ok "предел не задан: номер 1" - 0 1
slot_ok "предел не задан: заняты .n1…n3 — номер 4" - 3 4
slot_ok "предел junk (неверный): умолчание, номер 4" junk 3 4
slot_ok "предел пустой (неверный): умолчание, номер 4" "" 3 4
slot_ok "предел 0 (неверный): умолчание, номер 4" 0 3 4
slot_ok "предел 000000 (неверный): умолчание, номер 4" 000000 3 4
slot_ok "предел 100001 (вне диапазона): умолчание, номер 4" 100001 3 4
slot_ok "предел -5 (неверный): умолчание, номер 4" -5 3 4
slot_ok "предел 3x (неверный): умолчание, номер 4" 3x 3 4
slot_ok "предел из 20 знаков (слишком длинный): умолчание, номер 4" 99999999999999999999 3 4
slot_ok "предел 3: занят .n1 — номер 2" 3 1 2
slot_ok "предел 1: свободный .n1 — номер 1" 1 0 1
slot_full "предел 3: заняты .n1,.n2 — 68" 3 2
slot_full "предел 3: заняты .n1…n3 — 68" 3 3
slot_full "предел 0003 (десятично, значение верное): заняты .n1,.n2 — 68" 0003 2
slot_ok "предел 010 (десятично, не восьмеричное): заняты .n1…n8 — номер 9" 010 8 9
slot_full "предел 010 (десятично, не восьмеричное): заняты .n1…n9 — 68" 010 9
HX=$(t_mktmp)
mkdir -p "$HX/w/out/helpers" "$HX/w/repo"
mkdir "$HX/w/out/helpers/.n"{1..49}
refuse "номера вызова исчерпаны — 68" 68 env KIT_HELPER_MAX_CALLS=50 KIT_WORK_DIR="$HX/w" PATH="$B/bin:$PATH" bash "$H" analyst "$B/prompt.md"

# сквозной: kit_gen agy -> helper-models -> kit-helper передаёт модель роли из kit.env
GS=$(t_mktmp)
(
  KIT_ROOT="$REAL_ROOT" KIT_STATE="$GS"
  # shellcheck source=lib/common.sh
  . "$REAL_ROOT/lib/common.sh"
  # shellcheck source=lib/agents.sh
  . "$REAL_ROOT/lib/agents.sh"
  kit_load
  kit_gen agy
) >/dev/null 2>&1 && rc=0 || rc=$?
eq "e2e: kit_gen agy" 0 "$rc"
WANT=$(
  KIT_ROOT="$REAL_ROOT"
  # shellcheck source=lib/common.sh
  . "$REAL_ROOT/lib/common.sh"
  kit_env_get "$REAL_ROOT/kit.env" AGY_MODEL_IMPLEMENTER
)
ok "e2e: AGY_MODEL_IMPLEMENTER в kit.env не пуст" test -n "$WANT"
n0=$(nfake)
KIT_HELPER_MODELS="$GS/gen/agy/helper-models" run_h implementer "$B/prompt.md" >/dev/null 2>&1 && rc=0 || rc=$?
eq "e2e: код 0" 0 "$rc"
A=$(cat "$B/fake/argv.$((n0 + 1))" 2>/dev/null)
has "e2e: --model из kit.env" "$A" "--model
$WANT"
has "e2e: --agent implementer" "$A" "--agent
implementer"

# ---------- ответ помощника целиком (формат agy: event=result, result.response, многострочный, CRLF, кириллица) ----------
MULTI=$(printf '## Отчёт\r\nстрока два\n\nстрока четыре — конец')
jq -n -c --arg r "$MULTI" '{event:"init",init:{model:"fixture-model-1"}}, {event:"result",result:{status:"SUCCESS",response:"старый ответ"}},
  {event:"result",result:{status:"SUCCESS",response:$r}}' >"$B/ev-multi.jsonl"
out=$(FAKE_EVENTS="$B/ev-multi.jsonl" run_h analyst "$B/prompt.md"); rc=$?
eq "ответ: код 0" 0 "$rc"
eq "ответ: многострочный — целиком, из последнего result" "$MULTI" "$out"
eq "ответ: число строк" 4 "$(printf '%s\n' "$out" | grep -c '')"
BIG=$(head -c 100000 /dev/zero | tr '\0' 'a')
jq -n -c --arg r "$BIG" '{event:"result",result:{response:$r}}' >"$B/ev-big.jsonl"
out=$(FAKE_EVENTS="$B/ev-big.jsonl" run_h analyst "$B/prompt.md")
eq "ответ больше предела: первые 65536 байт" 65536 "$(printf '%s\n' "$out" | head -n 1 | LC_ALL=C wc -c | tr -d ' ' | awk '{print $1 - 1}')"
has "ответ больше предела: пометка об обрезке" "$out" "ответ обрезан: 100000 байт, показаны первые 65536"
out=$(FAKE_EVENTS="$B/ev-big.jsonl" KIT_HELPER_MAX_ANSWER=10 run_h analyst "$B/prompt.md")
eq "KIT_HELPER_MAX_ANSWER=10: первая строка — 10 байт" "aaaaaaaaaa" "$(printf '%s\n' "$out" | head -n 1)"
jq -n -c '{event:"result",result:{response:""}}' >"$B/ev-empty.jsonl"
out=$(FAKE_EVENTS="$B/ev-empty.jsonl" run_h analyst "$B/prompt.md")
eq "пустой ответ — пустой stdout" "" "$out"

finish
