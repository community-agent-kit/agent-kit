#!/usr/bin/env bash
# Unit-тесты try без Docker: разбор раздела «## Harness», чтение из base (не из ветки), отказы kit_try до запуска
# контейнера, разбор аргументов ./run.sh try, шаблон контейнера try. Docker-часть — tests/docker_try.sh.
# shellcheck disable=SC2016,SC2030,SC2031,SC2181,SC2015
set -uo pipefail
# shellcheck source=tests/harness.sh
. "$(dirname "${BASH_SOURCE[0]}")/harness.sh"
REAL_ROOT="$T_ROOT"
# shellcheck source=run.sh
. "$REAL_ROOT/run.sh"
trap t_cleanup_tmps EXIT
export KIT_IMAGE_TAG=local # метка образов не зависит от состояния git-дерева
export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@x GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@x

parse() { printf '%s\n' "$1" | try_harness_parse; }

# ---------- try_harness_parse ----------
ok_text=$'# p\n\n## Harness\n- проверки: `bash -n a.sh && bash b.sh`\n\n## Другое\n- проверки: `rm -rf /`\n'
eq "parse: команда из раздела" 'bash -n a.sh && bash b.sh' "$(parse "$ok_text")"
parse "$ok_text" >/dev/null 2>&1; eq "parse: код 0" 0 $?
eq "parse: пробелы после заголовка допустимы" 'true' "$(parse $'## Harness  \n- проверки: `true`')"
eq "parse: раздел в конце файла без перевода строки" 'true' "$(printf '## Harness\n- проверки: `true`' | try_harness_parse)"
eq "parse: пробелы в конце строки допустимы" 'true' "$(parse $'## Harness\n- проверки: `true`   ')"
for bad in \
  $'# p\n- проверки: `true`\n' \
  $'## Harness\nпусто\n' \
  $'## Harness\n- проверки: `a`\n- проверки: `b`\n' \
  $'## Harness\n- проверки: ``\n' \
  $'## Harness\n- проверки: true\n' \
  $'## Harness\n- проверки: `a`b`\n' \
  $'## Harness\n- проверки: `echo привет`\n' \
  $'## Harness\n- проверки: `echo \x01`\n' \
  $'## Harness\n## Другое\n- проверки: `true`\n' \
  $'## Harnessx\n- проверки: `true`\n' \
  '' ; do
  parse "$bad" >/dev/null 2>&1
  [ $? -ne 0 ] && pass "parse: отказ «$(printf '%s' "$bad" | tr '\n' '|' | cut -c1-40)»" || fail "parse: отказ «$(printf '%s' "$bad" | tr '\n' '|' | cut -c1-40)»"
done
long=$(printf 'x%.0s' $(seq 1 501))
nok "parse: команда длиннее 500 знаков" bash -c '. "$1/run.sh"; printf "## Harness\n- проверки: \`%s\`\n" "$2" | try_harness_parse' _ "$REAL_ROOT" "$long"
long=$(printf 'x%.0s' $(seq 1 500))
ok "parse: ровно 500 знаков допустимо" bash -c '. "$1/run.sh"; printf "## Harness\n- проверки: \`%s\`\n" "$2" | try_harness_parse' _ "$REAL_ROOT" "$long"
msg=$(parse $'# p\n' 2>&1 >/dev/null)
has "parse: причина «нет раздела» понятна" "$msg" "нет раздела ## Harness"
msg=$(parse $'## Harness\n- проверки: `a`\n- проверки: `b`\n' 2>&1 >/dev/null)
has "parse: причина «две строки»" "$msg" "несколько"

# ---------- реальные файлы ----------
eq "AGENTS.md kit: команда Harness" 'bash tests/run.sh unit' "$(try_harness_parse <"$REAL_ROOT/AGENTS.md")"
eq "фикстура demo: команда Harness" 'bash -n hello.sh && bash check.sh' "$(try_harness_parse <"$REAL_ROOT/tests/fixtures/demo/AGENTS.md")"
ok "docs/harness-section.md есть" test -s "$REAL_ROOT/docs/harness-section.md"
ok "фикстура demo не git-репо" test ! -e "$REAL_ROOT/tests/fixtures/demo/.git"
ok "фикстура demo: check.sh зелёный на хосте" bash "$REAL_ROOT/tests/fixtures/demo/check.sh"

# ---------- чтение из base, не из ветки ----------
mkrepo() { # <каталог>: репо из фикстуры, один коммит
  mkdir -p "$1" && cp -R "$REAL_ROOT/tests/fixtures/demo/." "$1/" && git -C "$1" init -q -b main && git -C "$1" add -A && git -C "$1" commit -qm base
}
P=$(t_mktmp)/p
mkrepo "$P"
BASE=$(git -C "$P" rev-parse HEAD)
git -C "$P" checkout -q -b feat
sed 's/bash check.sh/true/' "$P/AGENTS.md" >"$P/AGENTS.new" && mv "$P/AGENTS.new" "$P/AGENTS.md"
git -C "$P" commit -qam "branch edits harness"
git -C "$P" checkout -q main
eq "harness_cmd: из base (git)" 'bash -n hello.sh && bash check.sh' "$(try_harness_cmd "$P" "$BASE")"
eq "harness_cmd: правка в ветке не влияет (читается base)" 'bash -n hello.sh && bash check.sh' "$(try_harness_cmd "$P" "$BASE")"
eq "в ветке команда другая (контроль теста)" 'bash -n hello.sh && true' "$(git -C "$P" show feat:AGENTS.md | try_harness_parse)"
N=$(t_mktmp)/n
mkrepo "$N"
git -C "$N" rm -q AGENTS.md && git -C "$N" commit -qm "no agents"
NB=$(git -C "$N" rev-parse HEAD)
nok "harness_cmd: нет AGENTS.md в base" try_harness_cmd "$N" "$NB"
msg=$(try_harness_cmd "$N" "$NB" 2>&1 >/dev/null)
has "harness_cmd: причина — нет AGENTS.md" "$msg" "нет файла AGENTS.md"
nok "harness_cmd: не sha" try_harness_cmd "$P" "main"

