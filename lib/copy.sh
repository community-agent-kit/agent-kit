#!/usr/bin/env bash
# Рабочая копия kit: install / update / rollback. Подключается из run.sh (source).
# Рабочая копия — отдельный клон с отсоединённым HEAD на проверенной версии; правки kit живут в мастерской и доходят
# до копии только этими командами. Предыдущая версия копии — в $KIT_STATE/copies/<имя каталога копии>.prev.

# copy_name: имя каталога этой копии.
copy_name() { basename "$(kit_copy_path)"; }

# copy_key: ключ записей копии: <имя каталога>-<6 hex хеша физического пути>.
copy_key() {
  local p h
  p=$(kit_copy_path) || return 1
  if command -v sha256sum >/dev/null 2>&1; then
    h=$(printf '%s' "$p" | sha256sum | cut -c1-6)
  elif command -v shasum >/dev/null 2>&1; then
    h=$(printf '%s' "$p" | shasum -a 256 | cut -c1-6)
  else
    h=$(printf '%s' "$p" | cksum | awk '{ printf "%06x", $1 % 16777216 }')
  fi
  printf '%s-%s\n' "$(basename "$p")" "$h"
}

# copy_prev_file: файл с коммитом, на котором копия была до последнего update.
copy_prev_file() { printf '%s/copies/%s.prev\n' "$(kit_state_dir)" "$(copy_key)"; }

# copy_tags_file: список меток образов, собранных этой копией.
copy_tags_file() { printf '%s/copies/%s.tags\n' "$(kit_state_dir)" "$(copy_key)"; }

# copy_migrate_prev: старый файл copies/<имя>.prev переносится в новое имя один раз, если нового нет
# и коммит из старого есть в истории этой копии.
copy_migrate_prev() {
  local old new c
  old="$(kit_state_dir)/copies/$(copy_name).prev"
  new=$(copy_prev_file)
  [ ! -e "$new" ] && [ -s "$old" ] || return 0
  c=$(head -n 1 "$old")
  kit_git -C "$(kit_copy_path)" cat-file -e "$c^{commit}" 2>/dev/null || return 0
  mv "$old" "$new" && info "запись отката перенесена: $old → $new"
}

# copy_short <коммит>: короткий хеш в этой копии.
copy_short() { kit_git -C "$(kit_copy_path)" rev-parse --short "$1" 2>/dev/null || printf '%s\n' "$1"; }

# copy_require_idle: отказ, если у этой копии идут контейнеры kit (метка kit.copy) или в дереве есть изменения.
copy_require_idle() {
  local root running dirty
  root=$(kit_copy_path) || die "каталог копии недоступен"
  command -v docker >/dev/null 2>&1 || die "docker не найден"
  running=$(docker ps -q --filter "label=kit.copy=$root") || die "docker ps не выполнился"
  [ -z "$running" ] || die "у копии $root идут контейнеры kit (docker ps --filter label=kit.copy=$root): дождитесь конца прогонов"
  dirty=$(kit_git -C "$root" status --porcelain) || die "git status не выполнился в $root"
  [ -z "$dirty" ] || die "в копии $root есть незакоммиченные изменения: обновление и откат отказывают"
}

# copy_images_present: все образы kit текущей метки на месте.
copy_images_present() {
  local t tag
  tag=$(kit_image_tag) || return 1
  for t in $KIT_IMAGE_TARGETS; do
    docker image inspect "kit-$t:$tag" >/dev/null 2>&1 || return 1
  done
}

# copy_build_here: собрать образы этой копии (её собственным run.sh build, метка — по текущему HEAD).
copy_build_here() {
  bash "$(kit_copy_path)/run.sh" build || die "сборка образов не удалась"
}

# copy_move <коммит>: git checkout --detach.
copy_move() {
  kit_git -C "$(kit_copy_path)" checkout -q --detach "$1" || die "переход на $1 не удался"
}

# copy_resolve <ветка или коммит>: git fetch и коммит версии (печатает полный хеш).
copy_resolve() {
  local root="$1" ref="$2" c
  c=$(kit_git -C "$root" rev-parse --verify --quiet "$ref^{commit}") || return 1
  printf '%s\n' "$c"
}

