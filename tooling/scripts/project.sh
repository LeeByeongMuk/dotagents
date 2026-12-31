#!/usr/bin/env bash
# Project-owned starters and read-only readiness evidence; no global installation.
set -euo pipefail
unset CDPATH

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd -P)"
source "$SCRIPT_DIR/lib/paths.sh"

usage() {
  cat <<'EOF'
Usage:
  project.sh inspect PROJECT [--json] [--check-placeholders] [--context PATH]
  project.sh doctor PROJECT [--json] [--check-placeholders] [--context PATH]
  project.sh init PROJECT [--template generic|nextjs] [--dry-run|--apply]

PROJECT must be an existing directory. init previews by default; --apply adds
missing local starter files. Existing files and symlinks are always preserved.
inspect and doctor never run project commands. doctor exits 1 for missing evidence.
--json reports root evidence without local paths or script text (requires jq).
--check-placeholders flags unresolved generic and Next.js starter items.
--context checks a project-relative Markdown file or directory as context.
EOF
}
fail() { echo "error: $*" >&2; exit 1; }
[[ $# -gt 0 ]] || { usage >&2; exit 2; }
case "$1" in -h|--help) usage; exit 0 ;; esac
action="$1"; shift
case "$action" in inspect|doctor|init) ;; *) usage >&2; exit 2 ;; esac
[[ $# -gt 0 && "$1" != -* ]] || fail "select an existing project directory"
selected="$1"; shift
template=generic
apply=0
mode_seen=0
json=0
check_placeholders=0
selected_context=''
while [[ $# -gt 0 ]]; do
  if [[ "$action" != init ]]; then
    case "$1" in
      --json) [[ "$json" -eq 0 ]] || fail "duplicate --json"; json=1 ;;
      --check-placeholders)
        [[ "$check_placeholders" -eq 0 ]] || fail "duplicate --check-placeholders"
        check_placeholders=1 ;;
      --context)
        [[ $# -ge 2 && -z "$selected_context" && -n "$2" && "$2" != -* ]] || fail "provide one --context path"
        case "/$2/" in
          *//*|*/./*|*/../*|*/.[Gg][Ii][Tt]/*|*/.[Aa][Gg][Ee][Nn][Tt][Ss]/*|*[[:cntrl:]]*)
            fail "choose a relative context path without dot segments or reserved directories" ;;
        esac
        selected_context="$2"
        shift ;;
      *) fail "unsupported option for project inspection" ;;
    esac
    shift
    continue
  fi
  case "$1" in
    --template) [[ $# -ge 2 ]] || fail "--template requires a name"; template="$2"; shift 2 ;;
    --apply|--dry-run)
      [[ "$mode_seen" -eq 0 ]] || fail "choose either --apply or --dry-run"
      mode_seen=1
      [[ "$1" != --apply ]] || apply=1
      shift ;;
    *) fail "unknown option: $1" ;;
  esac
done
case "$template" in generic|nextjs) ;; *) fail "unsupported template: $template" ;; esac
[[ "$selected" != *$'\n'* && "$selected" != *$'\t'* ]] || fail "project path contains a line separator"
[[ -d "$selected" ]] || fail "project directory does not exist"
project="$(cd "$selected" && pwd -P)"

# Reject symlink components for mutation, including a selected directory alias.
# Read-only commands may inspect an alias but never traverse instruction links.
check_components() {
  local cursor="$1"
  while [[ "$cursor" != / && "$cursor" == */ ]]; do cursor="${cursor%/}"; done
  while [[ "$cursor" != / && "$cursor" != . ]]; do
    [[ ! -L "$cursor" ]] || fail "refusing a symlink path component: $cursor"
    cursor="$(dirname "$cursor")"
  done
}

