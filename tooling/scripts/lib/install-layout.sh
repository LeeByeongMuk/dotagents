#!/usr/bin/env bash
MANAGED_LEDGER_HEADER='# dotagents-layout=managed-v1'
REMOVAL_HEADER='# dotagents-removal-complete-v1'
RESTORE_PENDING='restore-pending-v1'

# A terminal can signal the whole process group. Let the calling shell handle
# the stop after it knows whether this filesystem operation succeeded.
finish_file_operation() (
  trap '' HUP INT TERM
  exec "$@"
)

# All writers of one ledger share the lock, including rollback and removal
# retries. Read-only callers never create a state directory or lock.
release_install_lock() {
  trap '' HUP INT TERM
  rmdir "$install_lock" || {
    echo "error: could not release installation lock: $install_lock" >&2
    return 1
  }
  if [[ -n "$remove_empty_state_dir" ]]; then
    rmdir "$remove_empty_state_dir" 2>/dev/null || true
  fi
}

acquire_install_lock() {
  local interrupted=0
  install_lock="${1}.lock"
  remove_empty_state_dir=""
  # Defer a stop until we know whether this invocation owns the directory.
  trap 'interrupted=129' HUP
  trap 'interrupted=130' INT
  trap 'interrupted=143' TERM
  if ! finish_file_operation mkdir "$install_lock" 2>/dev/null; then
    echo "error: cannot acquire installation lock: $install_lock; check for another install or uninstall before retrying" >&2
    exit 1
  fi
  trap release_install_lock EXIT
  trap 'exit 129' HUP
  trap 'exit 130' INT
  trap 'exit 143' TERM
  if [[ "$interrupted" -ne 0 ]]; then exit "$interrupted"; fi
}

# Fixed installation declarations and the bounded global managed-layout contract.
# Format: target relative to home/project | source | kind | diagnostic label.
fixed_install_entries() {
  local mode="$1" agents="$2" repo
  repo="$(dirname "$agents")"
  if [[ "$mode" == project ]]; then
    printf '%s\n' ".agents|$agents|root|managed .agents link" \
      "AGENTS.md|$repo/dist/codex/AGENTS.md|host|host entry point" \
      "CLAUDE.md|$repo/dist/claude/CLAUDE.md|host|host entry point" \
      "GEMINI.md|$repo/dist/gemini/GEMINI.md|host|host entry point"
    return
  fi
  printf '%s\n' ".agents/rules|$agents/rules|link|shared rules link" \
    ".agents/hooks|$agents/hooks|link|shared hooks link" \
    ".agents/templates|$agents/templates|link|shared templates link" \
    ".claude/CLAUDE.md|$repo/dist/claude/CLAUDE.md|host|host entry point" \
    ".codex/AGENTS.md|$repo/dist/codex/AGENTS.md|host|host entry point" \
    ".gemini/GEMINI.md|$repo/dist/gemini/GEMINI.md|host|host entry point" \
    ".claude/settings.json|$agents/adapters/claude/hooks.example.json|seed|Claude required commit hook" \
    ".codex/hooks.json|$agents/adapters/codex/hooks.json|seed|Codex required commit hook"
}