# ---------- kit_try: отказы до запуска контейнера ----------
kit_load
IDR=r1700000001
TB="$T_BASE/x.bundle"
git -C "$P" bundle create "$TB" feat "^$BASE" >/dev/null 2>&1
out=$(kit_try "$N" "$IDR" "$TB" "$NB" 2>/dev/null); rc=$?
eq "kit_try: нет Harness — код 2" 2 "$rc"
has "kit_try: нет Harness — строка итога" "$out" "нет"
case "$out" in *$'\n'*) fail "kit_try: итог в одну строку" ;; *) pass "kit_try: итог в одну строку" ;; esac
out=$(kit_try "$P" "BAD ID" "$TB" "$BASE" 2>/dev/null); rc=$?
eq "kit_try: плохой id — код 2" 2 "$rc"
out=$(kit_try "$P" "$IDR" "$T_BASE/нет.bundle" "$BASE" 2>/dev/null); rc=$?
eq "kit_try: нет bundle — код 2" 2 "$rc"
out=$(kit_try "$P" "$IDR" "$TB" "zzz" 2>/dev/null); rc=$?
eq "kit_try: плохой base — код 2" 2 "$rc"
FAKEBIN=$(t_mktmp)
printf '#!/bin/sh\necho "$@" >> "%s/docker.log"\nexit 1\n' "$FAKEBIN" >"$FAKEBIN/docker"
chmod +x "$FAKEBIN/docker"
out=$(PATH="$FAKEBIN:$PATH" kit_try "$P" "$IDR" "$TB" "$BASE" 2>/dev/null); rc=$?
eq "kit_try: нет образа kit-try — код 2" 2 "$rc"
has "kit_try: нет образа — причина" "$out" "kit-try"
eq "kit_try: контейнер не создавался (docker вызван только inspect)" "no" "$(grep -q 'create' "$FAKEBIN/docker.log" && echo yes || echo no)"
eq "kit_try: временной папки не осталось" "no" "$([ -e "$REAL_ROOT/.tmp/try-$IDR.d" ] && echo yes || echo no)"

# ---------- kit_try: блок упавших проверок (задачи 053, 059, 075) ----------
FAKEBIN2=$(t_mktmp)
cat >"$FAKEBIN2/docker" <<'DEOF'
#!/bin/sh
case "$1" in
  create) echo fakecid ;;
  cp) cat >/dev/null ;;
  start) cat "$FAKE_OUT"; exit "$FAKE_RC" ;;
esac
exit 0
DEOF
chmod +x "$FAKEBIN2/docker"
HDR='try: упавшие проверки (до 20 строк):'
errf="$T_BASE/try.err"
tlog="$T_BASE/try.log"
fo="$T_BASE/fake.out"
UP='  упало: '
# run_fake <код>: kit_try с подставным docker; stdout → $out, stderr → $errf, код → $rc (глобалы TRY_* остаются в этой оболочке)
run_fake() {
  FAKE_OUT="$fo" FAKE_RC="$1" PATH="$FAKEBIN2:$PATH" kit_try "$P" "$IDR" "$TB" "$BASE" >"$T_BASE/try.stdout" 2>"$errf"; rc=$?
  out=$(cat "$T_BASE/try.stdout")
}
# после_заголовка: строки stderr после заголовка блока
after_hdr() { LC_ALL=C awk -v h="$HDR" 'f {print} $0 == h {f=1}' "$errf"; }
# blk: блок TRY_FAILED_LINES одной строкой через «|»
blk() { printf '%s\n' "$TRY_FAILED_LINES" | paste -sd '|' -; }
# chk <имя> <ожидаемый блок через |> <строки вывода проверок...>: красный запуск (код 1), сверка блока
chk() {
  local name="$1" want="$2"
  shift 2
  printf '%s\n' "$@" >"$fo"
  KIT_TRY_LOG="$tlog" run_fake 1
  eq "$name" "$want" "$(blk)"
}
FB="${UP}тесты не назвали упавший (код 1)"

# T1: вывод в духе задания 18512922438 (строки итога и PASS — из постановки дословно; две строки пояснения под FAIL
# правдоподобные, не дословные): итоги «0 failed» и PASS с «MERGE_FAILED» не попадают, FAIL с пояснением и итог «1 failed» — да
printf '%s\n' \
  'unit_accept.sh: 170 passed, 0 failed' \
  'PASS: конфликт с dev: код 3, MR_MERGE_FAILED' \
  'FAIL: предел записей diff-tree: отказ за 4 с (больше 3)' \
  'ожидалось: отказ не позже чем за 3 с' \
  'получено: отказ за 4 с' \
  'PASS: следующая проверка' \
  'unit_accept.sh: 169 passed, 1 failed' >"$fo"
printf 'старое\n' >"$tlog.failed"
KIT_TRY_LOG="$tlog" run_fake 1
WANT1="${UP}FAIL: предел записей diff-tree: отказ за 4 с (больше 3)|    ожидалось: отказ не позже чем за 3 с|    получено: отказ за 4 с|${UP}unit_accept.sh: 169 passed, 1 failed"
eq "try-075: настоящий вывод — код 1" 1 "$rc"
eq "try-075: настоящий вывод — блок TRY_FAILED_LINES" "$WANT1" "$(blk)"
eq "try-075: настоящий вывод — .failed равен блоку" "$WANT1" "$(paste -sd '|' - <"$tlog.failed")"
eq "try-075: .failed — права 600" 600 "$(file_mode "$tlog.failed")"
hasnt "try-075: «170 passed, 0 failed» не в блоке" "$TRY_FAILED_LINES" "170 passed"
hasnt "try-075: «MR_MERGE_FAILED» не в блоке" "$TRY_FAILED_LINES" "MERGE_FAILED"
hasnt "try-075: «MR_MERGE_FAILED» не в .failed" "$(cat "$tlog.failed")" "MERGE_FAILED"
hasnt "try-075: «170 passed» не в stderr" "$(cat "$errf")" "170 passed"
hasnt "try-075: «MR_MERGE_FAILED» не в stderr" "$(cat "$errf")" "MERGE_FAILED"
hasnt "try-075: старое содержимое .failed заменено" "$(cat "$tlog.failed")" "старое"
has "try-075: заголовок stderr" "$(cat "$errf")" "$HDR"
eq "try-075: stderr — тот же блок" "$WANT1" "$(after_hdr | paste -sd '|' -)"
eq "try-075: stdout — одна строка" 1 "$(printf '%s\n' "$out" | grep -c .)"
hasnt "try-075: в stdout нет блока" "$out" "упало"
hasnt "try-075: в KIT_TRY_LOG нет блока" "$(cat "$tlog")" "упало"
eq "try-075: временной папки не осталось" "no" "$([ -e "$REAL_ROOT/.tmp/try-$IDR.d" ] && echo yes || echo no)"
# сквозной: тот же блок в логе задания (run_try_stage_line) и во втором круге (run_round_task)
printf 'SCENARIO: fix\nтекст\n' >"$T_BASE/rt.task"
sl=$(run_try_stage_line "$rc" 61)
eq "try-075: лог задания — строка этапа и блок" "этап: проверки kit — красные за 1 мин|$WANT1" "$(printf '%s\n' "$sl" | paste -sd '|' -)"
run_round_task "$T_BASE/rt.task" "$tlog" "$T_BASE/rt.md"
rb=$(awk '/=== начало вывода проверок \(kit\) ===/ {f = 1; next} /=== конец вывода проверок \(kit\) ===/ {f = 0} f' "$T_BASE/rt.md" | sed 's/^| //' | head -n 4 | paste -sd '|' -)
eq "try-075: второй круг — тот же блок, что в логе задания" "$WANT1" "$rb"