git_common_directory() {
  local root="$1" common
  common="$(git -C "$root" rev-parse --git-common-dir 2>/dev/null)" || return 1
  case "$common" in /*) ;; *) common="$root/$common" ;; esac
  (cd "$common" && pwd -P)
}

if [[ "$action" != init ]]; then
  source "$SCRIPT_DIR/lib/project-evidence.sh"
  if [[ "$json" -eq 1 ]]; then
    command -v jq >/dev/null 2>&1 || fail "jq is required for --json"
  fi
  evidence=''
  package=absent
  selected_state=''
  missing=0
  instructions=0
  verification=0
  describe "project: $project"
  for relative in AGENTS.md CLAUDE.md GEMINI.md .agents; do
    target="$project/$relative"
    if [[ -L "$target" ]]; then
      record link "$relative" "link: $relative (preserved; target not inspected)"
    elif [[ -f "$target" ]]; then
      describe "local: $relative"
      [[ "$relative" != .agents ]] || continue
      instructions=1
      record instruction "$relative"
      if verification_heading "$target"; then
        record heading "$relative"
        verification=1
      fi
      if [[ "$check_placeholders" -eq 1 ]]; then
        inspect_starter "$target" "$relative"
      fi
    elif [[ -d "$target" ]]; then
      describe "local directory: $relative (contents not traversed)"
    elif [[ -e "$target" ]]; then
      describe "unsupported: $relative (not inspected)"
    else
      describe "missing: $relative"
    fi
  done
  if [[ "$instructions" -eq 0 ]]; then
    record gap instructions 'gap: no regular project-local instruction file'
  fi
  context=0
  for relative in .ai-context docs/context docs/architecture; do
    # Do not follow a symlink at any component of the inspected relative path.
    if [[ -L "$project/${relative%%/*}" || -L "$project/$relative" ]]; then
      record link "$relative" "link: $relative (target not inspected)"
    elif [[ -d "$project/$relative" ]]; then
      record context "$relative" "context location: $relative (content and completeness not validated)"
      context=1
    fi
  done
  if [[ -n "$selected_context" ]]; then
    selected_state="$(context_state "$project" "$selected_context")"
    case "$selected_state" in
      document|directory) describe "context location: selected $selected_state (contents not inspected)" ;;
      *) record gap context "gap: selected context is $selected_state; choose a local Markdown file or directory" ;;
    esac
  elif [[ "$context" -eq 0 ]]; then
    record gap context 'gap: no context directory at .ai-context, docs/context, or docs/architecture; inspect project-specific references manually'
  fi
  for relative in package-lock.json npm-shrinkwrap.json pnpm-lock.yaml yarn.lock bun.lock bun.lockb; do
    if [[ -L "$project/$relative" ]]; then
      record link "$relative" "link: $relative (target not inspected)"
    elif [[ -f "$project/$relative" ]]; then
      record lock "$relative" "package manager evidence: $relative"
    fi
  done
  if [[ -L "$project/package.json" ]]; then
    package=link
    record link package.json 'link: package.json (target not inspected)'
  elif [[ -f "$project/package.json" ]]; then
    command -v jq >/dev/null 2>&1 || fail "jq is required to inspect package.json"
    # Report only known script names, never command contents or arbitrary metadata.
    if scripts="$(jq -ser '
      if length == 1 and (.[0] | type == "object") then .[0] else error("object required") end
      | if has("scripts") then .scripts else {} end
      | if type == "object" then to_entries else error("scripts object required") end
      | map(select(.key | test("^(build|check|lint|test|typecheck)(:[A-Za-z0-9_-]+)*\\z"))
          | select(.value | type == "string" and test("\\S")) | .key)
      | sort | join("\n")
    ' "$project/package.json" 2>/dev/null)"; then
      package=valid
      if [[ -n "$scripts" ]]; then
        while IFS= read -r name; do
          record script "${name%%:*}" "verification candidate: package.json script $name (not executed)"
        done <<< "$scripts"
        verification=1
      else
        describe 'note: no recognized verification script names with nonblank commands in package.json'
      fi
    else
      package=invalid
      record gap package 'gap: package.json is invalid or scripts is not an object'
    fi
  elif [[ -e "$project/package.json" ]]; then
    package=unsupported
  fi
  if [[ "$verification" -eq 0 ]]; then
    record gap verification 'gap: no verification heading or recognized package script. Record project checks under "## Verification" or "## 검증 방법".'
  else
    describe 'verification: guidance or script names found; no commands executed and no passing checks established'
  fi
  describe 'scope: root instruction files and common context locations only; nested instructions and custom conventions require manual review'
  if [[ "$json" -eq 1 ]]; then print_evidence; fi
  [[ "$action" != doctor || "$missing" -eq 0 ]]
  exit $?
fi

case "$selected" in /*) lexical="$selected" ;; *) lexical="$PWD/$selected" ;; esac
check_components "$lexical"
# Never turn the source checkout, home, filesystem root, or their ancestors into
# a target project. Descendants of the checkout are also source-owned.
! path_is_within "$REPO_ROOT" "$project" || fail "project is inside the dotagents source checkout"
if command -v git >/dev/null 2>&1; then
  source_common="$(git_common_directory "$REPO_ROOT" || true)"
  project_common="$(git_common_directory "$project" || true)"
  if [[ "$source_common" -ef "$project_common" ]]; then
    fail "project belongs to the dotagents source repository (including linked worktrees)"
  fi
fi
home_directory="$(resolve_path "${HOME:-/}")" || fail "cannot resolve the home directory"
for protected in / "$REPO_ROOT" "$home_directory"; do
  ! path_is_within "$project" "$protected" || fail "project is a protected directory or its ancestor"
done
cursor="$project"
while [[ "$cursor" != / ]]; do
  parent="${cursor%/*}"
  for tool_directory in .git .agents .claude .codex .gemini; do
    [[ ! "$cursor" -ef "$parent/$tool_directory" ]] || fail "project is inside a tool configuration directory"
  done
  cursor="${parent:-/}"
done

sources=("$REPO_ROOT/agents/templates/$template/AGENTS.md" "$REPO_ROOT/agents/templates/context-docs/project-readme.md")
destinations=(AGENTS.md .ai-context/README.md)
planned=()
for index in 0 1; do
  [[ -f "${sources[$index]}" && ! -L "${sources[$index]}" ]] || fail "starter source is missing or linked"
  relative="${destinations[$index]}"
  target="$project/$relative"
  if [[ "$relative" == */* ]]; then
    parent="$project/${relative%/*}"
    [[ ! -L "$parent" ]] || fail "refusing linked context directory: ${relative%/*}"
    [[ ! -e "$parent" || -d "$parent" ]] || fail "context parent is not a directory: ${relative%/*}"
  fi
  if [[ -e "$target" || -L "$target" ]]; then
    echo "preserve: $relative"
  else
    planned+=("$index")
    echo "create: $relative (source: ${sources[$index]#"$REPO_ROOT/"})"
  fi
