#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd -P)"
source "$SCRIPT_DIR/lib/install-layout.sh"
source "$SCRIPT_DIR/lib/paths.sh"

DRY_RUN=0
MODE=""
PROJECT_DIR=""

usage() {
  echo "Usage: $0 [--dry-run] [--global | --project PATH]"
}

fail() {
  echo "error: $*" >&2
  exit 1
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --dry-run) DRY_RUN=1 ;;
    --global)
      [[ "$MODE" != project ]] || fail "--global and --project cannot be combined"
      MODE="global"
      ;;
    --project)
      [[ "$MODE" != global ]] || fail "--global and --project cannot be combined"
      [[ $# -ge 2 ]] || fail "--project requires a path"
      MODE="project"
      PROJECT_DIR="$2"
      shift
      ;;
    -h|--help) usage; exit 0 ;;
    *) fail "unknown option: $1" ;;
  esac
  shift
done
MODE="${MODE:-global}"

if [[ "$MODE" == "global" ]]; then
  target_root="${DOTAGENTS_HOME:-$HOME}"
  state_root="${XDG_STATE_HOME:-$target_root/.local/state}"
  manifest="$state_root/dotagents/install.tsv"
else
  [[ -n "$PROJECT_DIR" ]] || fail "project path is required"
  [[ -d "$PROJECT_DIR" ]] || fail "project directory does not exist: $PROJECT_DIR"
  target_root="$(cd "$PROJECT_DIR" && pwd -P)"
  manifest="$target_root/.dotagents-install.tsv"
fi

metadata="${manifest}.meta.tsv"
if [[ "$DRY_RUN" -eq 0 ]]; then
  if [[ ! -e "${manifest%/*}" ]]; then
    echo "Nothing to remove: install manifest not found."
    exit 0
  fi
  acquire_install_lock "$manifest"
fi
# After the last link and exclusion are settled, the ledger itself becomes
# the completion marker. It survives until the final sidecar is gone, so a
# retry after either unlink can finish without revisiting any user targets.
finish_removal() {
  if [[ -e "$metadata" || -L "$metadata" ]]; then
    [[ -f "$metadata" && ! -L "$metadata" ]] || fail "expected a regular metadata file: $metadata"
    unlink "$metadata"
  fi
  unlink "$manifest"
  remove_empty_state_dir="${manifest%/*}"
  echo "User-owned settings and shared directories were preserved. Review any remaining hook registrations."
}

if [[ "$MODE" == global && -f "$manifest" && ! -L "$manifest" ]] &&
    printf '%s\n' "$REMOVAL_HEADER" "$target_root" | cmp -s - "$manifest"; then
  [[ ! -e "${manifest}.excluded.tsv" && ! -L "${manifest}.excluded.tsv" ]] || fail "unexpected exclusion record during final cleanup"
  if [[ "$DRY_RUN" -eq 1 ]]; then
    echo "Dry run: would finish removing installation records in $(dirname "$manifest")."
  else
    finish_removal
  fi
  exit 0
fi
read_install_layout "$manifest" "$target_root" "$MODE" uninstall || fail "invalid installation metadata; restore it before removal"
if [[ "$recorded_layout" == managed ]]; then
  recorded_exclusions="$(read_install_exclusions "$manifest" "$target_root")" || fail "review the exclusion record before removal"
  if [[ -n "$recorded_choices" ]]; then
    fixed="$(fixed_install_entries global "$REPO_ROOT/agents")"
    if [[ "$DRY_RUN" -eq 1 ]]; then
      echo "사용자 파일 복원 계획"
      install_choices preview-remove "$recorded_choices" "$recorded_exclusions" "$recorded_entries"
    fi
  fi