# T2: красный код без упавших строк — запасной блок и последние 20 строк
i=1; : >"$fo"
while [ "$i" -le 30 ]; do echo "line $i" >>"$fo"; i=$((i + 1)); done
printf 'старое\n' >"$tlog.failed"
KIT_TRY_LOG="$tlog" run_fake 7
w2="${UP}тесты не назвали упавший (код 7)"; i=11
while [ "$i" -le 30 ]; do w2="$w2|    line $i"; i=$((i + 1)); done
eq "try-075: красный без упавших — код 1" 1 "$rc"
eq "try-075: красный без упавших — «код 7» и line 11..30" "$w2" "$(blk)"
eq "try-075: красный без упавших — .failed тот же" "$w2" "$(paste -sd '|' - <"$tlog.failed")"
eq "try-075: красный без упавших — stderr: 20 строк из 21" "$(printf '%s\n' "$TRY_FAILED_LINES" | head -n 20 | paste -sd '|' -)" "$(after_hdr | paste -sd '|' -)"
has "try-075: красный без упавших — итог называет код 7" "$out" "код 7"

# T3: таймаут (код 124): без упавших — «(таймаут)» и хвост; с FAIL — строки FAIL без запасного блока
i=1; : >"$fo"
while [ "$i" -le 30 ]; do echo "line $i" >>"$fo"; i=$((i + 1)); done
KIT_TRY_LOG="$tlog" run_fake 124
w3="${UP}тесты не назвали упавший (таймаут)"; i=11
while [ "$i" -le 30 ]; do w3="$w3|    line $i"; i=$((i + 1)); done
eq "try-075: таймаут — код 3" 3 "$rc"
eq "try-075: таймаут без упавших — «(таймаут)» и хвост 20 строк" "$w3" "$(blk)"
eq "try-075: таймаут без упавших — .failed тот же" "$w3" "$(paste -sd '|' - <"$tlog.failed")"
has "try-075: таймаут — заголовок stderr" "$(cat "$errf")" "$HDR"
hasnt "try-075: таймаут — в stdout нет блока" "$out" "упало"
printf 'FAIL: slow\nпричина: долго\n' >"$fo"
KIT_TRY_LOG="$tlog" run_fake 124
eq "try-075: таймаут с FAIL — код 3" 3 "$rc"
eq "try-075: таймаут с FAIL — строки FAIL без запасного блока" "${UP}FAIL: slow|    причина: долго" "$(blk)"
hasnt "try-075: таймаут с FAIL — нет «не назвали»" "$TRY_FAILED_LINES" "не назвали"

# T4: красный, вывод пуст — одна строка запасного блока
: >"$fo"
KIT_TRY_LOG="$tlog" run_fake 5
eq "try-075: пустой вывод — код 1" 1 "$rc"
eq "try-075: пустой вывод — одна строка «код 5»" "${UP}тесты не назвали упавший (код 5)" "$(blk)"
eq "try-075: пустой вывод — .failed: одна строка" 1 "$(wc -l <"$tlog.failed" | tr -d ' ')"
eq "try-075: пустой вывод — stderr: заголовок и строка" "${UP}тесты не назвали упавший (код 5)" "$(after_hdr | paste -sd '|' -)"

