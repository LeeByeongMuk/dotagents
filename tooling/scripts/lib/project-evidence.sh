#!/usr/bin/env bash
# Shared by project.sh inspect and doctor. No project command is invoked.

describe() {
  if [[ "$json" -eq 0 ]]; then printf '%s\n' "$1"; fi
}

record() {
  # Only fixed labels and script families reach the JSON renderer. Do not
  # derive evidence from the human-readable message, which can contain names.
  local item="$1"$'\t'"$2"$'\n'
  if [[ "$1" == gap ]]; then missing=1; fi
  if [[ "$evidence" != *"$item"* ]]; then evidence+="$item"; fi
  if [[ $# -eq 3 ]]; then describe "$3"; fi
}

context_state() {
  # Check only the declared path and stop at the first link, including a
  # dangling parent. Never open the file or list the directory.
  local cursor="$1" remaining="$2"
  while :; do
    cursor="$cursor/${remaining%%/*}"
    if [[ -L "$cursor" ]]; then printf link; return; fi
    if [[ ! -e "$cursor" ]]; then printf missing; return; fi
    [[ "$remaining" == */* ]] || break
    if [[ ! -d "$cursor" ]]; then printf unsupported; return; fi
    remaining="${remaining#*/}"
  done
  if [[ -d "$cursor" ]]; then printf directory
  elif [[ -f "$cursor" && "$cursor" == *.[Mm][Dd] ]]; then printf document
  else printf unsupported; fi
}

verification_heading() {
  # An example inside a fenced code block is not an instruction heading.
  LC_ALL=C awk '
    {
      line = $0
      sub(/\r$/, "", line)
      sub(/^ ? ? ?/, "", line)
      if (fence) {
        if (substr(line, 1, 1) == mark && match(line, /^`+|^~+/) &&
            RLENGTH >= fence && substr(line, RLENGTH+1) ~ /^[ \t]*$/) fence = 0
        next
      }
      if (match(line, /^```+|^~~~+/)) {
        mark = substr(line, 1, 1)
        fence = RLENGTH
        next
      }
      if (match(line, /^#+[ \t]+/) && index(line, "#######") != 1) {
        heading = tolower(substr(line, RLENGTH+1))
        # LC_ALL=C treats Hangul as bytes. Check for an explicit separator,
        # not just a non-ASCII byte, so 검증대기열 is not a verification heading.
        if (sub(/^(verification|validation|검증(방법|하기)?)/, "", heading) &&
            (heading == "" || heading ~ /^[[:space:]]|^(·|ㆍ|–|—|（|：)/ ||
             (heading ~ /^[[:punct:]]/ && heading !~ /^_/))) {
          found = 1
          exit
        }
      }
    }
    END { exit !found }
  ' "$1" 2>/dev/null
}

inspect_starter() {
  # Derive exact bracketed choices and the verification prompt from the
  # maintained templates. Leave provenance lines and custom brackets alone.
  local file="$1" label="$2" kind source markers code
  for kind in generic nextjs; do
    source="$REPO_ROOT/agents/templates/$kind/AGENTS.md"
    [[ -f "$source" && ! -L "$source" ]] || fail "missing regular starter template: $kind"
    markers="$(LC_ALL=C awk '
      /^## / { verification = ($0 == "## Verification"); next }
      verification && NF && !/^```/ { print }
      {
        while (match($0, /`\[[^]]+\]`/)) {
          print substr($0, RSTART, RLENGTH)
          $0 = substr($0, RSTART + RLENGTH)
        }
      }
    ' "$source")" || fail "cannot read starter template: $kind"
    [[ -n "$markers" ]] || fail "no known starter markers: $kind"
    if LC_ALL=C grep -Fq -e "$markers" "$file" 2>/dev/null; then
      record starter "$label"
      record gap placeholders "gap: $label contains unresolved $kind starter text; record actual project rules and checks"
    else
      code=$?
      [[ "$code" -eq 1 ]] || fail "cannot inspect $label"
    fi
  done
}

print_evidence() {
  jq -cn --arg evidence "$evidence" --arg package "$package" --argjson scan "$check_placeholders" \
    --arg selected "$selected_state" '
    ($evidence | split("\n") | map(select(length > 0) | split("\t"))) as $rows
    | def group($name): [$rows[] | select(.[0] == $name) | .[1]] | unique;
    {
      version: 1,
      scope: "project-root",
      commandsExecuted: false,
      instructions: group("instruction"),
      context: group("context"),
      selectedContext: (if $selected == "" then null else $selected end),
      linksSkipped: group("link"),
      lockfiles: group("lock"),
      package: $package,
      verification: {headings: group("heading"), scriptGroups: group("script")},
      placeholders: (if $scan == 1 then group("starter") else null end),
      gaps: group("gap")
    }
  '
}
