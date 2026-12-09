#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd -P)"
source "$SCRIPT_DIR/lib/owned-skills.sh"
source "$SCRIPT_DIR/lib/install-layout.sh"
source "$SCRIPT_DIR/lib/paths.sh"
DRY_RUN=0
FORCE=0
MODE="global"
LAYOUT="legacy"
PROJECT_DIR=""
EXCLUDE=()
INCLUDE=()

usage() {
  echo "Usage: $0 [--dry-run] [--force] [--global [--layout legacy|managed] [--exclude PATH]... [--include PATH]... | --project PATH]"
}

fail() {
  echo "error: $*" >&2
  exit 1
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run) DRY_RUN=1 ;;
    --force) FORCE=1 ;;
    --global) MODE="global" ;;
    --layout)
      [[ $# -ge 2 ]] || fail "--layout requires legacy or managed"
      LAYOUT="$2"
      shift
      ;;
    --project)
      [[ $# -ge 2 ]] || fail "--project requires a path"
      MODE="project"
      PROJECT_DIR="$2"
      shift
      ;;
    --exclude|--include)
      [[ $# -ge 2 && -n "$2" ]] || fail "$1 requires a target path"
      if [[ "$1" == --exclude ]]; then EXCLUDE+=("$2"); else INCLUDE+=("$2"); fi
      shift
      ;;
    -h|--help) usage; exit 0 ;;
    *) fail "unknown option: $1" ;;
  esac
  shift
done

[[ "$LAYOUT" == legacy || "$LAYOUT" == managed ]] || fail "unknown layout: $LAYOUT"
[[ "$MODE" == global || "$LAYOUT" == legacy ]] || fail "managed layout is global only"
if [[ ${#EXCLUDE[@]} -gt 0 || ${#INCLUDE[@]} -gt 0 ]]; then
  [[ "$MODE" == global && "$LAYOUT" == managed ]] || fail "--exclude and --include need --global --layout managed"
fi

# Resolve and validate the complete desired set before target/manifest mutation.
owned_skills="$(owned_skill_names "$REPO_ROOT/agents")" || exit 1

timestamp="$(date +%Y%m%d%H%M%S)"
if [[ "$MODE" == "global" ]]; then
  target_root="${DOTAGENTS_HOME:-$HOME}"
  state_root="${XDG_STATE_HOME:-$target_root/.local/state}"
  manifest="$state_root/dotagents/install.tsv"
else
  [[ -n "$PROJECT_DIR" ]] || fail "project path is required"
  [[ -d "$PROJECT_DIR" ]] || fail "project directory does not exist: $PROJECT_DIR"
  target_root="$(cd "$PROJECT_DIR" && pwd -P)"
  [[ ! "$target_root" -ef "$REPO_ROOT" ]] || fail "refusing to install project links into the dotagents repository itself"
  manifest="$target_root/.dotagents-install.tsv"
fi

for path in "$target_root" "$REPO_ROOT"; do
  [[ "$path" != *$'\t'* && "$path" != *$'\n'* && "$path" != *'|'* ]] || fail "installation paths cannot contain tabs, newlines or pipes"
done
metadata="${manifest}.meta.tsv"
read_install_layout "$manifest" "$target_root" "$MODE" || fail "invalid installation metadata; restore it before continuing"
if [[ "$MODE" == global ]]; then
  if [[ "$recorded_layout" != "$LAYOUT" && -f "$manifest" ]]; then
    fail "layout changes require explicit uninstall, then reinstall with --layout $LAYOUT"
  fi
  if [[ "$LAYOUT" == managed && -L "$target_root/.agents" ]]; then
    fail "managed layout refuses a symbolic .agents root; uninstall/review the legacy layout first"
  fi
fi
records="$(install_records "$manifest" "$MODE" "$target_root")" || fail "invalid project installation paths in $manifest"
previous_legacy_repo=""
if [[ "$LAYOUT" == legacy ]]; then
  previous_legacy_repo="$(legacy_recorded_repository "$records" "$target_root")"
fi
entries=()
seeds=()
excludable=()
fixed="$(fixed_install_entries "$MODE" "$LAYOUT" "$REPO_ROOT/agents")"
while IFS='|' read -r relative source kind label; do
  case "$kind:$relative" in
    root:*|link:.agents/*) [[ -d "$source" ]] || fail "missing installation source directory: $source" ;;
    *) [[ -f "$source" ]] || fail "missing installation source file: $source" ;;
  esac
  if [[ "$kind" == seed ]]; then
    seeds+=("$target_root/$relative|$source")
  else
    entries+=("$target_root/$relative|$source")
    [[ "$kind" != host ]] || excludable+=("$target_root/$relative")
  fi
done <<< "$fixed"
while IFS= read -r skill; do
  entries+=("$target_root/.claude/skills/$skill|$REPO_ROOT/agents/skills/owned/$skill")
  excludable+=("$target_root/.claude/skills/$skill")
  if [[ "$LAYOUT" == managed ]]; then
    entries+=("$target_root/.agents/skills/$skill|$REPO_ROOT/agents/skills/owned/$skill")
    excludable+=("$target_root/.agents/skills/$skill")
  fi
done <<< "$owned_skills"

# Exclusions are this machine's choice to keep a host entry point or an owned
# skill link out of a managed install. Whatever exists at an excluded target
# stays the user's. Shared rules, hooks and templates cannot be excluded: the
# hook registration and the skills depend on them.
listed() {
  local wanted="$1" item
  shift
  for item in "$@"; do
    [[ "$item" != "$wanted" ]] || return 0
  done
  return 1
}

exclusion_target() {
  local path="${1#./}"
  path="${path%/}"
  [[ "$path" == /* ]] || path="$target_root/$path"
  printf '%s\n' "$path"
}

excluded=()
excluded_record="${manifest}.excluded.tsv"
if [[ "$MODE" == global && "$LAYOUT" == managed ]]; then
  recorded_exclusions="$(read_install_exclusions "$manifest" "$target_root")" || fail "invalid exclusion record; restore or remove it before continuing"
  while IFS= read -r target; do
    # A recorded target this version no longer installs has nothing to exclude.
    if [[ -n "$target" ]] && listed "$target" "${excludable[@]}"; then
      excluded+=("$target")
    fi
  done <<< "$recorded_exclusions"
  if [[ ${#EXCLUDE[@]} -gt 0 ]]; then
    for path in "${EXCLUDE[@]}"; do
      target="$(exclusion_target "$path")"
      listed "$target" "${excludable[@]}" || fail "cannot exclude $path: only host entry points and owned skill links can be excluded; a dry run lists them under Targets"
      if [[ ${#INCLUDE[@]} -gt 0 ]]; then
        for other in "${INCLUDE[@]}"; do
          [[ "$(exclusion_target "$other")" != "$target" ]] || fail "cannot exclude and include the same target: $path"
        done
      fi
      if [[ ${#excluded[@]} -eq 0 ]] || ! listed "$target" "${excluded[@]}"; then
        excluded+=("$target")
      fi
    done
  fi
  if [[ ${#INCLUDE[@]} -gt 0 ]]; then
    for path in "${INCLUDE[@]}"; do
      target="$(exclusion_target "$path")"
      [[ ${#excluded[@]} -gt 0 ]] && listed "$target" "${excluded[@]}" || fail "cannot include $path: it is not excluded"
      still_excluded=()
      for item in "${excluded[@]}"; do
        [[ "$item" == "$target" ]] || still_excluded+=("$item")
      done
      excluded=()
      [[ ${#still_excluded[@]} -eq 0 ]] || excluded=("${still_excluded[@]}")
    done
  fi
  if [[ ${#excluded[@]} -gt 0 ]]; then
    installed_entries=()
    for entry in "${entries[@]}"; do
      listed "${entry%%|*}" "${excluded[@]}" || installed_entries+=("$entry")
    done
    entries=("${installed_entries[@]}")
  fi
fi

# A global install into the real home makes this checkout the live
# configuration for every session, so it runs only from the primary checkout
# on main. A dry run reports the problem instead of stopping.
if [[ "$MODE" == "global" && ( "$target_root" == "$HOME" || "$target_root" -ef "$HOME" ) ]] && git -C "$REPO_ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  live_problem=""
  git_dir="$(cd "$REPO_ROOT" && cd "$(git rev-parse --git-dir)" && pwd -P)"
  common_dir="$(cd "$REPO_ROOT" && cd "$(git rev-parse --git-common-dir)" && pwd -P)"
  branch="$(git -C "$REPO_ROOT" symbolic-ref --quiet --short HEAD || true)"
  if [[ "$git_dir" != "$common_dir" ]]; then
    live_problem="this is a linked worktree; install from the primary checkout"
  elif [[ "$branch" != "main" ]]; then
    live_problem="the checkout is on ${branch:-a detached HEAD}; switch it to main"
  fi
  if [[ -n "$live_problem" ]]; then
    [[ "$DRY_RUN" -eq 1 ]] || fail "refusing a global install: $live_problem"
    echo "Warning: a real run would refuse: $live_problem"
  fi
fi

validate_target_parent() {
  local target="$1"
  if [[ "$LAYOUT" == managed ]]; then
    managed_target_parent "$target_root" "$target" || fail "unsafe managed target: $target"
  else
    legacy_target_parent "$target_root" "$target" "$REPO_ROOT" "$previous_legacy_repo" || fail "unsafe legacy install target: $target; check for a parent through .agents or a source checkout"
  fi
  local parent relative current component
  local -a components
  [[ "$target" == "$target_root"/* ]] || fail "install target escapes the target root: $target"
  parent="$(dirname "$target")"
  [[ "$parent" == "$target_root" ]] && return 0
  relative="${parent#"$target_root"/}"
  current="$target_root"
  IFS='/' read -r -a components <<< "$relative"
  for component in "${components[@]}"; do
    [[ -n "$component" && "$component" != "." && "$component" != ".." ]] || fail "unsafe install path component: $target"
    current="$current/$component"
    if [[ "$MODE" == "project" && -L "$current" ]]; then
      fail "project install parent must not be a symbolic link: $current"
    fi
    if [[ -e "$current" || -L "$current" ]]; then
      [[ -d "$current" ]] || fail "install parent is not a directory: $current"
    fi
  done
}

validate_seed_target() {
  local target="$1"
  [[ ! -L "$target" ]] || fail "managed settings must be user-owned regular files: $target; copy/review the existing symlink first"
  [[ ! -e "$target" || -f "$target" ]] || fail "settings path is not a regular file: $target"
}

for entry in "${entries[@]}"; do
  validate_target_parent "${entry%%|*}"
done

if [[ "$LAYOUT" == managed ]]; then
  for entry in "${seeds[@]}"; do
    validate_target_parent "${entry%%|*}"
    validate_seed_target "${entry%%|*}"
  done
  if [[ -f "$manifest" ]]; then
    while IFS=$'\t' read -r target _ _; do
      [[ -z "$target" || "$target" == "$MANAGED_LEDGER_HEADER" ]] || validate_target_parent "$target"
    done <<< "$records"
  fi
fi

echo "Mode: $MODE"
echo "Layout: $LAYOUT"
echo "Repository: $REPO_ROOT"
echo "Manifest: $manifest"
echo "Targets:"
for entry in "${entries[@]}"; do
  echo "  ${entry%%|*} -> ${entry#*|}"
done
if [[ ${#excluded[@]} -gt 0 ]]; then
  echo "Excluded (not managed on this machine; existing items stay yours):"
  printf '  %s\n' "${excluded[@]}"
fi
if [[ "$LAYOUT" == managed ]]; then
  echo "Settings: missing files get minimal hook seeds; existing files remain user-owned."
fi

previous_source() {
  local wanted="$1"
  [[ -f "$manifest" ]] || return 1
  DOTAGENTS_TARGET="$wanted" awk -F '\t' '$1 == ENVIRON["DOTAGENTS_TARGET"] { print $2; found=1; exit } END { if (!found) exit 1 }' <<< "$records"
}

previous_backup() {
  local wanted="$1"
  [[ -f "$manifest" ]] || return 1
  DOTAGENTS_TARGET="$wanted" awk -F '\t' '$1 == ENVIRON["DOTAGENTS_TARGET"] { print $3; found=1; exit } END { if (!found) exit 1 }' <<< "$records"
}

is_managed_link() {
  local target="$1" current="$2" recorded
  recorded="$(previous_source "$target" 2>/dev/null || true)"
  [[ -n "$recorded" && "$current" == "$recorded" ]]
}

is_current_target() {
  local wanted="$1" entry
  for entry in "${entries[@]}"; do
    [[ "${entry%%|*}" == "$wanted" ]] && return 0
  done
  return 1
}

# Previously installed targets that are now retired or excluded.
retired=()
if [[ -f "$manifest" ]]; then
  while IFS=$'\t' read -r target source backup; do
    [[ -n "$target" && "$target" != "$MANAGED_LEDGER_HEADER" ]] || continue
    if ! is_current_target "$target"; then
      validate_target_parent "$target"
      retired+=("$target")
      if [[ "$DRY_RUN" -eq 1 ]]; then
        if [[ -L "$target" && "$(readlink "$target")" == "$source" ]]; then
          echo "Would remove managed link: $target"
          if [[ "$backup" != "-" && ( -e "$backup" || -L "$backup" ) ]]; then
            echo "Would restore backup: $backup -> $target"
          fi
        else
          echo "Would leave modified or missing target untouched: $target"
          if [[ "$backup" != "-" && ( -e "$backup" || -L "$backup" ) ]]; then
            echo "Would keep earlier backup at: $backup"
          fi
        fi
      fi
    fi
  done <<< "$records"
fi

conflicts=()
for entry in "${entries[@]}"; do
  target="${entry%%|*}"
  if [[ -e "$target" || -L "$target" ]]; then
    if [[ -L "$target" ]] && is_managed_link "$target" "$(readlink "$target")"; then
      continue
    fi
    conflicts+=("$target")
  fi
done

if [[ "$DRY_RUN" -eq 1 ]]; then
  if [[ ${#conflicts[@]} -gt 0 ]]; then
    echo "Dry run: ${#conflicts[@]} conflict(s) found."
    if [[ "$FORCE" -eq 1 ]]; then
      printf 'Would back up and replace: %s\n' "${conflicts[@]}"
    else
      printf 'Conflict (installation would stop): %s\n' "${conflicts[@]}"
      if [[ "$MODE" == global && "$LAYOUT" == managed ]]; then
        echo "Keep an existing host entry point or skill with --exclude PATH, or back up and replace every conflict with --force."
      fi
    fi
  fi
  echo "Dry run: no changes made."
  exit 0
fi

if [[ ${#conflicts[@]} -gt 0 && "$FORCE" -ne 1 ]]; then
  echo "Conflicts detected; nothing was changed:" >&2
  printf '  %s\n' "${conflicts[@]}" >&2
  echo "Review them or rerun with --force to back them up first." >&2
  if [[ "$MODE" == global && "$LAYOUT" == managed ]]; then
    echo "To keep an existing host entry point or skill instead, rerun with --exclude PATH for it." >&2
  fi
  exit 2
fi

mkdir -p "$(dirname "$manifest")"
transaction_dir="$(mktemp -d "${manifest}.transaction.XXXXXX")"
temp_manifest="$transaction_dir/install.tsv"
committed=0
manifest_commit_started=0
metadata_commit_started=0
exclusions_commit_started=0
undo_kind=()
undo_from=()
undo_to=()
seed_dirs=()

finish_install() {
  local status=$? index kind original destination rollback_failed=0
  trap - EXIT INT TERM
  set +e
  if [[ "$committed" -ne 1 ]]; then
    echo "Installation failed; rolling back changes." >&2
    for ((index=${#undo_kind[@]}-1; index>=0; index--)); do
      kind="${undo_kind[$index]}"
      original="${undo_from[$index]}"
      destination="${undo_to[$index]}"
      if [[ "$kind" == "link" ]]; then
        if [[ -L "$destination" && "$(readlink "$destination")" == "$original" ]]; then
          unlink "$destination" || rollback_failed=1
        elif [[ -e "$destination" || -L "$destination" ]]; then
          echo "Cannot roll back changed target: $destination" >&2
          rollback_failed=1
        fi
      elif [[ "$kind" == seed ]]; then
        if [[ -e "$destination" || -L "$destination" ]]; then
          if cmp -s "$original.before" "$original" && [[ ! -L "$destination" && "$original" -ef "$destination" ]]; then
            unlink "$destination" || rollback_failed=1
          else
            echo "Preserved user-owned settings: $destination" >&2
          fi
        fi
      elif [[ -e "$destination" || -L "$destination" ]]; then
        if [[ -e "$original" || -L "$original" ]]; then
          echo "Cannot restore occupied target: $original" >&2
          rollback_failed=1
        else
          mv "$destination" "$original" || rollback_failed=1
        fi
      fi
    done
    if [[ "$manifest_commit_started" -eq 1 ]]; then
      if [[ -e "$transaction_dir/previous-manifest" || -L "$transaction_dir/previous-manifest" ]]; then
        mv "$transaction_dir/previous-manifest" "$manifest" || rollback_failed=1
      else
        rm -f "$manifest" || rollback_failed=1
      fi
    fi
    if [[ "$metadata_commit_started" -eq 1 ]]; then
      if [[ -e "$transaction_dir/previous-metadata" ]]; then
        mv "$transaction_dir/previous-metadata" "$metadata" || rollback_failed=1
      else
        rm -f "$metadata" || rollback_failed=1
      fi
    fi
    if [[ "$exclusions_commit_started" -eq 1 ]]; then
      if [[ -e "$transaction_dir/previous-exclusions" ]]; then
        mv "$transaction_dir/previous-exclusions" "$excluded_record" || rollback_failed=1
      else
        rm -f "$excluded_record" || rollback_failed=1
      fi
    fi
  fi
  for ((index=0; index<${#seed_dirs[@]}; index++)); do
    if [[ -n "${seed_dirs[$index]}" ]]; then
      rm -r "${seed_dirs[$index]}"
    fi
  done
  if [[ "$rollback_failed" -eq 0 ]]; then
    rm -r "$transaction_dir"
  else
    echo "Rollback incomplete; recovery files kept in: $transaction_dir" >&2
  fi
  exit "$status"
}

trap finish_install EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
if [[ -e "$manifest" || -L "$manifest" ]]; then
  cp -Pp "$manifest" "$transaction_dir/previous-manifest"
fi
if [[ -f "$metadata" ]]; then
  cp -Pp "$metadata" "$transaction_dir/previous-metadata"
fi
if [[ "$LAYOUT" == managed && -f "$excluded_record" ]]; then
  cp -Pp "$excluded_record" "$transaction_dir/previous-exclusions"
fi
: > "$temp_manifest"
if [[ "$LAYOUT" == managed ]]; then
  printf '%s\n' "$MANAGED_LEDGER_HEADER" >> "$temp_manifest"
fi

# Record undo operations before each mutation so errors and signals can also
# recover the target whose replacement has not finished yet.
move_for_install() {
  undo_kind+=("move") undo_from+=("$1") undo_to+=("$2")
  mv "$1" "$2"
}

backup_target() {
  local target="$1" suffix=0
  backup="${target}.dotagents-backup.${timestamp}"
  while [[ -e "$backup" || -L "$backup" ]]; do
    suffix=$((suffix + 1))
    backup="${target}.dotagents-backup.${timestamp}.${suffix}"
  done
  move_for_install "$target" "$backup"
}

for entry in "${entries[@]}"; do
  target="${entry%%|*}"
  source="${entry#*|}"
  validate_target_parent "$target"
  backup="$(previous_backup "$target" 2>/dev/null || echo '-')"

  if [[ -L "$target" ]]; then
    current="$(readlink "$target")"
    if is_managed_link "$target" "$current"; then
      if [[ "$current" == "$source" ]]; then
        write_install_row "$MODE" "$target_root" "$target" "$source" "$backup" >> "$temp_manifest"
        continue
      fi
      move_for_install "$target" "$transaction_dir/link.${#undo_kind[@]}"
    else
      [[ "$FORCE" -eq 1 ]] || fail "conflict before installing link: $target"
      backup_target "$target"
    fi
  elif [[ -e "$target" ]]; then
    [[ "$FORCE" -eq 1 ]] || fail "conflict before installing link: $target"
    backup_target "$target"
  fi

  mkdir -p "$(dirname "$target")"
  undo_kind+=("link") undo_from+=("$source") undo_to+=("$target")
  ln -s "$source" "$target"
  write_install_row "$MODE" "$target_root" "$target" "$source" "$backup" >> "$temp_manifest"
done

# Remove retired links and restore the backups they replaced, as uninstall
# would. A target changed since install is left alone.
if [[ ${#retired[@]} -gt 0 ]]; then
  for target in "${retired[@]}"; do
    if [[ "$LAYOUT" == legacy ]]; then
      legacy_target_parent "$target_root" "$target" "$REPO_ROOT" "$previous_legacy_repo" || fail "unsafe legacy retirement target: $target; check for a parent through .agents or a source checkout"
    fi
    source="$(previous_source "$target" 2>/dev/null || true)"
    backup="$(previous_backup "$target" 2>/dev/null || echo '-')"
    if [[ -L "$target" && "$(readlink "$target")" == "$source" ]]; then
      move_for_install "$target" "$transaction_dir/link.${#undo_kind[@]}"
      echo "Removed retired link: $target"
      if [[ "$backup" != "-" && ( -e "$backup" || -L "$backup" ) && ! -e "$target" && ! -L "$target" ]]; then
        move_for_install "$backup" "$target"
        echo "Restored backup: $target"
      fi
    elif [[ ${#excluded[@]} -gt 0 ]] && listed "$target" "${excluded[@]}"; then
      # The user keeps whatever is here now, so the ledger lets go of it.
      echo "Kept excluded target that changed after install: $target"
      if [[ "$backup" != "-" && ( -e "$backup" || -L "$backup" ) ]]; then
        echo "Its earlier backup remains at: $backup"
      fi
    else
      write_install_row "$MODE" "$target_root" "$target" "$source" "$backup" >> "$temp_manifest"
      echo "Left retired target that changed after install: $target" >&2
    fi
  done
fi

if [[ "$LAYOUT" == managed ]]; then
  for entry in "${seeds[@]}"; do
    target="${entry%%|*}"
    source="${entry#*|}"
    validate_target_parent "$target"
    if [[ -e "$target" || -L "$target" ]]; then
      validate_seed_target "$target"
      echo "Preserved user-owned settings: $target"
      continue
    fi
    seed_parent="${target%/*}"
    mkdir -p "$seed_parent"
    # Stage beside the target so hard-link publication works across separate
    # home and state filesystems. Keep the staged inode pinned for rollback.
    seed_index="${#seed_dirs[@]}"
    seed_dirs[$seed_index]="$(mktemp -d "$seed_parent/.dotagents-seed.XXXXXX")"
    seed_file="${seed_dirs[$seed_index]}/${target##*/}"
    cp "$source" "$seed_file"
    cp "$seed_file" "$seed_file.before"
    validate_target_parent "$target"
    undo_kind+=("seed") undo_from+=("$seed_file") undo_to+=("$target")
    # With an explicit parent operand, ln uses the staged basename as the
    # destination entry and fails if anything already occupies that name.
    if ln "$seed_file" "$seed_parent/" 2> "$transaction_dir/seed-error"; then
      echo "Seeded user-owned settings (preserved on uninstall): $target"
    elif [[ ! "$seed_file" -ef "$target" && ( -e "$target" || -L "$target" ) ]]; then
      validate_seed_target "$target"
      echo "Preserved user-owned settings: $target"
    else
      cat "$transaction_dir/seed-error" >&2
      fail "could not seed user settings: $target"
    fi
  done
  printf 'version\t1\nlayout\tmanaged\nagents\t%s\ntarget_root\t%s\n' "$REPO_ROOT/agents" "$target_root" > "$transaction_dir/metadata"
fi
manifest_commit_started=1
mv "$temp_manifest" "$manifest"
if [[ "$LAYOUT" == managed ]]; then
  metadata_commit_started=1
  mv "$transaction_dir/metadata" "$metadata"
  exclusions_commit_started=1
  if [[ ${#excluded[@]} -gt 0 ]]; then
    printf '%s\n' "${excluded[@]}" > "$transaction_dir/exclusions"
    mv "$transaction_dir/exclusions" "$excluded_record"
  else
    rm -f "$excluded_record"
  fi
fi
committed=1
echo "Installation complete."
if [[ "$LAYOUT" == managed ]]; then
  echo "Run make doctor to check required hook registration; manually integrate existing user settings when reported."
fi