# T5: границы отбора. Одна строка вывода → либо строка «упало», либо запасной блок (значит, не отобрана)
chk "try-075: «Test FAILED here» не упавшая" "$FB|    Test FAILED here" 'Test FAILED here'
chk "try-075: «MR_MERGE_FAILED» не упавшая" "$FB|    x MR_MERGE_FAILED" 'x MR_MERGE_FAILED'
chk "try-075: «FAILED» без числа — нет" "$FB|     FAILED: 2" ' FAILED: 2'
chk "try-075: «0 failed, 2 failed» — упавшая" "${UP}0 failed, 2 failed" '0 failed, 2 failed'
chk "try-075: «2 failed, 0 failed» — упавшая" "${UP}2 failed, 0 failed" '2 failed, 0 failed'
chk "try-075: «0 failed» — нет" "$FB|    0 failed" '0 failed'
chk "try-075: «00 failed» — нет" "$FB|    00 failed" '00 failed'
chk "try-075: «10 failed» — да" "${UP}10 failed" '10 failed'
chk "try-075: «x 1 failed.» — да" "${UP}x 1 failed." 'x 1 failed.'
chk "try-075: «PASS: 3 failed» — нет" "$FB|    PASS: 3 failed" 'PASS: 3 failed'
chk "try-075: «ok 5 - 1 failed login is rejected» — нет" "$FB|    ok 5 - 1 failed login is rejected" 'ok 5 - 1 failed login is rejected'
chk "try-075: «=== 1 failed in 0.12s ===» — да" "${UP}=== 1 failed in 0.12s ===" '=== 1 failed in 0.12s ==='
chk "try-075: «1 failed_x» — нет" "$FB|    1 failed_x" '1 failed_x'
chk "try-075: «1 failedx» — нет" "$FB|    1 failedx" '1 failedx'
chk "try-075: «1  failed» (два пробела) — нет" "$FB|    1  failed" '1  failed'
chk "try-075: «a1 failed» — число с буквой слева, цифры ≥1 — да" "${UP}a1 failed" 'a1 failed'
chk "try-075: «not ok 3 - x» — да" "${UP}not ok 3 - x" 'ok 1' 'not ok 3 - x'
chk "try-075: «FAILED: x» — начинается с FAIL — да" "${UP}FAILED: x" 'FAILED: x'
chk "try-075: «fail: x» (регистр) — нет" "$FB|    fail: x" 'fail: x'
# пояснение: ≤ 5 строк, обрывы, пустые строки
chk "try-075: пояснение — ровно 5 строк, 6-я не попадает" "${UP}FAIL: a|    e1|    e2|    e3|    e4|    e5" 'FAIL: a' e1 e2 e3 e4 e5 e6 e7
chk "try-075: пояснение обрывается на PASS" "${UP}FAIL: a|    e1" 'FAIL: a' e1 'PASS: b' e2
chk "try-075: пояснение обрывается на «ok »" "${UP}FAIL: a|    e1" 'FAIL: a' e1 'ok 4 - b' e2
chk "try-075: пояснение обрывается на новом FAIL" "${UP}FAIL: a|    e1|${UP}FAIL: b|    e2" 'FAIL: a' e1 'FAIL: b' e2
chk "try-075: пояснение обрывается на not ok" "${UP}FAIL: a|    e1|${UP}not ok 2 - b|    e2" 'FAIL: a' e1 'not ok 2 - b' e2
chk "try-075: два FAIL подряд — у каждого свой блок" "${UP}FAIL: a|${UP}FAIL: b|    e1" 'FAIL: a' 'FAIL: b' e1
chk "try-075: пояснение обрывается на итоге «0 failed» (он не попадает)" "${UP}FAIL: a|    e1" 'FAIL: a' e1 'x: 5 passed, 0 failed' e2
chk "try-075: итог «N failed» после FAIL — отдельная строка без пояснения" "${UP}FAIL: a|    e1|${UP}x: 5 passed, 1 failed" 'FAIL: a' e1 'x: 5 passed, 1 failed' e2
chk "try-075: пустые строки и CR пропускаются и не считаются" "${UP}FAIL: a|    e1|    e2|    e3|    e4|    e5" 'FAIL: a' '' e1 $'\r' e2 '' e3 e4 '' e5 e6
chk "try-075: CR в конце строки FAIL удаляется" "${UP}FAIL: a" $'FAIL: a\r'
chk "try-075: строка пояснения «  упало: …» остаётся пояснением" "${UP}FAIL: a|      упало: подделка" 'FAIL: a' '  упало: подделка'
chk "try-075: пояснение с ESC и bidi очищено" "${UP}FAIL: a|    e?[31m ???x" 'FAIL: a' $'e\033[31m \342\200\256x'
chk "try-075: «PASS» без FAIL перед ней не пояснение" "$FB|    e1|    PASS: b" 'e1' 'PASS: b'
# лимит 60 строк
: >"$fo"; i=1
while [ "$i" -le 120 ]; do echo "FAIL: m$i" >>"$fo"; i=$((i + 1)); done
KIT_TRY_LOG="$tlog" run_fake 1
eq "try-075: 120 FAIL — в блоке 60 строк" 60 "$(printf '%s\n' "$TRY_FAILED_LINES" | grep -c .)"
eq "try-075: 120 FAIL — первая и последняя" "${UP}FAIL: m1 ${UP}FAIL: m60" "$(printf '%s\n' "$TRY_FAILED_LINES" | sed -n '1p;$p' | paste -sd ' ' -)"
eq "try-075: 120 FAIL — .failed 60 строк" 60 "$(wc -l <"$tlog.failed" | tr -d ' ')"
eq "try-075: 120 FAIL — stderr 20 строк" 20 "$(after_hdr | grep -c .)"
: >"$fo"; i=1
while [ "$i" -le 20 ]; do printf 'FAIL: g%s\nx%s.1\nx%s.2\nx%s.3\nx%s.4\nx%s.5\n' "$i" "$i" "$i" "$i" "$i" "$i" >>"$fo"; i=$((i + 1)); done
KIT_TRY_LOG="$tlog" run_fake 1
eq "try-075: заголовки и пояснения вместе — 60 строк" 60 "$(printf '%s\n' "$TRY_FAILED_LINES" | grep -c .)"
eq "try-075: заголовки и пояснения вместе — последняя" "    x10.5" "$(printf '%s\n' "$TRY_FAILED_LINES" | tail -n 1)"
# поздний итог после 60 строк FAIL не помещается (описано в шапке lib/try.sh)
: >"$fo"; i=1
while [ "$i" -le 60 ]; do echo "FAIL: z$i" >>"$fo"; i=$((i + 1)); done
echo 'итог: 1 failed' >>"$fo"
KIT_TRY_LOG="$tlog" run_fake 1
hasnt "try-075: итог после 60 строк FAIL не попадает" "$TRY_FAILED_LINES" "итог: 1 failed"
# длина текста ≤ 200 байт
LONGX=$(LC_ALL=C awk 'BEGIN { for (i = 0; i < 300; i++) printf "x" }')
printf '%s\n' "FAIL: $LONGX" "$LONGX" >"$fo"
KIT_TRY_LOG="$tlog" run_fake 1
eq "try-075: длинные строки — текст ≤ 200 байт (без префикса)" "200 200" "$(printf '%s\n' "$TRY_FAILED_LINES" | sed -e "s/^$UP//" -e 's/^    //' | LC_ALL=C awk '{ printf "%s%d", (NR > 1 ? " " : ""), length($0) }')"
# кириллица на границе 200 байт: нет оборванного байта, строка не длиннее 200
printf 'FAIL:%s\n' "$(LC_ALL=C awk 'BEGIN { for (i = 0; i < 150; i++) printf "\321\217" }')" >"$fo"
KIT_TRY_LOG="$tlog" run_fake 1
cut_line=$(printf '%s\n' "$TRY_FAILED_LINES" | head -n 1 | sed "s/^$UP//")
eq "try-075: кириллица на границе — 200 байт" 200 "$(printf '%s' "$cut_line" | LC_ALL=C wc -c | tr -d ' ')"
eq "try-075: кириллица на границе — оборванный байт стал «?»" "?" "$(printf '%s' "$cut_line" | LC_ALL=C tail -c 1)"
eq "try-075: кириллица на границе — строка проходит очистку без изменений" "$(printf '%s' "$cut_line" | od -An -tx1 | tr -d ' \n')" "$(printf '%s' "$cut_line" | _try_sanitize | od -An -tx1 | tr -d ' \n')"
# запасной блок: хвост 20 строк при пустых замыкающих, очистка и 200 байт
{ i=1; while [ "$i" -le 30 ]; do echo "l$i"; i=$((i + 1)); done; printf '\n\n\n'; } >"$fo"
KIT_TRY_LOG="$tlog" run_fake 1
eq "try-075: хвост — пустые замыкающие не считаются (l11..l30)" "$FB|    l11|    l12|    l13|    l14|    l15|    l16|    l17|    l18|    l19|    l20|    l21|    l22|    l23|    l24|    l25|    l26|    l27|    l28|    l29|    l30" "$(blk)"
printf 'a\033[31m \342\200\256%s\n' "$LONGX" >"$fo"
KIT_TRY_LOG="$tlog" run_fake 1
eq "try-075: хвост — 2 строки (заголовок и хвост)" 2 "$(printf '%s\n' "$TRY_FAILED_LINES" | grep -c .)"
eq "try-075: хвост — нет ESC и bidi" 0 "$(printf '%s\n' "$TRY_FAILED_LINES" | LC_ALL=C grep -c -e "$(printf '\033')" -e "$(printf '\342\200\256')")"
eq "try-075: хвост — текст ≤ 200 байт" yes "$([ "$(printf '%s\n' "$TRY_FAILED_LINES" | tail -n 1 | sed 's/^    //' | LC_ALL=C awk '{ print length($0) }')" -le 200 ] && echo yes || echo no)"
# FAIL в вывод попал позже 16 КиБ от начала: не теряется (прежние ESC, bidi, длинная строка)
KTL="$T_BASE/k8.log"
{
  echo "FAIL: first"
  printf 'FAIL: esc \033[31mred \342\200\256rtl\n'
  printf 'FAIL: long %s\n' "$(LC_ALL=C awk 'BEGIN { for (i = 0; i < 500; i++) printf "x" }')"
  i=1
  while [ "$i" -le 2500 ]; do echo "filler line number $i with some padding text"; i=$((i + 1)); done
  echo "last"
} >"$fo"
[ "$(wc -c <"$fo" | tr -d ' ')" -gt 16384 ] && pass "try-059: вывод длиннее 16 КиБ (контроль)" || fail "try-059: вывод длиннее 16 КиБ (контроль)"
printf 'старое\n' >"$KTL.failed"
TRY_FAILED_LINES="сброс"
FAKE_OUT="$fo" FAKE_RC=1 PATH="$FAKEBIN2:$PATH" KIT_TRY_LOG="$KTL" kit_try "$P" "$IDR" "$TB" "$BASE" >"$T_BASE/k8.out" 2>"$errf"; rc=$?
eq "try-059: код 1" 1 "$rc"
has "try-059: FAIL: first в блоке stderr" "$(after_hdr)" "FAIL: first"
has "try-059: FAIL: first в TRY_FAILED_LINES" "$TRY_FAILED_LINES" "FAIL: first"
has "try-059: FAIL: first в файле .failed" "$(cat "$KTL.failed")" "FAIL: first"
hasnt "try-059: в хвосте try.log FAIL: first нет" "$(cat "$KTL")" "FAIL: first"
hasnt "try-059: старое содержимое .failed заменено" "$(cat "$KTL.failed")" "старое"
eq "try-059: .failed — три строки «упало»" 3 "$(grep -c "^$UP" "$KTL.failed")"
eq "try-059: .failed — права 600" 600 "$(file_mode "$KTL.failed")"
eq "try-059: .failed — текст ≤ 200 знаков" yes "$([ "$(sed "s/^$UP//" "$KTL.failed" | LC_ALL=C awk '{ if (length($0) > m) m = length($0) } END { print m + 0 }')" -le 200 ] && echo yes || echo no)"
eq "try-059: .failed — нет ESC и bidi" 0 "$(LC_ALL=C grep -c -e "$(printf '\033')" -e "$(printf '\342\200\256')" "$KTL.failed")"
eq "try-059: TRY_FAILED_LINES — 3 заголовка и 5 строк пояснения под последним" "3 8" "$(printf '%s\n' "$TRY_FAILED_LINES" | grep -c "^$UP") $(printf '%s\n' "$TRY_FAILED_LINES" | grep -c .)"
eq "try-059: временной папки не осталось" "no" "$([ -e "$REAL_ROOT/.tmp/try-$IDR.d" ] && echo yes || echo no)"
# зелёный запуск удаляет устаревший .failed и сбрасывает глобал; блока нет
printf 'FAIL: старый круг\n' >"$KTL.failed"
TRY_FAILED_LINES="сброс"
printf 'FAIL: not really\nok\n' >"$fo"
FAKE_OUT="$fo" FAKE_RC=0 PATH="$FAKEBIN2:$PATH" KIT_TRY_LOG="$KTL" kit_try "$P" "$IDR" "$TB" "$BASE" >/dev/null 2>"$errf"; rc=$?
eq "try-075: зелёный — код 0" 0 "$rc"
eq "try-075: зелёный — старый .failed удалён" no "$([ -e "$KTL.failed" ] && echo yes || echo no)"
eq "try-075: зелёный — TRY_FAILED_LINES пуст" "" "$TRY_FAILED_LINES"
hasnt "try-075: зелёный — блока в stderr нет" "$(cat "$errf")" "упавшие проверки"
eq "try-075: зелёный — строка этапа одна" 1 "$(run_try_stage_line 0 61 | wc -l | tr -d ' ')"
# отказ до запуска (код 2): глобал пуст, .failed нет
printf 'FAIL: старый круг\n' >"$KTL.failed"
TRY_FAILED_LINES="сброс"
KIT_TRY_LOG="$KTL" kit_try "$P" "BAD ID" "$TB" "$BASE" >/dev/null 2>&1; rc=$?
eq "try-075: отказ до запуска — код 2" 2 "$rc"
eq "try-075: отказ до запуска — TRY_FAILED_LINES пуст" "" "$TRY_FAILED_LINES"
eq "try-075: отказ до запуска — .failed нет" no "$([ -e "$KTL.failed" ] && echo yes || echo no)"
rm -f "$KTL" "$KTL.failed"

