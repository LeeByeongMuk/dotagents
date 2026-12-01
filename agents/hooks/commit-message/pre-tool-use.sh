#!/usr/bin/env bash
# PreToolUse hook for Claude Code and Codex (matcher: Bash). Both hosts send
# tool_input.command and cwd on stdin and treat exit 2 as a block. Blocks a
# `git commit` whose message violates agents/rules/git.md; exit 0 allows it.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
input="$(cat)"
command="$(printf '%s' "$input" | jq -r '.tool_input.command // empty')"
cwd="$(printf '%s' "$input" | jq -r '.cwd // empty')"
[[ -n "$command" ]] || exit 0

# Keep all source offsets in bytes, including on Bash 3.2.
message_locale="${LC_ALL:-}"
export LC_ALL=C

block() {
  echo "$*" >&2
  exit 2
}

# Keep decoded shell words, operators and expansion flags separate so quoted
# -C and -F paths stay intact without evaluating any shell commands.
words=() literals=() operators=()
pending_heredocs=() heredoc_bodies=() pending_count=0
word="" quote="" active=0 literal=1 i=0 token_count=0
code_length="${#command}"
blank_re='^[[:blank:]]+'
single_quote_text_re="^[^']+"
double_quote_text_re='^[^"\\$`]+'
unquoted_text_re="^[^][[:space:];&|()<>'\"\\\\\$\`*?~{}]+"
comment_text_re=$'^[^\n]+'
scan_size=4096
scan="" scan_start=0 scan_end=0
refresh_scan() {
  scan_start="$i"
  scan_end=$((i + scan_size))
  # Include one lookahead byte for escapes and substitutions at the boundary.
  scan="${command:$i:$((scan_size + 1))}"
}
push_word() {
  [[ "$active" -eq 1 ]] || return 0
  words[token_count]="$word"
  literals[token_count]="$literal" operators[token_count]=0
  token_count=$((token_count + 1))
  word="" active=0 literal=1
}
# Read from the first byte of the body. The lexer resumes after the matching
# delimiter, so shell-like text in a document never becomes command tokens.
read_document() {
  local marker="$1" strip_tabs="$2" start="$3" line offset="$3"
  document="" document_end="$code_length"
  while IFS= read -r line; do
    offset=$((offset + ${#line} + 1))
    if [[ "$strip_tabs" == '-' ]]; then line="${line#"${line%%[!$'\t']*}"}"; fi
    if [[ "$line" == "$marker" ]]; then
      document_end="$offset"
      return 0
    fi
    document+="$line"$'\n'
  done <<< "${command:$start}"
  return 1
}

# The -m "$(cat <<'EOF' ... EOF)" form carries its message inside one
# substitution. Decode this one form without executing any shell commands.
cat_heredoc_re=$'^\\$\\([[:blank:]]*cat[[:blank:]]*<<(-?)[[:blank:]]*([\'"]?)([a-zA-Z_][a-zA-Z_0-9]*)([\'"]?)[[:blank:]]*\n'
cat_close_re='^[[:space:]]*\)'
read_cat_document() {
  local start="$1" opener_size marker strip_tabs
  [[ "${command:$start}" =~ $cat_heredoc_re ]] || return 1
  [[ "${BASH_REMATCH[2]}" == "${BASH_REMATCH[4]}" ]] || return 1
  opener_size="${#BASH_REMATCH[0]}" strip_tabs="${BASH_REMATCH[1]}" marker="${BASH_REMATCH[3]}"
  read_document "$marker" "$strip_tabs" "$((start + opener_size))" || return 1
  [[ "${command:$document_end}" =~ $cat_close_re ]] || return 1
  i=$((document_end + ${#BASH_REMATCH[0]} - 1))
  while [[ "$document" == *$'\n' ]]; do document="${document%$'\n'}"; done
}
# Keep substitutions opaque even when unquoted: their spaces and operators are
# part of one nonliteral argument, never commands for this hook to execute.
skip_substitution() {
  local delimiter="$1" depth=1 inner_quote="" offset ch next
  i=$((i + ${#delimiter}))
  while [[ "$i" -lt "$code_length" ]]; do
    [[ "$i" -lt "$scan_end" ]] || refresh_scan
    offset=$((i - scan_start))
    ch="${scan:$offset:1}" next="${scan:$((offset + 1)):1}"
    if [[ "$inner_quote" == "'" ]]; then
      [[ "$ch" != "'" ]] || inner_quote=""
    elif [[ "$ch" == '\' ]]; then
      i=$((i + 1))
    elif [[ "$ch" == '$' && "$next" == '(' ]]; then
      skip_substitution '$('
    elif [[ "$ch" == '`' ]]; then
      if [[ "$delimiter" == '`' ]]; then return 0; else skip_substitution '`'; fi
    elif [[ "$inner_quote" == '"' ]]; then
      [[ "$ch" != '"' ]] || inner_quote=""
    elif [[ "$ch" == "'" || "$ch" == '"' ]]; then
      inner_quote="$ch"
    elif [[ "$delimiter" == '$(' ]]; then
      case "$ch" in
        '(') depth=$((depth + 1)) ;;
        ')') depth=$((depth - 1)); [[ "$depth" -gt 0 ]] || return 0 ;;
      esac
    fi
    i=$((i + 1))
  done
}
while [[ "$i" -lt "$code_length" ]]; do
  [[ "$i" -lt "$scan_end" ]] || refresh_scan
  offset=$((i - scan_start))
  ch="${scan:$offset:1}" next="${scan:$((offset + 1)):1}"
  # Consume long literal runs together to fit the host hook timeout.
  if [[ "$quote" == "'" ]]; then
    if [[ "$ch" == "'" ]]; then
      quote=""
    elif [[ "${scan:$offset}" =~ $single_quote_text_re ]]; then
      word+="${BASH_REMATCH[0]}"
      i=$((i + ${#BASH_REMATCH[0]}))
      continue
    fi
  elif [[ "$ch" == '\' && "$quote" != "'" ]]; then
    if [[ "$quote" == '"' && "$next" != [\$\`\"\\] && "$next" != $'\n' ]]; then
      word+="$ch"
    else
      if [[ "$next" != $'\n' ]]; then
        active=1
        word+="$next"
      fi
      i=$((i + 1))
    fi
  elif [[ "$ch" == '$' && "$next" == '(' || "$ch" == '`' ]]; then
    expansion_start="$i"
    if [[ "$ch" == '$' ]] && read_cat_document "$i"; then
      active=1 literal=0
      word+="$document"
      i=$((i + 1))
      continue
    fi
    if [[ "$ch" == '$' ]]; then skip_substitution '$('; else skip_substitution '`'; fi
    active=1 literal=0
    word+="${command:$expansion_start:$((i - expansion_start + 1))}"
  elif [[ "$quote" == '"' ]]; then
    if [[ "$ch" == '"' ]]; then
      quote=""
    elif [[ "${scan:$offset}" =~ $double_quote_text_re ]]; then
      word+="${BASH_REMATCH[0]}"
      i=$((i + ${#BASH_REMATCH[0]}))
      continue
    else
      [[ "$ch" != '$' && "$ch" != '`' ]] || literal=0
      word+="$ch"
    fi
  elif [[ "$ch" == "'" || "$ch" == '"' ]]; then
    active=1 quote="$ch"
  elif [[ "$ch" == [[:blank:]] && "$next" == [[:blank:]] && "${scan:$offset}" =~ $blank_re ]]; then
    push_word
    i=$((i + ${#BASH_REMATCH[0]}))
    continue
  elif [[ "$ch" == [[:space:]] && "$ch" != $'\n' ]]; then
    push_word
  elif [[ "$ch" == [\;\&\|\(\)\<\>] || "$ch" == $'\n' ]]; then
    push_word
    operator="$ch"
    if [[ "$ch" == '>' && "$next" == '>' ]]; then
      i=$((i + 1)) operator='>>'
    elif [[ "$ch" == '<' && "$next" == '<' ]]; then
      i=$((i + 1)) operator='<<'
      if [[ "${command:$((i + 1)):1}" == '-' ]]; then i=$((i + 1)) operator='<<-'; fi
      if [[ "${command:$((i + 1)):1}" == '<' ]]; then
        i=$((i + 1)) operator='<<<'
      else
        pending_heredocs[pending_count]="$token_count"
        pending_count=$((pending_count + 1))
      fi
    fi
    words[token_count]="$operator"
    literals[token_count]=1 operators[token_count]=1
    token_count=$((token_count + 1))
    if [[ "$ch" == $'\n' && "$pending_count" -gt 0 ]]; then
      for ((h = 0; h < pending_count; h++)); do
        op="${pending_heredocs[h]}"
        [[ "$((op + 1))" -lt "$token_count" && "${operators[op + 1]}" -eq 0 ]] || continue
        if ! read_document "${words[op + 1]}" "${words[op]#<<}" "$((i + 1))"; then
          i="$code_length"
          break
        fi
        heredoc_bodies[op]="$document"
        i=$((document_end - 1))
      done
      pending_count=0
    fi
  elif [[ "$ch" == '#' && "$active" -eq 0 ]]; then
    while [[ "$i" -lt "$code_length" ]]; do
      [[ "$i" -lt "$scan_end" ]] || refresh_scan
      offset=$((i - scan_start))
      [[ "${scan:$offset}" =~ $comment_text_re ]] || break
      i=$((i + ${#BASH_REMATCH[0]}))
    done
    continue
  else
    active=1
    case "$ch" in '$'|'`'|'*'|'?'|'['|'~'|'{'|'}') literal=0 ;; esac
    if [[ "${scan:$offset}" =~ $unquoted_text_re ]]; then
      word+="${BASH_REMATCH[0]}"
      i=$((i + ${#BASH_REMATCH[0]}))
      continue
    fi
    word+="$ch"
  fi
  i=$((i + 1))
done
push_word

# Validate the already-tokenized arguments of one commit. Redirection operands
# and words belonging to a later command cannot supply its flags or message.
check_commit() {
  local index="$1" repo_dir="$2" unresolved_dir="$3" arg file="" count=0
  local stdin_document="" has_document=0 parse_options=1 reuse=0 message="" part
  for ((index++; index < token_count; index++)); do
    arg="${words[index]}"
    if [[ "${operators[index]}" -eq 1 ]]; then
      case "$arg" in
        '<<'|'<<-')
          if [[ -n "${heredoc_bodies[index]+set}" ]]; then
            stdin_document="${heredoc_bodies[index]}" has_document=1
          fi
          index=$((index + 1)); continue ;;
        '<'|'>'|'>>'|'<<<') index=$((index + 1)); continue ;;
        *) break ;;
      esac
    fi
    [[ "$parse_options" -eq 1 ]] || continue
    case "$arg" in
      --) parse_options=0; continue ;;
      --no-edit|--reuse-message|--reuse-message=*|--reedit-message|--reedit-message=*|--fixup|--fixup=*|--squash|--squash=*|-c|-C)
        reuse=1; continue ;;
      -F|--file)
        index=$((index + 1))
        [[ "$index" -lt "$token_count" && "${operators[index]}" -eq 0 ]] || break
        file="${words[index]}" ;;
      -F?*) file="${arg#-F}" ;;
      --file=*) file="${arg#--file=}" ;;
      *)
        if [[ "$arg" == --message=* ]]; then
          part="${arg#--message=}"
        elif [[ "$arg" == --message || "$arg" =~ ^-[a-zA-Z]*m ]]; then
          # Git consumes everything after the first message option in a cluster.
          part="${arg#*m}"
          if [[ "$arg" == --message || -z "$part" ]]; then
            index=$((index + 1))
            [[ "$index" -lt "$token_count" && "${operators[index]}" -eq 0 ]] || break
            part="${words[index]}"
          fi
        else
          continue
        fi
        if [[ "$count" -gt 0 ]]; then message+=$'\n\n'; fi
        message+="$part" count=$((count + 1))
        continue ;;
    esac
    [[ "${literals[index]}" -eq 1 ]] || block "cannot resolve commit message file before the command runs. Use a literal path, -m, or a heredoc."
  done

  [[ "$reuse" -eq 0 || "$count" -gt 0 || -n "$file" ]] || return 0
  [[ "$unresolved_dir" -eq 0 ]] || block "cannot resolve git -C directory before the command runs. Use a literal directory so the repository commit policy can be checked."
  if [[ "$count" -gt 0 ]]; then
    printf '%s\n' "$message" > "$tmp"
  elif [[ "$file" == '-' && "$has_document" -eq 1 ]]; then
    printf '%s' "$stdin_document" > "$tmp"
  elif [[ -n "$file" && "$file" != '-' ]]; then
    [[ "$file" == /* ]] || file="$repo_dir/$file"
    [[ -f "$file" ]] || block "commit message file is not readable before the command runs: $file. Pass the message with -m or a heredoc."
    cp "$file" "$tmp"
  else
    block "could not find the commit message in the command. Pass it with -m, -F, or a heredoc so it can be validated against agents/rules/git.md."
  fi
  if ! LC_ALL="$message_locale" DOTAGENTS_REPO_DIR="$repo_dir" "$here/check.sh" "$tmp" 2> "$tmp.err"; then
    block "$(cat "$tmp.err")"
  fi
}

# Only global -C options change Git's working directory. Once we reach commit,
# -C is a different option (reuse-message) and must not change the target.
tmp=""
command_position=1 prefix="" redirect_operand=0
for ((i = 0; i < token_count; i++)); do
  arg="${words[i]}"
  if [[ "${operators[i]}" -eq 1 ]]; then
    case "$arg" in
      ';'|'&'|'|'|'('|$'\n') command_position=1 prefix="" redirect_operand=0 ;;
      '<'|'>'|'>>'|'<<'|'<<-'|'<<<') redirect_operand=1 ;;
      ')') command_position=0 ;;
    esac
    continue
  fi
  if [[ "$redirect_operand" -eq 1 ]]; then redirect_operand=0; continue; fi
  [[ "$command_position" -eq 1 ]] || continue
  # Bounded command prefixes, rather than arbitrary words before "git". This
  # prevents quoted data such as printf '%s\n' 'git' 'commit' from being checked.
  [[ ! "$arg" =~ ^[A-Za-z_][A-Za-z0-9_]*= ]] || continue
  case "$prefix:$arg" in
    command:-p|command:--|exec:-c|exec:-l|exec:--|env:-i|env:--ignore-environment|env:--|sudo:-n|sudo:-E|sudo:--)
      continue ;;
    env:-u|env:--unset|sudo:-u|sudo:-g|exec:-a) i=$((i + 1)); continue ;;
    env:--unset=*) continue ;;
  esac
  case "$arg" in
    env|command|exec|sudo) prefix="$arg"; continue ;;
    if|then|elif|else|while|until|do) prefix=""; continue ;;
    '!') continue ;;
  esac
  command_position=0
  [[ "$arg" == git && "${literals[i]}" -eq 1 ]] || continue
  candidate_dir="${cwd:-$PWD}" candidate_unresolved=0
  j=$((i + 1))
  while [[ "$j" -lt "$token_count" && "${operators[j]}" -eq 0 ]]; do
    arg="${words[j]}"
    case "$arg" in
      commit)
        if [[ -z "$tmp" ]]; then
          tmp="$(mktemp "${TMPDIR:-/tmp}/dotagents-commit.XXXXXX")"
          trap 'rm -f "$tmp" "$tmp.err"' EXIT
        fi
        check_commit "$j" "$candidate_dir" "$candidate_unresolved"
        break ;;
      -C)
        j=$((j + 1))
        [[ "$j" -lt "$token_count" && "${operators[j]}" -eq 0 ]] || break
        dir="${words[j]}"
        [[ "${literals[j]}" -eq 1 ]] || candidate_unresolved=1 ;;
      -C?*)
        dir="${arg#-C}"
        [[ "${literals[j]}" -eq 1 ]] || candidate_unresolved=1 ;;
      -c|--git-dir|--work-tree|--namespace|--config-env)
        j=$((j + 2))
        continue ;;
      -*) j=$((j + 1)); continue ;;
      *) break ;;
    esac
    if [[ -n "$dir" ]]; then
      if [[ "$dir" == /* ]]; then candidate_dir="$dir"; else candidate_dir+="/$dir"; fi
    fi
    j=$((j + 1))
  done
done
exit 0
