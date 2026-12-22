#!/usr/bin/env bash
# Check required tools, installed links, and independently applied MCP servers.
# Diagnostics only: never replace user files or install hooks.
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
source "$SCRIPT_DIR/lib/owned-skills.sh"
source "$SCRIPT_DIR/lib/install-layout.sh"

missing=0
link_issue=0
entry_issue=0
mcp_issue=0
excluded_targets=""
choice_status=""

check() {
  local kind="$1" name="$2" purpose="$3"
  if command -v "$name" >/dev/null 2>&1; then
    echo "ok: $name ($purpose)"
  elif [[ "$kind" == "required" ]]; then
    echo "missing: $name ($purpose)" >&2
    missing=1
  else
    echo "optional: $name is not installed ($purpose)"
  fi
}

check required git   "install manifest, hooks, repository checks"
check required bash  "all tooling scripts"
check required jq    "commit hook input, eval reports"
check required rg    "secret and hardcoded path scan in check.sh"
check optional gh    "check-sources.sh and pull requests"
check optional shasum "workflow state checksums (sha256sum also works)"

target_root="${DOTAGENTS_HOME:-$HOME}"
agents_target="$target_root/.agents"
state_root="${XDG_STATE_HOME:-$target_root/.local/state}"
manifest="$state_root/dotagents/install.tsv"
installed_agents=""
mcp_registry="${DOTAGENTS_MCP_FILE:-}"
if ! read_install_layout "$manifest" "$target_root"; then
  echo "invalid: installation metadata; restore the managed metadata/ledger before reinstalling" >&2
  link_issue=1
elif [[ "$recorded_layout" == managed ]]; then
  # A missing rules file must not redirect MCP diagnostics to the caller's declaration.
  mcp_registry="${mcp_registry:-$recorded_agents/registry/mcp.toml}"
  if ! excluded_targets="$(read_install_exclusions "$manifest" "$target_root" 2>/dev/null)"; then
    echo "invalid: exclusion record (${manifest}.excluded.tsv); restore or remove it before reinstalling" >&2
    excluded_targets=""
    link_issue=1
  fi
  if [[ -f "$recorded_agents/rules/git.md" ]]; then
    installed_agents="$recorded_agents"
  else
    echo "missing: dotagents source rules ($recorded_agents/rules/git.md); restore the recorded source checkout" >&2
    link_issue=1
  fi
elif [[ "$recorded_layout" == legacy ]]; then
  echo "legacy: previous global installation recorded in $manifest; review uninstall.sh --dry-run --global before reinstalling" >&2
  link_issue=1
elif [[ -L "$agents_target" && ! -e "$agents_target" ]]; then
  echo "broken: unrecorded .agents link ($agents_target) blocks managed installation. Inspect its destination and backups before replacing it with a real directory." >&2
  link_issue=1
elif [[ -L "$agents_target" && -f "$agents_target/rules/git.md" && -f "$agents_target/adapters/codex/AGENTS.md" ]]; then
  echo "legacy: unrecorded .agents link ($agents_target); inspect the old links and backups before reinstalling" >&2
  link_issue=1
fi

# A target the user excluded from a managed install is theirs by choice.
is_excluded() {
  if [[ -n "$excluded_targets" ]] && grep -Fqx -- "$1" <<< "$excluded_targets"; then return 0; fi
  local relative="${1#"$target_root"/}"
  [[ -n "$choice_status" ]] && grep -Fqx -- $'skip\t'"${relative%/*}" <<< "$choice_status"
}

report_managed_link() {
  local target="$1" source="$2" label="$3"
  if managed_link_matches "$recorded_entries" "$target" "$source"; then
    echo "ok: $label"
  else
    echo "conflict: link ($target) does not match its expected ownership in $manifest; review the link and recorded source before reinstalling" >&2
    link_issue=1
  fi
}