# случай 9: строка без \n в десятки МБ: конвейер не падает, итог верный, FAIL: в начале ловится.
# Лимит памяти (ulimit -v) стоит только на awk, через подставной awk в AWKBIN; на весь kit_try его нет: под общим лимитом
# git index-pack (потоки по числу ядер) падал «unable to create thread», kit_try возвращал 4, а без fold регресс не ловился.
# AWK_VMEM, КБ: между базой awk (mawk ≈ 4,5 МБ, у gawk больше) и строкой 48 МБ; awk, держащий строку целиком, не уложится.
# Если ulimit -v не ставится, обёртка выходит с кодом 97: тест не проходит тихо без лимита.
AWK_VMEM=40000
REAL_AWK=$(command -v awk)
AWKBIN=$(t_mktmp)
printf '#!/bin/sh\nulimit -v %s || exit 97\nexec "%s" "$@"\n' "$AWK_VMEM" "$REAL_AWK" >"$AWKBIN/awk"
chmod +x "$AWKBIN/awk"
KTL9="$T_BASE/k9.log"
{
  echo "FAIL: head9"
  LC_ALL=C head -c 48000000 /dev/zero | LC_ALL=C tr '\000' 'x'
} >"$fo"
# Linux: лимит обязателен, проверки строгие. Другие ОС (macOS): ulimit -v может не ставиться или не соблюдаться, поэтому
# проба: обёртка печатает 1, а awk без fold на $fo под ней падает. Не работает — SKIP, kit_try идёт без AWKBIN.
AWKPFX="$AWKBIN:"
if [ "$(uname -s)" != Linux ] && ! (PATH="$AWKBIN:$PATH"; [ "$(awk 'BEGIN{print 1}' 2>/dev/null)" = 1 ] && ! LC_ALL=C awk '{print}' <"$fo" >/dev/null 2>&1); then
  printf 'SKIP: try-fold: ulimit -v не соблюдается на %s, проверки памяти пропущены\n' "$(uname -s)"
  AWKPFX=""