# Dry-run and doctor never expose unrelated user settings or parser output.
registered_commit_hook() {
  local target="$1" relative="$2" matcher=Bash
  [[ "$relative" != .codex/* ]] || matcher='^Bash$'
  [[ -f "$target" && ! -L "$target" ]] &&
    jq -se --arg matcher "$matcher" --arg command '"$HOME"/.agents/hooks/commit-message/pre-tool-use.sh' '
      length == 1 and (.[0].hooks.PreToolUse | type == "array" and
        any(.[]; .matcher == $matcher and (.hooks | type == "array" and
          any(.[]; .type == "command" and .command == $command))))
    ' "$target" >/dev/null 2>&1
}

# Reject symlinked parents before managed writes, including retirement/removal.
# Existing shared directories remain user-owned; --force does not bypass this.
managed_target_parent() {
  local root="$1" target="$2" relative current component component_index
  local -a components
  [[ "$target" == "$root"/* && ! -L "$root" ]] || {
    echo "error: unsafe managed target root: $target" >&2; return 1;
  }
  relative="${target#"$root"/}"
  IFS='/' read -r -a components <<< "$relative"
  current="$root"
  for ((component_index=0; component_index<${#components[@]}-1; component_index++)); do
    component="${components[$component_index]}"
    [[ -n "$component" && "$component" != . && "$component" != .. ]] || return 1
    current="$current/$component"
    if [[ -L "$current" || ( -e "$current" && ! -d "$current" ) ]]; then
      echo "error: managed install parent must be a real directory: $current; review/uninstall the legacy layout before reinstalling" >&2
      return 1
    fi
  done
  component="${components[${#components[@]}-1]}"
  [[ -n "$component" && "$component" != . && "$component" != .. ]]
}

# Project installs and previous global installs link the entire .agents root.
# Reject any parent path that passes through it, or reaches a source checkout
# directly. Ordinary symlinked host directories outside those roots still work.
root_link_target_parent() {
  local root="$1" target="$2" repo="$3" previous_repo="$4" relative parent resolved_root
  [[ "$target" == "$root"/* ]] || return 1
  relative="${target#"$root"/}"
  case "/$relative/" in *'/../'*|*'/./'*|*'//'*) return 1 ;; esac
  resolved_root="$(resolve_path "$root")" || return 1
  parent="$(resolve_path "${target%/*}" "${resolved_root%/}/.agents")" || return 1
  ! path_is_within "$repo" "$parent" || return 1
  [[ -z "$previous_repo" ]] || ! path_is_within "$previous_repo" "$parent"
}

# The project ledger travels with the project. Expand its relative entries for
# filesystem operations. Older ledgers used absolute paths: recover their root
# from a known installation target, never access the old location itself.
install_records() {
  local manifest="$1" mode="$2" root="$3"
  [[ -f "$manifest" ]] || return 0
  local -a inputs=("$manifest")
  # First pass for projects only, to recover the old root before expanding rows.
  if [[ "$mode" == project ]]; then inputs+=("$manifest"); fi
  DOTAGENTS_INSTALL_ROOT="$root" awk -F '\t' -v mode="$mode" -v header="$MANAGED_LEDGER_HEADER" -v pending="$RESTORE_PENDING" '
    BEGIN { root=ENVIRON["DOTAGENTS_INSTALL_ROOT"]; OFS="\t" }
    mode == "global" && NR == 1 && $0 == header { managed=1; print; next }
    mode == "project" && FNR == NR {
      if ($1 ~ /\/\.agents$/) old_root=substr($1, 1, length($1)-8)
      else if (!fallback && match($1, /\/(AGENTS\.md|CLAUDE\.md|GEMINI\.md|\.claude\/skills\/[a-z0-9-]+)$/))
        fallback=substr($1, 1, RSTART-1)
      next
    }
    function local_path(path,   prefix) {
      if (mode == "global") {
        if (index(path, root "/") != 1) return ""
        path=substr(path, length(root)+2)
      } else if (path ~ /^\//) {
        prefix=(old_root ? old_root : fallback)
        if (prefix == "") prefix=root
        if (!prefix || index(path, prefix "/") != 1) return ""
        path=substr(path, length(prefix)+2)
      }
      if (path == "" || path ~ /(^|\/)\.\.?(\/|$)/ || path ~ /\/\/|^\/|\/$/) return ""
      return root "/" path
    }
    # Older backups are siblings of their targets. New skill backups live
    # one level higher, bound to the same host and the same skill name.
    function valid_backup(target, backup,   parts, prefix, suffix) {
      if (index(backup, target ".") == 1) {
        suffix=substr(backup, length(target)+1)
        return suffix == ".backup" || suffix ~ /^\.dotagents-backup\.[0-9]+(\.[0-9]+)?$/
      }
      if (!managed && mode != "project") return 0
      if (split(substr(target, length(root)+2), parts, "/") != 3 ||
          !(parts[1] == ".claude" || (managed && parts[1] == ".agents")) ||
          parts[2] != "skills" || parts[3] !~ /^[a-z0-9][a-z0-9-]*$/) return 0
      prefix=root "/" parts[1] "/.dotagents-skill-backup." parts[3] "."
      return index(backup, prefix) == 1 && substr(backup, length(prefix)+1) ~ /^[0-9]+(\.[0-9]+)?$/
    }
    {
      target=local_path($1)
      backup=(($3 == "-" || (mode == "project" && $3 == "")) ? "-" : local_path($3))
      if (NF != 3 && !(NF == 4 && $4 == pending && backup != "-")) exit 1
      if (!target || seen[target]++ || $2 !~ /^\// || $0 ~ /\|/ || !backup) exit 1
      if (backup != "-" && (seen[backup]++ || !valid_backup(target, backup))) exit 1
      if (NF == 4) print target, $2, backup, pending
      else print target, $2, backup
    }
  ' "${inputs[@]}"
}

# Targets this machine keeps out of a managed install, one absolute path per
# line. Data, never sourced. Prints the recorded targets; a damaged record is
# an error so that no command guesses which targets the user kept.
read_install_exclusions() {
  local manifest="$1" root="$2" record
  record="${manifest}.excluded.tsv"
  [[ -e "$record" || -L "$record" ]] || return 0
  [[ -f "$record" && ! -L "$record" ]] || {
    echo "error: the exclusion record must be a regular file: $record" >&2; return 1;
  }
  # An excluded path cannot also be a link or backup handled by uninstall.
  DOTAGENTS_INSTALL_ROOT="$root" awk -F '\t' '
    BEGIN { prefix=ENVIRON["DOTAGENTS_INSTALL_ROOT"] "/" }
    FILENAME == ARGV[1] { owned[$1]=1; owned[$3]=1; next }
    {
      path=substr($0, length(prefix)+1)
      if (index($0, prefix) != 1 || !length(path) || $0 ~ /[\t|]/ ||
          path ~ /(^|\/)\.\.?($|\/)|\/\/|^\/|\/$/ || owned[$0] || seen[$0]++) exit 1
      count++
      print
    }
    END { if (!count) exit 1 }
  ' "$manifest" "$record" || {
    echo "error: invalid exclusion record: $record; review it alongside $manifest" >&2; return 1;
  }
}

# Empty output means there is no link. A failed read leaves ownership unknown.
install_link_destination() {
  [[ -L "$1" ]] || return 0
  readlink "$1" || {
    echo "error: cannot read link: $1" >&2
    return 1
  }
}

# Reinstall and uninstall share the same ownership and backup rules.
preview_link_removal() {
  local target="$1" source="$2" backup="$3" current
  current="$(install_link_destination "$target")" || return 1
  if [[ "$current" == "$source" ]]; then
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
  if [[ "$backup" != "-" && ! -e "$backup" && ! -L "$backup" ]]; then
    echo "Recorded backup is missing: $backup"
  fi
}

# Parameters are the layout scope, installation root and expanded row fields.
write_install_row() {
  local mode="$1" root="$2" target="$3" source="$4" backup="$5"
  if [[ "$mode" == project ]]; then
    target="${target#"$root"/}"
    backup="${backup#"$root"/}"
  fi
  printf '%s\t%s\t%s%s\n' "$target" "$source" "$backup" "${6:+$'\t'$6}"
}

root_link_repository() {
  local records="$1" root="$2" agents
  agents="$(DOTAGENTS_ROOT_LINK="$root/.agents" awk -F '\t' '$1 == ENVIRON["DOTAGENTS_ROOT_LINK"] { print $2; exit }' <<< "$records")"
  if [[ "$agents" == /*/agents ]]; then
    printf '%s\n' "${agents%/agents}"
  fi
}

