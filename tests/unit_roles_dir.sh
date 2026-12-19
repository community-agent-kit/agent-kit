#!/usr/bin/env bash
# Unit-тесты KIT_ROLES_DIR: kit_roles_dir, kit_gen, kit_load и check_roles.
# Без Docker и без живых агентов.
# shellcheck disable=SC2030,SC2031,SC2015,SC2154
set -uo pipefail
# shellcheck source=tests/harness.sh
. "$(dirname "${BASH_SOURCE[0]}")/harness.sh"
REAL_ROOT="$T_ROOT"
# shellcheck source=run.sh
. "$REAL_ROOT/run.sh"
trap t_cleanup_tmps EXIT

kit_load

# ---------- Тест 0: пустой KIT_ROLES_DIR — отказ с подсказкой ----------
err0=$(KIT_ROLES_DIR="" kit_roles_dir 2>&1 >/dev/null); rc0=$?
eq "Тест 0: пустой KIT_ROLES_DIR — код 1" 1 "$rc0"
has "Тест 0: подсказка называет репозиторий ролей" "$err0" "github.com/community-agent-kit/agents-jobs"
has "Тест 0: подсказка называет KIT_ROLES_DIR=" "$err0" "KIT_ROLES_DIR=~/agents-jobs/roles"
( KIT_ROLES_DIR="" kit_gen agy ) >/dev/null 2>&1
eq "Тест 0: kit_gen при пустом KIT_ROLES_DIR отказывает" 1 $?

# ---------- Тест 1: склейка побайтно совпадает с эталоном (роли из фикстуры) ----------
ST1=$(t_mktmp)/state
REF=$(t_mktmp)/ref
mkdir -p "$REF"

(
  export KIT_STATE="$ST1"
  KIT_ROLES_DIR="$T_ROLES_FIXTURE"
  kit_gen agy && kit_gen opencode
)
eq "Тест 1: kit_gen без KIT_ROLES_DIR завершается с кодом 0" 0 $?

for r in $KIT_ROLES; do
  # эталон agy
  {
    sed -E -e "s/__AGY_EXEC_POLICY__/$AGY_EXEC_POLICY/g" "$REAL_ROOT/heads/agy/$r.head"
    printf '\n'
    cat "$(kit_role_file "$T_ROLES_FIXTURE" "$r")"
  } >"$REF/agy-$r.md"
  if cmp -s "$REF/agy-$r.md" "$ST1/gen/agy/agents/$r.md"; then
    pass "Тест 1: agy/$r.md побайтно совпадает с эталоном"
  else
    fail "Тест 1: agy/$r.md не совпадает с эталоном"
  fi

  # эталон opencode
  m=""
  case " $KIT_MODEL_ROLES " in
    *" $r "*)
      mvar=$(kit_role_model_var opencode "$r")
      m="${!mvar}"
      ;;
  esac
  {
    if [ -n "$m" ]; then
      awk -v m="$m" 'NR == 1 { print; if ($0 == "---") print "model: " m; next } { print }' "$REAL_ROOT/heads/opencode/$r.head"
    else
      cat "$REAL_ROOT/heads/opencode/$r.head"
    fi
    printf '\n'
    cat "$(kit_role_file "$T_ROLES_FIXTURE" "$r")"
  } >"$REF/opencode-$r.md"
  if cmp -s "$REF/opencode-$r.md" "$ST1/gen/opencode/agents/$r.md"; then
    pass "Тест 1: opencode/$r.md побайтно совпадает с эталоном"
  else
    fail "Тест 1: opencode/$r.md не совпадает с эталоном"
  fi
done

