#!/usr/bin/env bash
# Validate the actual destination before spending a model call. Each runner
# decides whether an existing regular file can be appended to or replaced.
source "$REPO_ROOT/tooling/scripts/lib/paths.sh"

resolve_eval_output() {
  local dir name
  [[ "$OUTPUT_FILE" == /* ]] || fail "--output must be an absolute path outside the repository"
  # Command substitution would drop a trailing newline from the parent path.
  [[ "$OUTPUT_FILE" != *$'\n'* ]] || fail "--output must not contain a newline"
  [[ "$OUTPUT_FILE" != */ ]] || fail "--output must name a file"
  dir="$(dirname "$OUTPUT_FILE")"
  [[ -d "$dir" ]] || fail "output directory does not exist: $dir"
  dir="$(cd -P "$dir" && [[ "$PWD" != *$'\n'* ]] && pwd -P)" || fail "cannot resolve output directory: $dir"
  name="${OUTPUT_FILE##*/}"
  OUTPUT_FILE="${dir%/}/$name"
  if path_is_within "$REPO_ROOT" "$dir" || [[ "$OUTPUT_FILE" -ef "$REPO_ROOT" ]]; then
    fail "write eval output outside the repository"
  fi
  [[ ! -L "$OUTPUT_FILE" ]] || fail "--output must not be a symbolic link"
  [[ ! -e "$OUTPUT_FILE" || -f "$OUTPUT_FILE" ]] || fail "existing output is not a regular file"
}
