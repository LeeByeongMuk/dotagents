#!/usr/bin/env bash
MANAGED_LEDGER_HEADER='# dotagents-layout=managed-v1'
REMOVAL_HEADER='# dotagents-removal-complete-v1'

# Fixed installation declarations and the bounded global managed-layout contract.
# Format: target relative to home/project | source | kind | diagnostic label.
fixed_install_entries() {
  local mode="$1" layout="$2" agents="$3" repo
  repo="$(dirname "$agents")"
  if [[ "$mode" == project ]]; then
    printf '%s\n' ".agents|$agents|root|managed .agents link" \
      "AGENTS.md|$repo/dist/codex/AGENTS.md|host|host entry point" \
      "CLAUDE.md|$repo/dist/claude/CLAUDE.md|host|host entry point" \
      "GEMINI.md|$repo/dist/gemini/GEMINI.md|host|host entry point"
    return
  fi
  if [[ "$layout" == legacy ]]; then
    printf '%s\n' ".agents|$agents|root|managed .agents link"
  else
    printf '%s\n' ".agents/rules|$agents/rules|link|shared rules link" \
      ".agents/hooks|$agents/hooks|link|shared hooks link" \
      ".agents/templates|$agents/templates|link|shared templates link"
  fi
  printf '%s\n' ".claude/CLAUDE.md|$repo/dist/claude/CLAUDE.md|host|host entry point" \
    ".codex/AGENTS.md|$repo/dist/codex/AGENTS.md|host|host entry point" \
    ".gemini/GEMINI.md|$repo/dist/gemini/GEMINI.md|host|host entry point"
  if [[ "$layout" == legacy ]]; then
    printf '%s\n' ".claude/settings.json|$agents/adapters/claude/settings.json|link|Claude settings link" \
      ".codex/hooks.json|$agents/adapters/codex/hooks.json|link|Codex commit hook link"
  else
    printf '%s\n' ".claude/settings.json|$agents/adapters/claude/hooks.example.json|seed|Claude required commit hook" \
      ".codex/hooks.json|$agents/adapters/codex/hooks.json|seed|Codex required commit hook"
  fi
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

# The legacy root link can change during install or when its backup is restored.
# Reject any parent path that passes through it, or reaches a source checkout
# directly. Ordinary symlinked host directories outside those roots still work.
legacy_target_parent() {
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
  if [[ "$mode" != project ]]; then
    cat "$manifest"
    return
  fi
  DOTAGENTS_PROJECT_ROOT="$root" awk -F '\t' '
    BEGIN { root=ENVIRON["DOTAGENTS_PROJECT_ROOT"]; OFS="\t" }
    FNR == NR {
      if ($1 ~ /\/\.agents$/) old_root=substr($1, 1, length($1)-8)
      else if (!fallback && match($1, /\/(AGENTS\.md|CLAUDE\.md|GEMINI\.md|\.claude\/skills\/[a-z0-9-]+)$/))
        fallback=substr($1, 1, RSTART-1)
      next
    }
    function local_path(path,   prefix) {
      if (path ~ /^\//) {
        prefix=(old_root ? old_root : fallback)
        if (prefix == "") prefix=root
        if (!prefix || index(path, prefix "/") != 1) return ""
        path=substr(path, length(prefix)+2)
      }
      if (path == "" || path ~ /(^|\/)\.\.?(\/|$)/ || path ~ /\/\/|^\/|\/$/) return ""
      return root "/" path
    }
    {
      target=local_path($1)
      backup=(($3 == "" || $3 == "-") ? "-" : local_path($3))
      if (NF != 3 || !target || $2 !~ /^\// || !backup) exit 1
      if (backup != "-") {
        parent=target; sub(/[^\/]+$/, "", parent)
        backup_parent=backup; sub(/[^\/]+$/, "", backup_parent)
        if (parent != backup_parent || backup == target) exit 1
      }
      print target, $2, backup
    }
  ' "$manifest" "$manifest"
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
  # An excluded path cannot also be an owned ledger entry. In that state
  # uninstall cannot tell whether it should remove the link or preserve it.
  DOTAGENTS_INSTALL_ROOT="$root" awk -F '\t' '
    BEGIN { prefix=ENVIRON["DOTAGENTS_INSTALL_ROOT"] "/" }
    FILENAME == ARGV[1] { owned[$1]=1; next }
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

# Parameters are the layout scope, installation root and expanded row fields.
write_install_row() {
  local mode="$1" root="$2" target="$3" source="$4" backup="$5"
  if [[ "$mode" == project ]]; then
    target="${target#"$root"/}"
    backup="${backup#"$root"/}"
  fi
  printf '%s\t%s\t%s\n' "$target" "$source" "$backup"
}

legacy_recorded_repository() {
  local records="$1" root="$2" agents
  agents="$(DOTAGENTS_ROOT_LINK="$root/.agents" awk -F '\t' '$1 == ENVIRON["DOTAGENTS_ROOT_LINK"] { print $2; exit }' <<< "$records")"
  if [[ "$agents" == /*/agents ]]; then
    printf '%s\n' "${agents%/agents}"
  fi
}

# Sidecar is data, never sourced. Old ledgers retain the unchanged three-column
# format. Only managed installs need explicit metadata; a legacy .agents row or
# an unrecorded legacy symlink remains supported by the calling diagnostic.
read_install_layout() {
  local manifest="$1" root="$2" mode="${3:-global}" metadata line key value count=0 keys='|'
  metadata="${manifest}.meta.tsv"
  recorded_layout=legacy
  recorded_agents=''
  if [[ -f "$manifest" && "$(head -n 1 "$manifest")" == "$REMOVAL_HEADER" ]]; then
    echo "error: final removal cleanup pending in $manifest; rerun uninstall.sh --global for the recorded home" >&2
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
    count=$((count + 1))
    case "$key" in
      version) [[ "$value" == 1 ]] || return 1 ;;
      layout) [[ "$value" == managed ]] || return 1; recorded_layout="$value" ;;
      agents) [[ "$value" == /* && "$value" != *'|'* ]] || return 1; recorded_agents="$value" ;;
      target_root) [[ "$value" == "$root" ]] || return 1 ;;
      *) echo "error: unknown managed metadata field: $key" >&2; return 1 ;;
    esac
  done < "$metadata"
  [[ "$count" -eq 4 && "$keys" == *'|version|'* && "$keys" == *'|layout|'* && "$keys" == *'|agents|'* && "$keys" == *'|target_root|'* ]] || {
    echo "error: incomplete managed installation metadata: $metadata" >&2; return 1;
  }
}