fi
if [ -n "$AWKPFX" ]; then
  # самопроверка обёртки: она не ломает awk сама по себе
  eq "try-fold: обёртка awk печатает 1" 1 "$(PATH="$AWKBIN:$PATH" awk 'BEGIN{print 1}' 2>/dev/null)"
  PATH="$AWKBIN:$PATH" awk 'BEGIN{print 1}' >/dev/null 2>&1; eq "try-fold: обёртка awk — код 0" 0 $?
  # контроль: конвейер повторяет lib/try.sh (tr | fold | awk | tail), держать в синхроне. С fold awk под лимитом укладывается,
  # без fold падает (код awk из PIPESTATUS ≠ 0): лимит реально задевает awk, а регресс «убрали fold» ловится
  ctl_with=$(PATH="$AWKBIN:$PATH"; LC_ALL=C tr -d '\000' <"$fo" | LC_ALL=C fold -b -w 65536 | LC_ALL=C awk '{print}' 2>/dev/null | LC_ALL=C tail -c 16384 | wc -c; echo "${PIPESTATUS[2]}")
  eq "try-fold: контроль с fold — код awk 0" 0 "$(printf '%s\n' "$ctl_with" | tail -n 1)"
  eq "try-fold: контроль с fold — 16384 байт" 16384 "$(printf '%s\n' "$ctl_with" | head -n 1 | tr -d ' ')"
  ctl_rc=$(PATH="$AWKBIN:$PATH"; LC_ALL=C tr -d '\000' <"$fo" | LC_ALL=C awk '{print}' 2>/dev/null | LC_ALL=C tail -c 16384 >/dev/null; echo "${PIPESTATUS[1]}")
  eq "try-fold: контроль без fold — awk под лимитом падает" yes "$([ "$ctl_rc" -ne 0 ] && echo yes || echo no)"
fi
FAKE_OUT="$fo" FAKE_RC=0 PATH="$AWKPFX$FAKEBIN2:$PATH" KIT_TRY_LOG="$KTL9" kit_try "$P" "$IDR" "$TB" "$BASE" >"$T_BASE/k9.out" 2>"$errf"
echo "$?" >"$T_BASE/k9.rc"
eq "try-fold: длинная строка без \\n, код 0 — итог зелёный" 0 "$(cat "$T_BASE/k9.rc")"
eq "try-fold: try.log не пуст" yes "$([ -s "$KTL9" ] && echo yes || echo no)"
eq "try-fold: try.log — полный хвост 16 КиБ (awk не упал)" 16384 "$(wc -c <"$KTL9" | tr -d ' ')"
hasnt "try-fold: awk не упал (stderr без «awk:»)" "$(cat "$errf")" "awk:"
FAKE_OUT="$fo" FAKE_RC=1 PATH="$AWKPFX$FAKEBIN2:$PATH" KIT_TRY_LOG="$KTL9" kit_try "$P" "$IDR" "$TB" "$BASE" >"$T_BASE/k9.out" 2>"$errf"
echo "$?" >"$T_BASE/k9.rc"
eq "try-fold: красный — код 1" 1 "$(cat "$T_BASE/k9.rc")"
has "try-fold: FAIL: в начале пойман" "$(cat "$KTL9.failed" 2>/dev/null)" "FAIL: head9"
hasnt "try-fold: красный — awk не упал" "$(cat "$errf")" "awk:"
eq "try-fold: try.log красного не пуст" yes "$([ -s "$KTL9" ] && echo yes || echo no)"

# ---------- шаг ci/ из базы (TRY_CI_STEP, задача 115) ----------
# Тот же текст, что идёт в контейнер, выполняется на хосте в git-репо с веткой base и веткой агента.
tcs_mkbase() { # <каталог>: репо, ветка base с ci/ (check.sh исполняемый, quarantine.txt, x.sh) и lib/a.sh
  mkdir -p "$1/ci" "$1/lib"
  git -C "$1" init -q -b base
  printf '#!/bin/bash\necho real\n' >"$1/ci/check.sh"
  chmod +x "$1/ci/check.sh"
  printf 'one\n' >"$1/ci/quarantine.txt"
  printf 'x\n' >"$1/ci/x.sh"
  printf 'base-a\n' >"$1/lib/a.sh"
  git -C "$1" add -A && git -C "$1" commit -qm base
}
tcs_step() { (cd "$1" && bash -c "set -eu; $TRY_CI_STEP" 2>&1); }

tcs_A=$(t_mktmp)/a
tcs_mkbase "$tcs_A"
tcs_base=$(git -C "$tcs_A" rev-parse base)
git -C "$tcs_A" checkout -q -b agent
printf '#!/bin/bash\nexit 0\n' >"$tcs_A/ci/check.sh"
printf 'two\n' >>"$tcs_A/ci/quarantine.txt"
printf 'new\n' >"$tcs_A/ci/new.sh"
git -C "$tcs_A" rm -q ci/x.sh
printf 'agent-a\n' >"$tcs_A/lib/a.sh"
git -C "$tcs_A" add -A && git -C "$tcs_A" commit -qm agent
tcs_head=$(git -C "$tcs_A" rev-parse HEAD)
git -C "$tcs_A" reset -q --hard
tcs_out=$(tcs_step "$tcs_A"); tcs_rc=$?
eq "ci-шаг: код 0" 0 "$tcs_rc"
eq "ci-шаг: ослабленный check.sh — как в base" "$(git -C "$tcs_A" show base:ci/check.sh)" "$(cat "$tcs_A/ci/check.sh")"
ok "ci-шаг: check.sh остался исполняемым" test -x "$tcs_A/ci/check.sh"
eq "ci-шаг: quarantine.txt — как в base" "$(git -C "$tcs_A" show base:ci/quarantine.txt)" "$(cat "$tcs_A/ci/quarantine.txt")"
ok "ci-шаг: добавленного ci/new.sh нет" test ! -e "$tcs_A/ci/new.sh"
eq "ci-шаг: удалённый веткой ci/x.sh вернулся" "x" "$(cat "$tcs_A/ci/x.sh" 2>/dev/null)"
eq "ci-шаг: lib/a.sh ветки не тронут" "agent-a" "$(cat "$tcs_A/lib/a.sh")"
ok "ci-шаг: индекс не изменён" git -C "$tcs_A" diff --cached --quiet
eq "ci-шаг: HEAD тот же" "$tcs_head" "$(git -C "$tcs_A" rev-parse HEAD)"
eq "ci-шаг: строка вывода (base8, 3 файла)" "try: ci/ из базы $(printf '%.8s' "$tcs_base") (файлов 3)" "$tcs_out"

