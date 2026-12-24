#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd -P)"
source "$SCRIPT_DIR/lib/owned-skills.sh"
source "$SCRIPT_DIR/lib/install-layout.sh"
source "$SCRIPT_DIR/lib/paths.sh"
DRY_RUN=0
FORCE=0
MODE=""
menu=quiet
choice_plan=""
selected_settings=""
optional_tools=""
selected_hosts=""
layout_option=0
PROJECT_DIR=""
EXCLUDE=()
INCLUDE=()

usage() {
  echo "Usage: $0 [--dry-run] [--force] [--global [--layout managed] [--exclude PATH]... [--include PATH]... | --project PATH]"
  echo "       $0 --global [--interactive | --configure]"
}

fail() {
  echo "error: $*" >&2
  exit 1
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run) DRY_RUN=1 ;;
    --force) FORCE=1 ;;
    --interactive|--configure)
      [[ "$menu" == quiet ]] || fail "choose only one interactive mode"
      if [[ "$1" == --configure ]]; then menu=configure; else menu=install; fi
      ;;
    --global)
      [[ "$MODE" != project ]] || fail "--global and --project cannot be combined"
      MODE="global"
      ;;
    --layout)
      [[ $# -ge 2 ]] || fail "--layout requires managed"
      [[ "$2" == managed ]] || fail "unsupported layout: $2 (global installs use managed)"
      layout_option=1
      shift
      ;;
    --project)
      [[ "$MODE" != global ]] || fail "--global and --project cannot be combined"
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
MODE="${MODE:-global}"

if [[ "$menu" != quiet ]]; then
  [[ "$MODE" == global && "$FORCE" == 0 && "$DRY_RUN" == 0 && ${#EXCLUDE[@]} == 0 && ${#INCLUDE[@]} == 0 ]] ||
    fail "interactive setup requires --global without --dry-run, --force, --include or --exclude"
  if [[ ! -t 0 || ! -t 1 ]]; then
    [[ "$menu" != configure ]] || fail "make configure requires an interactive terminal"
    menu=quiet
  fi
fi

if [[ "$MODE" == project ]]; then
  [[ "$layout_option" -eq 0 ]] || fail "--layout is global only"
  [[ ${#EXCLUDE[@]} -eq 0 && ${#INCLUDE[@]} -eq 0 ]] || fail "--exclude and --include need --global"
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
install_lock=""
if [[ "$DRY_RUN" -eq 0 && -d "${manifest%/*}" ]]; then
  acquire_install_lock "$manifest"
fi
read_install_layout "$manifest" "$target_root" "$MODE" || fail "invalid installation metadata; restore it before continuing"
if [[ "$MODE" == global ]]; then
  if [[ "$recorded_layout" != managed && -f "$manifest" ]]; then
    if [[ "$menu" != quiet ]]; then
      echo "이전 전역 설치를 발견했습니다. 아래 복원 대상을 검토한 뒤 make uninstall, make install 순으로 실행하세요."
      "$SCRIPT_DIR/uninstall.sh" --dry-run --global
    fi
    fail "previous installation found: review uninstall.sh --dry-run --global, then uninstall before reinstalling"
  fi
  if [[ -L "$target_root/.agents" ]]; then
    fail "managed layout refuses a symbolic .agents root; uninstall/review the legacy layout first"
  fi
fi
previous_project_repo=""
if [[ "$MODE" == project ]]; then
  previous_project_repo="$(root_link_repository "$recorded_entries" "$target_root")"
fi
entries=()
seeds=()
excludable=()
fixed="$(fixed_install_entries "$MODE" "$REPO_ROOT/agents")"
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
  if [[ "$MODE" == global ]]; then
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
if [[ "$MODE" == global ]]; then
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
  managed_target_parent "$target_root" "$target" || fail "unsafe $MODE install target: $target"
  if [[ "$MODE" == project ]]; then
    root_link_target_parent "$target_root" "$target" "$REPO_ROOT" "$previous_project_repo" || fail "unsafe project install target: $target; check for a parent through .agents or a source checkout"
  fi
}

validate_seed_target() {
  local target="$1"
  [[ ! -L "$target" ]] || fail "managed settings must be user-owned regular files: $target; copy/review the existing symlink first"
  [[ ! -e "$target" || -f "$target" ]] || fail "settings path is not a regular file: $target"
}

if [[ "$MODE" == global && ( "$menu" != quiet || -n "$recorded_choices" ) ]]; then
  command -v jq >/dev/null || fail "interactive settings require jq"
  if [[ "$DRY_RUN" == 1 ]]; then menu=preview; fi
  kept=""
  if [[ ${#excluded[@]} -gt 0 ]]; then kept="$(printf '%s\n' "${excluded[@]}")"; fi
  choice_plan="$(install_choices plan "$recorded_choices" "$recorded_exclusions" "$menu" "$owned_skills" "$recorded_entries" "$kept")"
  # A terminal cancellation yields no plan. The EXIT trap releases any lock.
  [[ -n "$choice_plan" ]] || exit 0
  selected_settings="$(jq -ce '.choices' <<< "$choice_plan")"
  optional_tools="$(jq -r '.extras | join(" ")' <<< "$choice_plan")"
  selected_hosts="$(jq -r '.choices.hosts | join(" ")' <<< "$choice_plan")"
  kept="$(jq -r '.choices.excluded[]' <<< "$choice_plan")"
  excluded=()
  while IFS= read -r relative; do
    [[ -n "$relative" ]] || continue
    listed "$target_root/$relative" "${excludable[@]}" || fail "unexpected exclusion: $relative"
    excluded+=("$target_root/$relative")
  done <<< "$kept"
  if [[ ${#INCLUDE[@]} -gt 0 && ${#excluded[@]} -gt 0 ]]; then
    for path in "${INCLUDE[@]}"; do
      if listed "$(exclusion_target "$path")" "${excluded[@]}"; then
        fail "cannot include $path with the current host selection; use make configure"
      fi
    done
  fi
  # The terminal plan owns only newly seeded or explicitly edited settings.
  # Keep the original seed-only code path for installations without choices.
  seeds=()
fi
if [[ ${#excluded[@]} -gt 0 ]]; then
  installed_entries=()
  for entry in "${entries[@]}"; do
    listed "${entry%%|*}" "${excluded[@]}" || installed_entries+=("$entry")
  done
  entries=("${installed_entries[@]}")
fi

for entry in "${entries[@]}"; do
  validate_target_parent "${entry%%|*}"
done

if [[ "$MODE" == global ]]; then
  if [[ ${#seeds[@]} -gt 0 ]]; then
    for entry in "${seeds[@]}"; do
      validate_target_parent "${entry%%|*}"
      validate_seed_target "${entry%%|*}"
    done
  fi
  if [[ -f "$manifest" ]]; then
    while IFS=$'\t' read -r target _ _; do
      [[ -z "$target" || "$target" == "$MANAGED_LEDGER_HEADER" ]] || validate_target_parent "$target"
    done <<< "$recorded_entries"
  fi
fi

if [[ "$menu" == quiet || "$menu" == preview ]]; then
  echo "Mode: $MODE"
  if [[ "$MODE" == global ]]; then echo "Layout: managed"; fi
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
  if [[ "$MODE" == global && -z "$choice_plan" ]]; then
    echo "Settings: missing files get minimal hook seeds; existing files remain user-owned."
    if [[ "$DRY_RUN" -eq 1 ]] && command -v jq >/dev/null; then
      for entry in "${seeds[@]}"; do
        target="${entry%%|*}"
        if [[ ! -e "$target" ]]; then
          echo "Would create hook settings: $target"
        elif ! registered_commit_hook "$target" "${target#"$target_root"/}"; then
          echo "Review hook registration: $target (make install in a terminal)"
        fi
      done
    fi
  fi
fi

previous_source() {
  local wanted="$1"
  [[ -f "$manifest" ]] || return 1
  DOTAGENTS_TARGET="$wanted" awk -F '\t' '$1 == ENVIRON["DOTAGENTS_TARGET"] { print $2; found=1; exit } END { if (!found) exit 1 }' <<< "$recorded_entries"
}

previous_backup() {
  local wanted="$1"
  [[ -f "$manifest" ]] || return 1
  DOTAGENTS_TARGET="$wanted" awk -F '\t' '$1 == ENVIRON["DOTAGENTS_TARGET"] { print $3; found=1; exit } END { if (!found) exit 1 }' <<< "$recorded_entries"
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

is_skill_target() {
  [[ "${1%/*}" == "$target_root/.claude/skills" || "${1%/*}" == "$target_root/.agents/skills" ]]
}

has_sibling_skill_backup() {
  is_skill_target "$1" && [[ "$2" == "$1".* && ( -e "$2" || -L "$2" ) ]]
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
        preview_link_removal "$target" "$source" "$backup"
      fi
    elif [[ "$DRY_RUN" -eq 1 ]] && has_sibling_skill_backup "$target" "$backup"; then
      echo "Would move skill backup: $backup outside the skills directory"
    fi
  done <<< "$recorded_entries"
fi

conflicts=()
for entry in "${entries[@]}"; do
  target="${entry%%|*}"
  if [[ -e "$target" || -L "$target" ]]; then
    current="$(install_link_destination "$target")"
    if [[ -n "$current" ]] && is_managed_link "$target" "$current"; then
      continue
    fi
    if [[ "$menu" == install || "$menu" == configure ]]; then
      install_choices verify "${target#"$target_root"/}" "$target" <<< "$choice_plan"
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
      if [[ "$MODE" == global ]]; then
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
  if [[ "$MODE" == global ]]; then
    echo "To keep an existing host entry point or skill instead, rerun with --exclude PATH for it." >&2
  fi
  exit 2
fi

if [[ -z "$install_lock" ]]; then
  # A first install creates the state path only after a clean preflight.
  # Do not apply that empty plan over a concurrent installer's new records.
  mkdir -p "${manifest%/*}"
  acquire_install_lock "$manifest"
  [[ "$recorded_layout" == unrecorded && -z "${recorded_exclusions:-}" ]] || fail "installation changed during preflight; rerun to review it"
  for path in "$manifest" "$metadata" "$excluded_record"; do
    [[ ! -e "$path" && ! -L "$path" ]] || fail "installation changed during preflight; rerun to review it"
  done
fi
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
  trap - EXIT
  trap '' HUP INT TERM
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
          move_to_empty_target "$destination" "$original" || rollback_failed=1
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
      rm -r "${seed_dirs[$index]}" || status=1
    fi
  done
  if [[ "$rollback_failed" -eq 0 ]]; then
    rm -r "$transaction_dir" || status=1
  else
    echo "Rollback incomplete; recovery files kept in: $transaction_dir" >&2
  fi
  release_install_lock || status=1
  if [[ "$committed" -ne 1 || "$status" -ne 0 ]]; then exit "$status"; fi
  trap - HUP INT TERM
  set -e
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
if [[ "$MODE" == global && -f "$excluded_record" ]]; then
  cp -Pp "$excluded_record" "$transaction_dir/previous-exclusions"
fi
: > "$temp_manifest"
if [[ "$MODE" == global ]]; then
  printf '%s\n' "$MANAGED_LEDGER_HEADER" >> "$temp_manifest"
fi

# Record undo operations before each mutation so errors and signals can also
# recover the target whose replacement has not finished yet.
move_for_install() {
  local index=${#undo_kind[@]}
  undo_kind+=("move") undo_from+=("$1") undo_to+=("$2")
  if [[ "$2" == "$transaction_dir/"* ]]; then
    mv "$1" "$2"
  elif ! move_to_empty_target "$1" "$2"; then
    # The occupied destination belongs to someone else, including on rollback.
    unset "undo_kind[$index]" "undo_from[$index]" "undo_to[$index]"
    fail "could not move $1 to an empty path: $2"
  fi
}

retire_managed_link() {
  local target="$1" expected="$2" saved="$transaction_dir/link.${#undo_kind[@]}"
  move_for_install "$target" "$saved"
  [[ -L "$saved" && "$(install_link_destination "$saved")" == "$expected" ]] ||
    fail "managed link changed during installation: $target"
}

backup_target() {
  local target="$1" from="${2:-$1}" suffix=0 prefix
  # Hosts scan skills/ for SKILL.md, including renamed directories and links.
  if is_skill_target "$target"; then
    prefix="${target%/skills/*}/.dotagents-skill-backup.${target##*/}"
  else
    prefix="${target}.dotagents-backup"
  fi
  backup="$prefix.$timestamp"
  while [[ -e "$backup" || -L "$backup" ]]; do
    suffix=$((suffix + 1))
    backup="$prefix.$timestamp.$suffix"
  done
  move_for_install "$from" "$backup"
}

replace_conflict() {
  local target="$1" relative="${1#"$target_root"/}"
  if [[ "$FORCE" -ne 1 ]]; then
    [[ "$menu" == install || "$menu" == configure ]] || fail "conflict before installing link: $target"
    install_choices verify "$relative" "$target" <<< "$choice_plan"
  fi
  backup_target "$target"
  if [[ "$FORCE" -ne 1 ]]; then
    install_choices verify "$relative" "$backup" <<< "$choice_plan"
    echo "원본 백업  $backup"
  fi
}

for entry in "${entries[@]}"; do
  target="${entry%%|*}"
  source="${entry#*|}"
  validate_target_parent "$target"
  backup="$(previous_backup "$target" 2>/dev/null || echo '-')"
  if has_sibling_skill_backup "$target" "$backup"; then
    backup_target "$target" "$backup"
    echo "Moved skill backup to: $backup"
  fi

  if [[ -L "$target" ]]; then
    current="$(install_link_destination "$target")"
    if is_managed_link "$target" "$current"; then
      if [[ "$current" == "$source" ]]; then
        write_install_row "$MODE" "$target_root" "$target" "$source" "$backup" >> "$temp_manifest"
        continue
      fi
      retire_managed_link "$target" "$current"
    else
      replace_conflict "$target"
    fi
  elif [[ -e "$target" ]]; then
    replace_conflict "$target"
  fi

  mkdir -p "$(dirname "$target")"
  # For managed links, give ln the parent so that a newly arrived directory
  # (or a link to it) cannot turn into a destination inside the user's files.
  destination="$target"
  if [[ "$MODE" == global ]]; then
    [[ "${source##*/}" == "${target##*/}" ]] || fail "unexpected managed link name: $target"
    destination="${target%/*}/"
  fi
  link_index=${#undo_kind[@]}
  undo_kind+=("link") undo_from+=("$source") undo_to+=("$target")
  if ! ln -s -n "$source" "$destination"; then
    # A concurrent installer may have created the very same link.
    unset "undo_kind[$link_index]" "undo_from[$link_index]" "undo_to[$link_index]"
    fail "could not install link: $target"
  fi
  write_install_row "$MODE" "$target_root" "$target" "$source" "$backup" >> "$temp_manifest"
done

# Remove retired links and restore the backups they replaced, as uninstall
# would. A target changed since install is left alone.
if [[ ${#retired[@]} -gt 0 ]]; then
  for target in "${retired[@]}"; do
    # A newly installed link may now be a parent of a retired entry.
    validate_target_parent "$target"
    source="$(previous_source "$target")"
    backup="$(previous_backup "$target")"
    current="$(install_link_destination "$target")"
    if [[ "$current" == "$source" ]]; then
      retire_managed_link "$target" "$source"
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

if [[ "$MODE" == global && ${#seeds[@]} -gt 0 ]]; then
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
fi
if [[ "$MODE" == global ]]; then
  version=1
  if [[ -n "$selected_settings" ]]; then version=2; fi
  printf 'version\t%s\nlayout\tmanaged\nagents\t%s\ntarget_root\t%s\n' "$version" "$REPO_ROOT/agents" "$target_root" > "$transaction_dir/metadata"
  if [[ -n "$selected_settings" ]]; then
    printf 'choices\t%s\n' "$selected_settings" >> "$transaction_dir/metadata"
  fi
fi
manifest_commit_started=1
mv "$temp_manifest" "$manifest"
if [[ "$MODE" == global ]]; then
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
if [[ -n "$choice_plan" ]]; then
  # This is the last fallible step under the install lock. The child rolls back
  # its file edits on failure. Do not interrupt the shell between its successful
  # return and marking the link transaction committed.
  trap '' HUP INT TERM
  install_choices apply <<< "$choice_plan"
fi
committed=1
finish_install
echo "Installation complete."
if [[ "$menu" == install || "$menu" == configure ]]; then
  result=0
  if [[ -n "$optional_tools" ]]; then
    install_choices extras "$state_root" "$optional_tools" "$selected_hosts" || result=1
  fi
  if report="$("$SCRIPT_DIR/doctor.sh" 2>&1)"; then
    echo "설치 진단을 통과했습니다. 상세 결과는 make doctor로 확인하세요."
    if jq -e '.hooks | index("codex") != null' <<< "$selected_settings" >/dev/null; then
      echo "Codex에서 /hooks로 등록된 명령을 검토하고 신뢰 여부를 결정하세요."
    fi
  else
    echo "$report" >&2
    echo "기본 설치는 완료됐습니다. 진단에서 발견한 항목을 확인하세요." >&2
    result=1
  fi
  exit "$result"
elif [[ "$MODE" == global ]]; then
  echo "Run make doctor to check required hook registration; run make install in a terminal to merge missing hooks."
fi