check_link() {
  local target="$1" source="$2" label="$3" kind="${4:-managed}"
  local fix="review the global install dry-run, then reinstall from the primary checkout"
  [[ "$kind" != alias ]] || fix="restore the alias in the source checkout"
  # A missing source comes first: the link to it dangles, and a reinstall
  # would only recreate the same dangling link.
  if [[ ! -d "$source" ]]; then
    echo "missing: $label source ($source); restore the source checkout before reinstalling" >&2
  elif [[ -L "$target" && "$target" -ef "$source" ]]; then
    if [[ "$kind" == alias ]]; then
      echo "ok: $label"
    else
      report_managed_link "$target" "$source" "$label"
    fi
    return
  elif [[ ! -e "$target" && ! -L "$target" ]]; then
    echo "missing: $label ($target); $fix" >&2
  elif [[ -L "$target" && ! -e "$target" ]]; then
    echo "broken: $label ($target); $fix" >&2
  else
    echo "conflict: $label ($target) does not link $source; review the existing path before changing it" >&2
  fi
  link_issue=1
}

if [[ -n "$installed_agents" ]]; then
  fixed="$(fixed_install_entries global "$installed_agents")"
  if [[ -n "$recorded_choices" ]]; then
    if ! choice_status="$(install_choices check "$recorded_choices" "$excluded_targets")"; then
      echo "invalid: check interactive settings and merged instructions before reinstalling" >&2
      link_issue=1
      choice_status=""
    fi
  fi
  while IFS='|' read -r relative source kind label; do
    target="$target_root/$relative"
    if [[ -n "$choice_status" ]] && grep -Fqx -- $'merged\t'"$relative" <<< "$choice_status"; then
      echo "ok: merged host entry point ($target)"
      continue
    fi
    if [[ "$kind" == seed && -n "$choice_status" ]] && grep -Fqx -- $'skip\t'"$relative" <<< "$choice_status"; then
      echo "excluded: $label ($target); left out of this install by choice"
      continue
    fi
    if [[ -n "$choice_status" ]] && grep -Fqx -- $'invalid\t'"$relative" <<< "$choice_status"; then
      echo "invalid: $label ($target); review the file and duplicate hook registrations before reinstalling" >&2
      link_issue=1
      continue
    fi
    # Only what the installer lets a machine exclude is skipped here.
    if [[ "$kind" == host ]] && is_excluded "$target"; then
      echo "excluded: $label ($target); left out of this install by choice"
      continue
    fi
    if ! managed_target_parent "$target_root" "$target"; then
      link_issue=1
      continue
    fi
    if [[ "$kind" == seed ]]; then
      # User-owned settings are deliberately not link targets or ledger rows.
      if registered_commit_hook "$target" "$relative"; then
        echo "ok: $label registration (user-owned $target)"
      else
        echo "missing: $label registration ($target); run make install in a terminal or manually integrate the PreToolUse hook from $source into a regular user-owned file, then rerun doctor" >&2
        link_issue=1
      fi
    elif [[ "$kind" == host ]]; then
      adapter="$installed_agents/adapters/${relative#.}"
      if [[ ! -f "$source" ]]; then
        echo "missing: generated host entry point ($source); run make build in the primary checkout" >&2
      elif [[ -L "$target" && "$target" -ef "$source" ]]; then
        report_managed_link "$target" "$source" "host entry point ($target)"
        continue
      elif [[ ! -e "$target" && ! -L "$target" ]]; then
        echo "missing: host entry point ($target); review the global install dry-run, then reinstall from the primary checkout" >&2
      elif [[ -L "$target" && ! -e "$target" ]]; then
        echo "broken: host entry point ($target); review the global install dry-run, then reinstall from the primary checkout" >&2
      elif [[ -L "$target" && "$target" -ef "$adapter" ]]; then
        echo "stale: host entry point ($target) links the thin adapter without common rules; review the global install dry-run, then reinstall from the primary checkout" >&2
      else
        echo "conflict: host entry point ($target) does not link $source; review the existing file before changing it" >&2
      fi
      entry_issue=1
    else
      check_link "$target" "$source" "$label"
    fi
  done <<< "$fixed"
  # Diagnose the installed checkout's desired set, including declarations not
  # yet present in its install ledger. Do not use the calling worktree's set.
  if owned_skills="$(owned_skill_names "$installed_agents")"; then
    while IFS= read -r skill; do
      if is_excluded "$target_root/.claude/skills/$skill"; then
        echo "excluded: Claude skill link ($skill); left out of this install by choice"
      elif managed_target_parent "$target_root" "$target_root/.claude/skills/$skill"; then
        check_link "$target_root/.claude/skills/$skill" "$installed_agents/skills/owned/$skill" "Claude skill link ($skill)"
      else
        link_issue=1
      fi
      if is_excluded "$target_root/.agents/skills/$skill"; then
        echo "excluded: shared skill link ($skill); left out of this install by choice"
      elif managed_target_parent "$target_root" "$target_root/.agents/skills/$skill"; then
        check_link "$target_root/.agents/skills/$skill" "$installed_agents/skills/owned/$skill" "shared skill link ($skill)"
      else
        link_issue=1
      fi
      # The alias is a tracked link inside the source checkout; the installer
      # does not create it, so a reinstall cannot bring it back.
      check_link "$installed_agents/skills/$skill" "$installed_agents/skills/owned/$skill" "shared skill alias ($skill)" alias
    done <<< "$owned_skills"
    # Removed skills have disappeared from the desired set. Only flag links
    # still owned, never user replacements preserved in the ledger.
    while IFS=$'\t' read -r target source _; do
      case "$target" in
        "$target_root/.claude/skills/"*|"$target_root/.agents/skills/"*) ;;
        *) continue ;;
      esac
      [[ $'\n'"$owned_skills"$'\n' != *$'\n'"${target##*/}"$'\n'* ]] || continue
      if ! managed_target_parent "$target_root" "$target"; then
        link_issue=1
      elif managed_link_matches "$recorded_entries" "$target" "$source"; then
        echo "stale: retired skill link ($target); review the global install dry-run, then reinstall from the primary checkout" >&2
        link_issue=1
      fi
    done <<< "$recorded_entries"
  else
    echo "invalid: installed owned skill source; restore the source checkout before reinstalling" >&2
    link_issue=1
  fi
  echo "note: link checks do not verify host loading or execution; review and trust Codex hooks with /hooks; trust is not checked here"