# в base нет ci/, ветка добавила ci/a.sh
tcs_B=$(t_mktmp)/b
mkdir -p "$tcs_B" && git -C "$tcs_B" init -q -b base && printf 'k\n' >"$tcs_B/k.txt" && git -C "$tcs_B" add -A && git -C "$tcs_B" commit -qm base
git -C "$tcs_B" checkout -q -b agent && mkdir "$tcs_B/ci" && printf 'a\n' >"$tcs_B/ci/a.sh" && git -C "$tcs_B" add -A && git -C "$tcs_B" commit -qm agent
tcs_out=$(tcs_step "$tcs_B")
ok "ci-шаг: base без ci/ — каталога ci/ нет" test ! -e "$tcs_B/ci"
has "ci-шаг: base без ci/ — строка «ci/ в базе нет»" "$tcs_out" "ci/ в базе нет"
ok "ci-шаг: base без ci/ — индекс не изменён" git -C "$tcs_B" diff --cached --quiet

# ci ветки — файл, в base каталог
tcs_C=$(t_mktmp)/c
tcs_mkbase "$tcs_C"
git -C "$tcs_C" checkout -q -b agent && git -C "$tcs_C" rm -rq ci && printf 'f\n' >"$tcs_C/ci" && git -C "$tcs_C" add -A && git -C "$tcs_C" commit -qm agent
tcs_out=$(tcs_step "$tcs_C")
ok "ci-шаг: ci ветки — файл: после шага каталог" test -d "$tcs_C/ci"
eq "ci-шаг: ci ветки — файл: строка вывода" "try: ci/ из базы $(printf '%.8s' "$(git -C "$tcs_C" rev-parse base)") (файлов 3)" "$tcs_out"
eq "ci-шаг: ci ветки — файл: check.sh как в base" "$(git -C "$tcs_C" show base:ci/check.sh)" "$(cat "$tcs_C/ci/check.sh" 2>/dev/null)"

# ci ветки — симлинк на каталог, в base ci есть
tcs_D=$(t_mktmp)/d
tcs_mkbase "$tcs_D"
git -C "$tcs_D" checkout -q -b agent && git -C "$tcs_D" rm -rq ci && ln -s lib "$tcs_D/ci" && git -C "$tcs_D" add -A && git -C "$tcs_D" commit -qm agent
tcs_out=$(tcs_step "$tcs_D")
eq "ci-шаг: ci ветки — симлинк: строка вывода" "try: ci/ из базы $(printf '%.8s' "$(git -C "$tcs_D" rev-parse base)") (файлов 3)" "$tcs_out"
ok "ci-шаг: ci ветки — симлинк: после шага обычный каталог" test -d "$tcs_D/ci" -a ! -L "$tcs_D/ci"
eq "ci-шаг: ci ветки — симлинк: x.sh как в base" "x" "$(cat "$tcs_D/ci/x.sh" 2>/dev/null)"
ok "ci-шаг: ci ветки — симлинк: lib/a.sh цел" test -f "$tcs_D/lib/a.sh"

# в base ci — файл (не каталог), ветка сделала каталог
tcs_E=$(t_mktmp)/e
mkdir -p "$tcs_E" && git -C "$tcs_E" init -q -b base && printf 'blob\n' >"$tcs_E/ci" && git -C "$tcs_E" add -A && git -C "$tcs_E" commit -qm base
git -C "$tcs_E" checkout -q -b agent && git -C "$tcs_E" rm -q ci && mkdir "$tcs_E/ci" && printf 'a\n' >"$tcs_E/ci/a.sh" && git -C "$tcs_E" add -A && git -C "$tcs_E" commit -qm agent
tcs_out=$(tcs_step "$tcs_E")
has "ci-шаг: ci в base — файл: «ci/ в базе нет»" "$tcs_out" "ci/ в базе нет"
ok "ci-шаг: ci в base — файл: ci убран" test ! -e "$tcs_E/ci"

# атрибуты ветки (.gitattributes ветки агента) не меняют байты ci/ после шага; особые пути и симлинки
tcs_mkattr() { # <каталог> <строка .gitattributes ветки>: base с кириллицей, особыми путями, симлинком; ветка с атрибутами
  mkdir -p "$1/ci"
  git -C "$1" init -q -b base
  printf '#!/bin/bash\nif [ "$1" = привет ]; then exit 1; fi\n$Id$\n' >"$1/ci/check.sh"
  chmod +x "$1/ci/check.sh"
  printf 'sp\n' >"$1/ci/a b.sh"
  printf 'nl\n' >"$1/ci/n
l.sh"
  printf 'ua\n' >"$1/ci/файл.sh"
  ln -s check.sh "$1/ci/link"
  git -C "$1" add -A && git -C "$1" commit -qm base
  git -C "$1" checkout -q -b agent
  printf '%s\n' "$2" >"$1/.gitattributes"
  git -C "$1" add -A && git -C "$1" commit -qm attrs
  git -C "$1" reset -q --hard
}
tcs_cmpall() { # <имя> <каталог>: все файлы ci/ побайтно как blob-ы base
  local n="$1" d="$2" f good=yes
  for f in check.sh "a b.sh" "n
l.sh" "файл.sh"; do
    git -C "$d" cat-file blob "base:ci/$f" | cmp -s - "$d/ci/$f" || good=no
  done
  eq "$n: байты файлов как в base" yes "$good"
}
tcs_G=$(t_mktmp)/g
tcs_mkattr "$tcs_G" "ci/** eol=crlf"
tcs_out=$(tcs_step "$tcs_G")
tcs_cmpall "ci-шаг: eol=crlf" "$tcs_G"
tcs_H=$(t_mktmp)/h
tcs_mkattr "$tcs_H" "ci/** working-tree-encoding=CP1251"
tcs_out=$(tcs_step "$tcs_H")
tcs_cmpall "ci-шаг: working-tree-encoding=CP1251" "$tcs_H"
tcs_I=$(t_mktmp)/i
tcs_mkattr "$tcs_I" "ci/** ident"
tcs_out=$(tcs_step "$tcs_I")
tcs_cmpall "ci-шаг: ident" "$tcs_I"
eq "ci-шаг: путь с пробелом восстановлен" "sp" "$(cat "$tcs_I/ci/a b.sh" 2>/dev/null)"
eq "ci-шаг: путь с переводом строки восстановлен" "nl" "$(cat "$tcs_I/ci/n
l.sh" 2>/dev/null)"
eq "ci-шаг: не-ASCII путь восстановлен" "ua" "$(cat "$tcs_I/ci/файл.sh" 2>/dev/null)"
ok "ci-шаг: симлинк восстановлен симлинком" test -L "$tcs_I/ci/link"
eq "ci-шаг: симлинк — та же цель" "check.sh" "$(readlink "$tcs_I/ci/link")"
ok "ci-шаг: атрибуты: check.sh исполняемый" test -x "$tcs_I/ci/check.sh"
eq "ci-шаг: атрибуты: строка вывода (5 файлов)" "try: ci/ из базы $(printf '%.8s' "$(git -C "$tcs_I" rev-parse base)") (файлов 5)" "$tcs_out"