# cmd_install <каталог> [<ветка или коммит>]
cmd_install() {
  local dir="${1:-}" ref="${2:-origin/main}" src abs c
  [ -n "$dir" ] || die "использование: ./run.sh install <каталог> [<ветка или коммит>]"
  [ ! -e "$dir" ] || die "каталог уже существует: $dir"
  command -v git >/dev/null 2>&1 || die "git не найден"
  command -v docker >/dev/null 2>&1 || die "docker не найден"
  src=$(kit_git -C "$KIT_ROOT" remote get-url origin 2>/dev/null) || src=$(kit_copy_path)
  kit_git clone -q "$src" "$dir" || die "git clone $src не удался"
  abs=$(cd -P "$dir" 2>/dev/null && pwd) || die "каталог не создан: $dir"
  if ! c=$(copy_resolve "$abs" "$ref") || ! kit_git -C "$abs" checkout -q --detach "$c"; then
    rm -rf "$abs"
    die "версия не найдена: $ref (каталог $dir убран)"
  fi
  info "установлена версия $(kit_git -C "$abs" rev-parse --short HEAD) в $abs"
  bash "$abs/run.sh" build || die "сборка образов не удалась (копия в $abs)"
}

# cmd_update [<ветка или коммит>]
cmd_update() {
  local ref="${1:-origin/main}" root old new prev
  root=$(kit_copy_path) || die "каталог копии недоступен"
  copy_require_idle
  copy_migrate_prev
  kit_git -C "$root" fetch -q origin || die "git fetch не удался"
  new=$(copy_resolve "$root" "$ref") || die "версия не найдена: $ref"
  old=$(kit_git -C "$root" rev-parse HEAD) || die "нет HEAD в $root"
  if [ "$old" = "$new" ]; then
    info "версия не изменилась: $(copy_short "$old")"
    copy_images_present || copy_build_here
    copy_prune
    return 0
  fi
  prev=$(copy_prev_file)
  mkdir -p "$(dirname "$prev")"
  chmod 700 "$(dirname "$prev")"
  printf '%s\n' "$old" >"$prev"
  copy_move "$new"
  info "$(copy_short "$old") → $(copy_short "$new")"
  copy_build_here
  copy_prune
}

# cmd_rollback: вернуться на коммит из .prev
cmd_rollback() {
  local root old new prev
  root=$(kit_copy_path) || die "каталог копии недоступен"
  copy_require_idle
  copy_migrate_prev
  prev=$(copy_prev_file)
  [ -s "$prev" ] || die "нет записи о предыдущей версии: $prev"
  new=$(head -n 1 "$prev")
  kit_git -C "$root" cat-file -e "$new^{commit}" 2>/dev/null || die "предыдущий коммит $new не найден в копии (git fetch?)"
  old=$(kit_git -C "$root" rev-parse HEAD) || die "нет HEAD в $root"
  copy_move "$new"
  info "$(copy_short "$old") → $(copy_short "$new")"
  copy_images_present || copy_build_here
  copy_prune
}

# copy_prune: удалить образы kit-<цель>:<метка> старых меток этой копии. Удаляются только метки из .tags, кроме:
# текущей, метки из .prev, wip и меток, у которых хотя бы один образ занят контейнером (docker ps, любые копии).
# Ошибки docker не фатальны; удалённая метка уходит из .tags.
copy_prune() {
  local tf cur prevtag="" pf pc running t tag busy keep fail
  tf=$(copy_tags_file)
  [ -s "$tf" ] || return 0
  command -v docker >/dev/null 2>&1 || return 0
  cur=$(kit_image_tag) || return 0
  pf=$(copy_prev_file)
  if [ -s "$pf" ]; then
    pc=$(head -n 1 "$pf")
    prevtag=$(kit_git -C "$(kit_copy_path)" rev-parse --short "$pc" 2>/dev/null) || prevtag=""
  fi
  running=$(docker ps --format '{{.Image}}' 2>/dev/null) || return 0
  keep=""
  while IFS= read -r tag; do
    [ -n "$tag" ] || continue
    if [ "$tag" = "$cur" ] || [ "$tag" = "wip" ] || { [ -n "$prevtag" ] && [ "$tag" = "$prevtag" ]; }; then
      keep="$keep$tag
"
      continue
    fi
    busy=""
    fail=""
    for t in $KIT_IMAGE_TARGETS; do
      if printf '%s\n' "$running" | grep -Fxq "kit-$t:$tag"; then busy=1; fi
    done
    if [ -n "$busy" ]; then
      keep="$keep$tag
"
      continue
    fi
    for t in $KIT_IMAGE_TARGETS; do
      docker image inspect "kit-$t:$tag" >/dev/null 2>&1 || continue
      docker rmi "kit-$t:$tag" >/dev/null 2>&1 || fail=1
    done
    if [ -n "$fail" ]; then
      keep="$keep$tag
"
    else
      info "удалены образы метки $tag"
    fi
  done <"$tf"
  printf '%s' "$keep" >"$tf"
}