done
[[ "$apply" -eq 1 ]] || { echo 'preview only: repeat with --apply to add these files'; exit 0; }
[[ "${#planned[@]}" -gt 0 ]] || { echo 'no changes: existing project files preserved'; exit 0; }

# Stage every byte before publishing. Add-only hard links refuse existing names;
# rollback removes only the exact staged inode, preserving concurrent replacements.
stage="$(mktemp -d "$project/.dotagents-project.XXXXXX")"
created=()
context_created=0
committed=0
cleanup() {
  local index target created_index
  if [[ "$committed" -eq 0 ]]; then
    for ((created_index=0; created_index<${#created[@]}; created_index++)); do
      index="${created[$created_index]}"
      target="$project/${destinations[$index]}"
      if [[ ! -L "$target" && "$target" -ef "$stage/${destinations[$index]##*/}" ]]; then rm -- "$target"; fi
    done
    if [[ "$context_created" -eq 1 ]]; then rmdir "$project/.ai-context" 2>/dev/null || true; fi
  fi
  rm -r -- "$stage"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
for index in "${planned[@]}"; do
  staged="$stage/${destinations[$index]##*/}"
  cat "${sources[$index]}" > "$staged"
  if [[ "$index" -eq 0 ]]; then
    printf '\n## Starter source\n\n- dotagents `%s`; maintained template, not observed project conventions.\n- Read `.ai-context/README.md` and record verified project facts and checks in this file’s Verification section before relying on this starter.\n' "${sources[$index]#"$REPO_ROOT/"}" >> "$staged"
  fi
done
for index in "${planned[@]}"; do
  check_components "$lexical"
  if [[ "${destinations[$index]}" == */* ]]; then
    [[ ! -L "$project/.ai-context" ]] || fail "context directory became a symlink"
    if [[ ! -e "$project/.ai-context" ]]; then
      mkdir "$project/.ai-context"
      context_created=1
    fi
    [[ -d "$project/.ai-context" ]] || fail "context parent is not a directory"
  fi
  # Passing the parent directory fixes the link name to the staged basename;
  # an existing directory or symlink at that name must not be traversed.
  created+=("$index")
  ln "$stage/${destinations[$index]##*/}" "$project/$(dirname "${destinations[$index]}")/"
done
committed=1
echo 'applied: local starters added; review placeholders and run actual project checks'