fi
if [[ -f "$manifest" ]]; then
  previous_repo=""
  if [[ "$recorded_layout" != managed ]]; then
    previous_repo="$(root_link_repository "$recorded_entries" "$target_root")"
  fi
  while IFS=$'\t' read -r target _ _; do
    [[ -n "$target" && "$target" != "$MANAGED_LEDGER_HEADER" ]] || continue
    if [[ "$MODE" == project ]]; then
      managed_target_parent "$target_root" "$target" || fail "unsafe project removal target: $target"
    fi
    if [[ "$recorded_layout" == managed ]]; then
      managed_target_parent "$target_root" "$target" || fail "unsafe managed removal target: $target"
    else
      root_link_target_parent "$target_root" "$target" "$REPO_ROOT" "$previous_repo" || fail "unsafe removal target: $target; check for a parent through .agents or a source checkout"
    fi
  done <<< "$recorded_entries"
fi

echo "Mode: $MODE"
echo "Manifest: $manifest"
if [[ ! -f "$manifest" ]]; then
  echo "Nothing to remove: install manifest not found."
  exit 0
fi

# The owned link was already unlinked. Never unlink a replacement on retry,
# even one with the same link text. A manual restoration may have finished it.
retry_backup() {
  local target="$1" backup="$2"
  if [[ ! -e "$backup" && ! -L "$backup" ]]; then
    if [[ -e "$target" || -L "$target" ]]; then
      echo "Backup no longer present; keeping restored target: $target"
      return 0
    fi
    echo "error: pending backup is missing: $backup" >&2
    return 1
  fi
  if [[ -e "$target" || -L "$target" ]]; then
    echo "error: cannot restore $backup over $target; move the replacement aside before retrying" >&2
    return 1
  fi
  if [[ "$DRY_RUN" -eq 1 ]]; then
    echo "Would restore backup: $backup -> $target"
    return 0
  fi
  move_to_empty_target "$backup" "$target" || return 1
  echo "Restored backup: $target"
}

echo "Recorded targets:"
while IFS=$'\t' read -r target source backup restore_state; do
  [[ -n "$target" && "$target" != "$MANAGED_LEDGER_HEADER" ]] || continue
  if [[ "$DRY_RUN" -eq 1 && "$restore_state" == "$RESTORE_PENDING" ]]; then
    retry_backup "$target" "$backup"
  elif [[ "$DRY_RUN" -eq 1 ]]; then
    preview_link_removal "$target" "$source" "$backup"
  else
    echo "  $target"
  fi
done <<< "$recorded_entries"

if [[ "$DRY_RUN" -eq 1 ]]; then
  echo "Dry run: no changes made."
  exit 0
fi

# Finish the current row and save all untouched rows before honoring a stop.
# A missing target on a later run cannot prove that we unlinked it ourselves.
stop_status=0
trap 'stop_status=129' HUP
trap 'stop_status=130' INT
trap 'stop_status=143' TERM
# Settle user files before retiring the hook implementation. A user-replaced
# link can remain in the ledger indefinitely and must not keep hooks active.
if [[ -n "$recorded_choices" ]]; then
  released="$(install_choices remove "$recorded_choices" "$recorded_exclusions" "$recorded_entries")"
  if [[ "$released" != "$recorded_choices" ]]; then
    next_metadata="$(mktemp "${metadata}.remaining.XXXXXX")"
    printf 'version\t2\nlayout\tmanaged\nagents\t%s\ntarget_root\t%s\nchoices\t%s\n' \
      "$recorded_agents" "$target_root" "$released" > "$next_metadata"
    finish_file_operation mv "$next_metadata" "$metadata"
  fi
fi
remaining="$(mktemp "${manifest}.remaining.XXXXXX")"
if [[ "$recorded_layout" == managed ]]; then
  printf '%s\n' "$MANAGED_LEDGER_HEADER" > "$remaining"