elif [[ "$link_issue" -ne 0 ]]; then
  echo "skip: host and skill links (review the reported installation record or source first)"
else
  echo "skip: host entry points (dotagents is not globally installed)"
  echo "skip: Codex commit hook registration (dotagents is not globally installed)"
fi

# MCP ownership is recorded independently of the global link installation.
# With no installed source, status uses the declaration in this checkout.
if python3 -c 'import sys; sys.exit(sys.version_info < (3, 11))' 2>/dev/null; then
  DOTAGENTS_HOME="$target_root" XDG_STATE_HOME="$state_root" DOTAGENTS_MCP_FILE="$mcp_registry" \
    "$SCRIPT_DIR/mcp-servers.sh" status --host claude || mcp_issue=1
else
  echo "skip: global MCP servers (Python 3.11 or newer reads the declaration)"
fi

if [[ "$missing" -ne 0 ]]; then
  echo >&2
  echo "Install the missing tools, then rerun. On macOS: make deps (Homebrew). On Debian/Ubuntu: sudo apt install git jq ripgrep gh" >&2
fi
if [[ "$missing" -ne 0 || "$link_issue" -ne 0 || "$entry_issue" -ne 0 || "$mcp_issue" -ne 0 ]]; then
  exit 1
fi
echo "All doctor checks passed."