# ---------- Тест 2: KIT_ROLES_DIR на временную копию roles/ ----------
COPY_ROLES=$(t_mktmp)/roles-copy
mkdir -p "$COPY_ROLES"
cp "$T_ROLES_FIXTURE"/*.md "$COPY_ROLES/"
ST2=$(t_mktmp)/state

(
  export KIT_STATE="$ST2"
  export KIT_ROLES_DIR="$COPY_ROLES"
  kit_gen agy && kit_gen opencode
)
eq "Тест 2: kit_gen с KIT_ROLES_DIR завершается с кодом 0" 0 $?

for a in agy opencode; do
  for r in $KIT_ROLES; do
    if cmp -s "$ST1/gen/$a/agents/$r.md" "$ST2/gen/$a/agents/$r.md"; then
      pass "Тест 2: $a/$r.md побайтно совпадает с базовым вариантом"
    else
      fail "Тест 2: $a/$r.md отличается от базового варианта"
    fi
  done
done

# Изменение роли во внешней папке отражается в результате kit_gen
printf '\n# custom-marker-kit3\n' >>"$COPY_ROLES/0-manager.md"
(
  export KIT_STATE="$ST2"
  export KIT_ROLES_DIR="$COPY_ROLES"
  kit_gen agy
)
eq "Тест 2: повторный kit_gen с изменённой внешней ролью" 0 $?
if grep -q '# custom-marker-kit3' "$ST2/gen/agy/agents/manager.md"; then
  pass "Тест 2: внешняя роль подхватилась в state/gen"
else
  fail "Тест 2: внешняя роль не подхватилась в state/gen"
fi

# ---------- Тест 3: KIT_ROLES_DIR=~/my-roles ----------
mkdir -p "$HOME/my-roles"
cp "$T_ROLES_FIXTURE"/*.md "$HOME/my-roles/"
ST3=$(t_mktmp)/state

got_dir=$(KIT_ROLES_DIR="~/my-roles" kit_roles_dir 2>/dev/null)
eq "Тест 3: kit_roles_dir раскрывает ~" "$HOME/my-roles" "$got_dir"
(
  export KIT_STATE="$ST3"
  export KIT_ROLES_DIR="~/my-roles"
  kit_gen agy && kit_gen opencode
)
eq "Тест 3: kit_gen с KIT_ROLES_DIR=~/my-roles успешен" 0 $?
if cmp -s "$ST1/gen/agy/agents/manager.md" "$ST3/gen/agy/agents/manager.md"; then
  pass "Тест 3: agy/manager.md совпадает с эталоном"
else
  fail "Тест 3: agy/manager.md не совпадает с эталоном"
fi

# ---------- Тест 4: негативные сценарии ----------
BAD_MISSING_ROLE=$(t_mktmp)/missing-role
mkdir -p "$BAD_MISSING_ROLE"
cp "$T_ROLES_FIXTURE"/*.md "$BAD_MISSING_ROLE/"
rm -f "$BAD_MISSING_ROLE/4-auditor.md"

BAD_LINK_ROLE=$(t_mktmp)/link-role
mkdir -p "$BAD_LINK_ROLE"
cp "$T_ROLES_FIXTURE"/*.md "$BAD_LINK_ROLE/"
rm -f "$BAD_LINK_ROLE/4-auditor.md"
ln -s "$T_ROLES_FIXTURE/4-auditor.md" "$BAD_LINK_ROLE/4-auditor.md"

SYMLINK_PARENT=$(t_mktmp)
ln -s "$COPY_ROLES" "$SYMLINK_PARENT/link_roles"

check_neg_case() {
  local label="$1" bad_val="$2" expect_sub="$3"
  local st_neg err_file rc
  st_neg=$(t_mktmp)/state
  err_file=$(t_mktmp)/err.txt

  rc=0
  ( KIT_ROLES_DIR="$bad_val" kit_roles_dir ) >"$err_file.out" 2>"$err_file" || rc=$?
  eq "Тест 4 ($label): kit_roles_dir код 1" 1 "$rc"
  eq "Тест 4 ($label): kit_roles_dir stdout пуст" "" "$(cat "$err_file.out")"
  has "Тест 4 ($label): kit_roles_dir причина в stderr" "$(cat "$err_file")" "$expect_sub"

  for a in agy opencode; do
    rc=0
    (
      export KIT_STATE="$st_neg"
      export KIT_ROLES_DIR="$bad_val"
      kit_gen "$a"
    ) >/dev/null 2>"$err_file" || rc=$?
    eq "Тест 4 ($label): kit_gen $a код 1" 1 "$rc"
    has "Тест 4 ($label): kit_gen $a причина в stderr" "$(cat "$err_file")" "$expect_sub"
    if [ ! -e "$st_neg/gen" ]; then
      pass "Тест 4 ($label): kit_gen $a не создал state/gen"
    else
      fail "Тест 4 ($label): kit_gen $a создал state/gen при ошибке"
    fi
  done
}

check_neg_case "несуществующий каталог" "/no/such/roles/dir/kit3" "каталог не найден"
check_neg_case "нет одной из ролей" "$BAD_MISSING_ROLE" "auditor.md"
check_neg_case "символьная ссылка вместо файла роли" "$BAD_LINK_ROLE" "auditor.md — символьная ссылка"
check_neg_case "относительный путь" "roles" "абсолютный путь"
check_neg_case "символьная ссылка без /" "$SYMLINK_PARENT/link_roles" "символьная ссылка"
check_neg_case "символьная ссылка с /" "$SYMLINK_PARENT/link_roles/" "символьная ссылка"

# ---------- Тест 5: kit_load и check_roles ----------
EK=$(t_mktmp)/kit-copy
mkdir -p "$EK"
cp -R "$REAL_ROOT/run.sh" "$REAL_ROOT/lib" "$REAL_ROOT/roles" "$REAL_ROOT/heads" "$EK/"

# 5a: kit.env содержит KIT_ROLES_DIR=<путь>
sed "s|^KIT_ROLES_DIR=.*|KIT_ROLES_DIR=$COPY_ROLES|" "$REAL_ROOT/kit.env" >"$EK/kit.env"
got_loaded=$(
  KIT_ROOT="$EK"
  KIT_ROLES_DIR=""
  kit_load
  printf '%s' "$KIT_ROLES_DIR"
)
eq "Тест 5a: kit_load загружает KIT_ROLES_DIR из kit.env" "$COPY_ROLES" "$got_loaded"

# 5b: kit.env содержит KIT_ROLES_DIR= (пусто), но окружение задаёт KIT_ROLES_DIR
sed "s|^KIT_ROLES_DIR=.*|KIT_ROLES_DIR=|" "$REAL_ROOT/kit.env" >"$EK/kit.env"
got_env=$(
  KIT_ROOT="$EK"
  export KIT_ROLES_DIR="$COPY_ROLES"
  kit_load
  printf '%s' "$KIT_ROLES_DIR"
)
eq "Тест 5b: kit_load не затирает непустой KIT_ROLES_DIR из окружения" "$COPY_ROLES" "$got_env"

# 5c: kit.env содержит KIT_ROLES_DIR= и окружение пусто -> пусто
got_empty=$(
  KIT_ROOT="$EK"
  KIT_ROLES_DIR=""
  kit_load
  printf '%s' "$KIT_ROLES_DIR"
)
eq "Тест 5c: kit_load оставляет KIT_ROLES_DIR пустым, если пусто и в kit.env и в окружении" "" "$got_empty"

# 5d: check_roles при валидной KIT_ROLES_DIR
PROBLEMS=""
(
  KIT_ROLES_DIR="$COPY_ROLES"
  PROBLEMS=""
  check_roles
  [ -z "$PROBLEMS" ]
)
eq "Тест 5d: check_roles проходит при валидной KIT_ROLES_DIR" 0 $?

# 5e: check_roles при невалидной KIT_ROLES_DIR регистрирует проблему
err_problems=$(
  KIT_ROLES_DIR="/no/such/roles/dir/kit3"
  PROBLEMS=""
  check_roles
  printf '%s' "$PROBLEMS"
)
has "Тест 5e: check_roles регистрирует проблему при невалидной KIT_ROLES_DIR" "$err_problems" "каталог не найден"

finish