fi
# Recreate the owned link for retry, or explicitly record the missing link.
remove_link() {
  local target="$1" source="$2" backup="$3" stage
  if [[ "$recorded_layout" == managed ]]; then
    # Claim the link before discarding it. If a writer won the race, keep
    # their file and retain this ledger row for diagnosis or retry.
    stage="$(mktemp -d "${target%/*}/.dotagents-remove.XXXXXX")" || return 1
    if ! finish_file_operation mv "$target" "$stage/link" ||
       [[ ! -L "$stage/link" || "$(install_link_destination "$stage/link")" != "$source" ]] ||
       ! finish_file_operation unlink "$stage/link"; then
      if [[ ! -e "$target" && ! -L "$target" ]]; then
        move_to_empty_target "$stage/link" "$target" || true
      fi
      rmdir "$stage" 2>/dev/null || echo "Recovery files kept in: $stage" >&2
      echo "error: could not safely remove link: $target" >&2
      return 1
    fi
    rmdir "$stage" || echo "Could not remove empty staging directory: $stage" >&2
  else
    finish_file_operation unlink "$target" || return 1
  fi
  if [[ "$backup" == "-" || ( ! -e "$backup" && ! -L "$backup" ) ]]; then
    return 0
  fi
  if retry_backup "$target" "$backup"; then return 0; fi
  if [[ -e "$target" || -L "$target" ]] || ! finish_file_operation ln -s "$source" "$target"; then
    restore_state="$RESTORE_PENDING"
    echo "Could not restore the owned link at $target; backup restoration pending from $backup" >&2
  fi
  return 1
}

removal_failed=0
has_remaining=0
while IFS=$'\t' read -r target source backup restore_state; do
  [[ -n "$target" && "$target" != "$MANAGED_LEDGER_HEADER" ]] || continue
  if [[ "$removal_failed" -eq 0 && "$stop_status" -eq 0 ]]; then
    if [[ "$restore_state" == "$RESTORE_PENDING" ]]; then
      if retry_backup "$target" "$backup"; then continue; fi
      removal_failed=1
    elif ! current="$(install_link_destination "$target")"; then
      removal_failed=1
    elif [[ "$current" == "$source" ]]; then
      if remove_link "$target" "$source" "$backup"; then continue; fi
      removal_failed=1
    elif [[ "$recorded_layout" == legacy ]]; then
      # No installer reads a previous global ledger again, so a row kept for
      # a target the user changed would block the move to managed for good.
      # Leave the target and its backup alone and let go of the row.
      echo "Released modified or missing target: $target" >&2
      if [[ "$backup" != "-" && ( -e "$backup" || -L "$backup" ) ]]; then
        echo "Its earlier backup remains at: $backup" >&2
      fi
      continue
    else
      echo "Skipped modified or missing target: $target" >&2
    fi
  fi
  write_install_row "$MODE" "$target_root" "$target" "$source" "$backup" "$restore_state" >> "$remaining"
  has_remaining=1
done <<< "$recorded_entries"

# Publish the remaining rows even when none are left. A failed final unlink
# can then be retried without inspecting user files that were already restored.
finish_file_operation mv "$remaining" "$manifest"
if [[ "$stop_status" -ne 0 ]]; then
  echo "Removal interrupted; rerun uninstall to finish using $manifest" >&2
  exit "$stop_status"
fi
if [[ "$has_remaining" -eq 1 ]]; then
  [[ "$removal_failed" -eq 0 ]] || fail "removal stopped; remaining targets are recorded in $manifest for retry"
  echo "Some entries were preserved; see $manifest" >&2
else
  if [[ "$recorded_layout" == managed ]]; then
    if [[ -e "${manifest}.excluded.tsv" || -L "${manifest}.excluded.tsv" ]]; then
      unlink "${manifest}.excluded.tsv"
    fi
    printf '%s\n' "$REMOVAL_HEADER" "$target_root" > "$remaining"
    finish_file_operation mv "$remaining" "$manifest"
    finish_removal
  else
    unlink "$manifest"
  fi
  manifest_dir="$(dirname "$manifest")"
  if [[ "$recorded_layout" != managed && "$MODE" == "global" && "$manifest_dir" == */dotagents ]]; then
    remove_empty_state_dir="$manifest_dir"
  fi
fi
if [[ "$stop_status" -ne 0 ]]; then exit "$stop_status"; fi
echo "Uninstall complete."