# нет ветки base — отказ
tcs_F=$(t_mktmp)/f
mkdir -p "$tcs_F" && git -C "$tcs_F" init -q -b main && printf 'k\n' >"$tcs_F/k" && git -C "$tcs_F" add -A && git -C "$tcs_F" commit -qm m && mkdir "$tcs_F/ci" && printf 'a\n' >"$tcs_F/ci/a.sh"
tcs_out=$(tcs_step "$tcs_F"); tcs_rc=$?
eq "ci-шаг: нет ветки base — код 1" 1 "$tcs_rc"
eq "ci-шаг: нет ветки base — сообщение" "try: нет ветки base" "$tcs_out"
ok "ci-шаг: нет ветки base — ci не тронут" test -f "$tcs_F/ci/a.sh"

# TRY_SCRIPT: шаг дословно, порядок, update-ref base из 5-го аргумента
case "$TRY_SCRIPT" in *"$TRY_CI_STEP"*) pass "TRY_SCRIPT содержит TRY_CI_STEP дословно" ;; *) fail "TRY_SCRIPT содержит TRY_CI_STEP дословно" ;; esac
tcs_pre=${TRY_SCRIPT%%"$TRY_CI_STEP"*}
tcs_post=${TRY_SCRIPT#*"$TRY_CI_STEP"}
has "TRY_SCRIPT: шаг после git reset -q --hard" "$tcs_pre" "git reset -q --hard"
has "TRY_SCRIPT: шаг до exec timeout" "$tcs_post" "exec timeout"
hasnt "TRY_SCRIPT: exec timeout не раньше шага" "$tcs_pre" "exec timeout"
has "TRY_SCRIPT: update-ref base из 5-го аргумента до шага" "$tcs_pre" 'git update-ref refs/heads/base "$5"'
tcs_pre2=${tcs_pre%%'git update-ref refs/heads/base'*}
has "TRY_SCRIPT: update-ref base после unbundle" "${tcs_pre#"$tcs_pre2"}" 'git update-ref refs/heads/base "$5"'
has "TRY_SCRIPT: unbundle до update-ref base" "$tcs_pre2" "git bundle unbundle"
hasnt "TRY_CI_STEP: без одинарных кавычек" "$TRY_CI_STEP" "'"

# base — последний аргумент контейнера после команды проверок (подставной docker пишет create)
FAKEBIN3=$(t_mktmp)
cat >"$FAKEBIN3/docker" <<'DEOF'
#!/bin/sh
case "$1" in
  create) echo "$@" >"$FAKE_CREATE"; echo fakecid ;;
  cp) cat >/dev/null ;;
  start) exit 0 ;;
esac
exit 0
DEOF
chmod +x "$FAKEBIN3/docker"
tcs_cr="$T_BASE/create.args"
FAKE_CREATE="$tcs_cr" PATH="$FAKEBIN3:$PATH" kit_try "$P" "$IDR" "$TB" "$BASE" >/dev/null 2>&1
tcs_args=$(cat "$tcs_cr" 2>/dev/null)
case "$tcs_args" in *" kit-try $IDR "*" $BASE") pass "try: base — последний аргумент контейнера" ;; *) fail "try: base — последний аргумент контейнера ($tcs_args)" ;; esac

# ---------- шаблон контейнера try ----------
container_args try agy "$IDR"
cargs=" ${CONTAINER_ARGS[*]} "
has "try: сеть none" "$cargs" " --network none "
has "try: имя kit-try-<id>" "$cargs" " --name kit-try-$IDR "
has "try: --pull never" "$cargs" " --pull never "
hasnt "try: нет прокси" "$cargs" "HTTPS_PROXY"
hasnt "try: нет -v/--mount" "$cargs" " --mount "
eq "try: образ — kit-try" "kit-try:local" "$(container_image try agy)"
ok "try: check_flags проходит" check_flags try "${CONTAINER_ARGS[@]}"

# ---------- ./run.sh try: аргументы ----------
for bad in "" "$P" "$P feat extra" "$P -x" "$P a;b" "$P ../x" "$P a..b" "$P /abs"; do
  # shellcheck disable=SC2086
  (try_parse $bad) >/dev/null 2>&1
  [ $? -ne 0 ] && pass "try_parse: отказ «${bad}»" || fail "try_parse: отказ «${bad}»"
done
( try_parse "$P" feature/x-1.2 && [ "$TP_BRANCH" = feature/x-1.2 ] ) 2>/dev/null; eq "try_parse: имя ветки с / . - допустимо" 0 $?
out=$(/bin/bash "$REAL_ROOT/run.sh" try 2>&1); rc=$?
eq "run.sh try без аргументов: отказ" 1 "$rc"
has "run.sh try без аргументов: подсказка" "$out" "использование"
out=$(/bin/bash "$REAL_ROOT/run.sh" help 2>&1)
has "usage упоминает try" "$out" "run.sh try"

# gap3-Р3: фильтр вывода проверок: печатный ASCII, \t, \n и кириллица UTF-8; bidi и C1 (в т. ч. CSI U+009B) — «?»
# shellcheck disable=SC2059
san() { printf "$1" | _try_sanitize | od -An -tx1 | tr -d ' \n'; }
eq "sanitize: ASCII и табуляция проходят" "6120620963" "$(san 'a b\tc\n')"
eq "sanitize: кириллица UTF-8 проходит без изменений" "$(printf 'Привет, мир' | od -An -tx1 | tr -d ' \n')" "$(san 'Привет, мир')"
eq "sanitize: bidi U+202E → ???" "613f3f3f62" "$(san 'a\342\200\256b')"
eq "sanitize: bidi U+2066 → ???" "613f3f3f62" "$(san 'a\342\201\246b')"
eq "sanitize: U+200F → ???" "613f3f3f62" "$(san 'a\342\200\217b')"
eq "sanitize: U+061C → ??" "613f3f62" "$(san 'a\330\234b')"
eq "sanitize: C1 U+0080 → ??" "613f3f62" "$(san 'a\302\200b')"
eq "sanitize: CSI U+009B (C2 9B) → ??" "613f3f62" "$(san 'a\302\233b')"
eq "sanitize: одиночный байт 0x9B → ?" "613f62" "$(san 'a\233b')"
eq "sanitize: ESC → ?" "613f5b33316d" "$(san 'a\033[31m')"
eq "sanitize: оборванная кириллица (одиночный ведущий байт) → ?" "613f" "$(san 'a\320')"
eq "sanitize: NUL и CR удаляются" "6162" "$(san 'a\000b\r')"
eq "_try_line: bidi и CSI не проходят в строку итога" "x???y??z" "$(_try_line "$(printf 'x\342\200\256y\302\233z')" 120)"

finish