# Sidecar is data, never sourced. Old ledgers retain the unchanged three-column
# format for project installs and for removing previous global installations.
read_install_layout() {
  local manifest="$1" root="$2" mode="${3:-global}" metadata line key value version='' keys='|'
  metadata="${manifest}.meta.tsv"
  recorded_layout=unrecorded
  recorded_agents=''
  recorded_choices=''
  if [[ -L "$manifest" || ( -e "$manifest" && ! -f "$manifest" ) ]]; then
    echo "error: expected a regular installation ledger: $manifest" >&2
    return 1
  fi
  if [[ -f "$manifest" && "$(head -n 1 "$manifest")" == "$REMOVAL_HEADER" ]]; then
    echo "error: final removal cleanup pending in $manifest; rerun uninstall.sh --global for the recorded home" >&2
    return 1
  fi
  # Use the same validated rows for diagnostics, removal and installation.
  recorded_entries="$(install_records "$manifest" "$mode" "$root")" || {
    echo "error: invalid $mode installation ledger: $manifest; review its targets and backups" >&2
    return 1
  }
  if [[ "${4:-}" != uninstall && "$recorded_entries"$'\n' == *$'\t'"$RESTORE_PENDING"$'\n'* ]]; then
    echo "error: backup restoration pending in $manifest; rerun uninstall.sh for this $mode installation" >&2
    return 1
  fi
  if [[ ! -e "$metadata" && ! -L "$metadata" ]]; then
    if [[ -f "$manifest" ]] && { grep -Fqx -- "$MANAGED_LEDGER_HEADER" "$manifest" || awk -F '\t' -v root="$root" 'index($1, root "/.agents/") == 1 { found=1 } END { exit !found }' "$manifest"; }; then
      echo "error: managed installation metadata is missing: $metadata; restore it before install/remove" >&2
      return 1
    fi
    if [[ "$mode" == global && ( -e "${manifest}.excluded.tsv" || -L "${manifest}.excluded.tsv" ) ]]; then
      echo "error: exclusion record without a managed installation: ${manifest}.excluded.tsv; restore its ledger and metadata or move the stale record aside" >&2
      return 1
    fi
    if [[ -f "$manifest" ]]; then
      if [[ "$mode" == project ]]; then
        recorded_layout=project
      else
        recorded_layout=legacy
      fi
    fi
    return 0
  fi
  [[ -f "$metadata" && ! -L "$metadata" && -f "$manifest" && ! -L "$manifest" ]] || {
    echo "error: managed installation needs regular manifest and metadata files: $metadata" >&2; return 1;
  }
  [[ "$(head -n 1 "$manifest")" == "$MANAGED_LEDGER_HEADER" ]] || {
    echo "error: managed ledger header is missing: $manifest" >&2; return 1;
  }
  while IFS= read -r line || [[ -n "$line" ]]; do
    [[ "$line" == *$'\t'* ]] || return 1
    key="${line%%$'\t'*}"
    value="${line#*$'\t'}"
    [[ -n "$key" && -n "$value" && "$value" != *$'\t'* && "$keys" != *"|$key|"* ]] || {
      echo "error: invalid or duplicate managed metadata field: $metadata" >&2; return 1;
    }
    keys+="$key|"
    case "$key" in
      version) [[ "$value" == 1 || "$value" == 2 ]] || return 1; version="$value" ;;
      layout) [[ "$value" == managed ]] || return 1; recorded_layout="$value" ;;
      agents) [[ "$value" == /* && "$value" != *'|'* ]] || return 1; recorded_agents="$value" ;;
      target_root) [[ "$value" == "$root" ]] || return 1 ;;
      choices) [[ "$mode" == global && "$value" == '{'*'}' ]] || return 1; recorded_choices="$value" ;;
      *) echo "error: unknown managed metadata field: $key" >&2; return 1 ;;
    esac
  done < "$metadata"
  [[ "$keys" == *'|layout|'* && "$keys" == *'|agents|'* && "$keys" == *'|target_root|'* &&
    ( ( "$version" == 1 && -z "$recorded_choices" ) || ( "$version" == 2 && -n "$recorded_choices" ) ) ]] || {
    echo "error: incomplete managed installation metadata: $metadata" >&2; return 1;
  }
}

# Older noninteractive installations have no choices and need no Python here.
install_choices() {
  local operation="$1"
  shift
  if ! command -v python3 >/dev/null; then
    echo 'error: interactive install settings require Python 3.9 or later' >&2
    return 1
  fi
  python3 -B "$SCRIPT_DIR/install_choices.py" "$operation" "$target_root" "$fixed" "$@"
}

# Keep the noninteractive v1 and project paths independent of Python. A skipped
# mv -n can return zero, so also check that it consumed the source.
move_to_empty_target() {
  if [[ -n "$recorded_choices" || -n "${choice_plan:-}" ]]; then
    (trap '' HUP INT TERM; install_choices move "$1" "$2")
  else
    finish_file_operation mv -n "$1" "$2" && [[ ! -e "$1" && ! -L "$1" ]]
  fi
}

# Install and removal recognize the recorded link text, even when its source
# no longer exists. A different link to the same inode is a user replacement.
managed_link_matches() {
  local records="$1" target="$2" source="$3"
  [[ "$records" == *$'\n'"$target"$'\t'"$source"$'\t'* &&
     -L "$target" && "$(readlink "$target")" == "$source" ]]
}
