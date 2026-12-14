#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd -P)"
TEST_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/dotagents-test.XXXXXX")"
TEST_ROOT="$(cd "$TEST_ROOT" && pwd -P)"
trap 'rm -r "$TEST_ROOT"' EXIT

fail() { echo "test failed: $*" >&2; exit 1; }
assert_link() { [[ -L "$1" && -e "$1" ]] || fail "expected live link: $1"; }

home_dir="$TEST_ROOT/home"
state_dir="$TEST_ROOT/state"
mkdir -p "$home_dir"

echo 'scenario: mixed installation scopes cannot select the wrong target'
scope_project="$TEST_ROOT/scope-project"
mkdir "$scope_project"
for action in install uninstall; do
  script="$REPO_ROOT/tooling/scripts/$action.sh"
  for order in first last; do
    options=(--global --project "$scope_project")
    if [[ "$order" == last ]]; then options=(--project "$scope_project" --global); fi
    if DOTAGENTS_HOME="$home_dir" XDG_STATE_HOME="$state_dir" "$script" "${options[@]}" > "$TEST_ROOT/scope" 2>&1; then
      fail "$action accepted both --project and --global"
    fi
    grep -Fq 'cannot be combined' "$TEST_ROOT/scope" || fail "$action did not explain the scope conflict"
  done
done
[[ -z "$(ls -A "$scope_project")$(ls -A "$home_dir")" && ! -e "$state_dir" ]] || fail 'mixed scopes changed files'

echo 'scenario: project writers share a lock and interruptions during acquisition release it'
project_lock="$scope_project/.dotagents-install.tsv.lock"
mkdir "$project_lock" "$TEST_ROOT/lock-bin"
cat > "$TEST_ROOT/lock-bin/mkdir" <<'WRAPPER'
#!/usr/bin/env bash
set -eu
export PATH="$ORIGINAL_PATH"
mkdir "$@"
if [[ "$1" == "$PROJECT_LOCK" ]]; then kill -s "$LOCK_SIGNAL" "$PPID"; fi
WRAPPER
chmod +x "$TEST_ROOT/lock-bin/mkdir"
for action in install uninstall; do
  script="$REPO_ROOT/tooling/scripts/$action.sh"
  ! "$script" --project "$scope_project" > "$TEST_ROOT/scope" 2>&1 || fail "$action ignored a held project lock"
  grep -Fq 'installation lock' "$TEST_ROOT/scope" || fail "$action did not report the held lock"
  "$script" --project "$scope_project" --dry-run > /dev/null
  [[ -d "$project_lock" ]] || fail "$action released another writer's lock"
done
rmdir "$project_lock"
for action in install uninstall; do
  for signal in HUP TERM; do
    status=0
    ORIGINAL_PATH="$PATH" PATH="$TEST_ROOT/lock-bin:$PATH" PROJECT_LOCK="$project_lock" LOCK_SIGNAL="$signal" \
      "$REPO_ROOT/tooling/scripts/$action.sh" --project "$scope_project" > "$TEST_ROOT/scope" 2>&1 || status=$?
    [[ "$status" -eq $((128 + $(kill -l "$signal"))) && -z "$(ls -A "$scope_project")" ]] || fail "$action did not stop cleanly on $signal during acquisition"
  done
done

echo 'scenario: project restoration cannot move an unrelated sibling'
printf 'keep\n' > "$scope_project/notes.md"
ln -s "$REPO_ROOT/README.md" "$scope_project/AGENTS.md"
for other in notes.md AGENTS.md.notes; do
  printf 'AGENTS.md\t%s\t%s\n' "$REPO_ROOT/README.md" "$other" > "$scope_project/.dotagents-install.tsv"
  for action in install uninstall; do
    ! "$REPO_ROOT/tooling/scripts/$action.sh" --project "$scope_project" > "$TEST_ROOT/scope" 2>&1 || fail "$action accepted an unrelated backup"
    grep -Fq 'invalid project installation ledger' "$TEST_ROOT/scope" || fail "$action missed the bad project ledger"
    assert_link "$scope_project/AGENTS.md"
    grep -Fxq keep "$scope_project/notes.md" || fail "$action changed an unrelated file"
  done
done

for extra in $'-\trestore-pending-v1' $'AGENTS.md.backup\tunknown'; do
  printf 'AGENTS.md\t%s\t%s\n' "$REPO_ROOT/README.md" "$extra" > "$scope_project/.dotagents-install.tsv"
  ! "$REPO_ROOT/tooling/scripts/uninstall.sh" --project "$scope_project" > "$TEST_ROOT/scope" 2>&1 || fail 'accepted a malformed restore marker'
  grep -Fq 'invalid project installation ledger' "$TEST_ROOT/scope" || fail 'invalid restore marker was not diagnosed'
  assert_link "$scope_project/AGENTS.md"
done

echo "scenario 1: clean global install"
DOTAGENTS_HOME="$home_dir" XDG_STATE_HOME="$state_dir" "$REPO_ROOT/tooling/scripts/install.sh" --global >/dev/null
assert_link "$home_dir/.agents/rules"
[[ -d "$home_dir/.agents" && ! -L "$home_dir/.agents" ]] || fail "global .agents must be a directory"
assert_link "$home_dir/.claude/CLAUDE.md"
[[ -f "$home_dir/.claude/settings.json" && ! -L "$home_dir/.claude/settings.json" ]] || fail "expected a user-owned .claude/settings.json"
assert_link "$home_dir/.claude/skills/product-development-workflow"
assert_link "$home_dir/.claude/skills/fsd-refactor"
assert_link "$home_dir/.agents/skills/fsd-refactor"
[[ -f "$home_dir/.agents/skills/fsd-refactor/agents/openai.yaml" ]] || fail "global FSD discovery does not expose metadata"
assert_link "$home_dir/.claude/skills/dotagents-promote"
assert_link "$home_dir/.claude/skills/usage-guide"
assert_link "$home_dir/.claude/skills/repo-activity-review"
assert_link "$home_dir/.agents/skills/repo-activity-review"
[[ -f "$home_dir/.claude/skills/repo-activity-review/references/recurring.md" ]] || fail "global Claude install does not expose activity recurring guidance"
[[ -f "$home_dir/.agents/skills/repo-activity-review/references/recurring.md" ]] || fail "global shared discovery does not expose activity recurring guidance"
assert_link "$home_dir/.codex/AGENTS.md"
[[ -f "$home_dir/.codex/hooks.json" && ! -L "$home_dir/.codex/hooks.json" ]] || fail "expected a user-owned .codex/hooks.json"
assert_link "$home_dir/.gemini/GEMINI.md"
assert_link "$home_dir/.agents/skills/product-development-workflow"
[[ -f "$home_dir/.claude/skills/product-development-workflow/references/claude-code.md" ]] || fail "Claude install does not expose Claude verification guidance"
[[ -f "$home_dir/.agents/skills/product-development-workflow/references/codex-cli.md" ]] || fail "Codex install does not expose Codex verification guidance"
[[ -f "$home_dir/.agents/skills/product-development-workflow/references/brief-template.md" ]] || fail "installed workflow does not expose the conditional Brief template"
[[ ! -e "$home_dir/.agents/skills/product-development-workflow/references/model-verification.md" ]] || fail "installed workflow still exposes the removed combined host guidance"
[[ "$(readlink "$home_dir/.claude/CLAUDE.md")" == "$REPO_ROOT/dist/claude/CLAUDE.md" ]] || fail "Claude adapter source was not updated"
cmp "$home_dir/.claude/settings.json" "$REPO_ROOT/agents/adapters/claude/hooks.example.json" || fail "unexpected Claude settings seed"
jq -e '.hooks.PreToolUse' "$home_dir/.claude/settings.json" >/dev/null || fail "installed Claude settings do not register the commit hook"
jq -e '.hooks.PreToolUse' "$home_dir/.codex/hooks.json" >/dev/null || fail "installed Codex hooks do not register the commit hook"
[[ "$(readlink "$home_dir/.codex/AGENTS.md")" == "$REPO_ROOT/dist/codex/AGENTS.md" ]] || fail "Codex adapter source was not updated"
[[ "$(readlink "$home_dir/.gemini/GEMINI.md")" == "$REPO_ROOT/dist/gemini/GEMINI.md" ]] || fail "Gemini adapter source was not updated"
[[ "$(readlink "$home_dir/.claude/skills/product-development-workflow")" == "$REPO_ROOT/agents/skills/owned/product-development-workflow" ]] || fail "Claude workflow skill source is incorrect"
[[ "$(readlink "$home_dir/.claude/skills/fsd-refactor")" == "$REPO_ROOT/agents/skills/owned/fsd-refactor" ]] || fail "Claude FSD skill source is incorrect"
[[ "$(readlink "$home_dir/.claude/skills/dotagents-promote")" == "$REPO_ROOT/agents/skills/owned/dotagents-promote" ]] || fail "Claude promote skill source is incorrect"
[[ "$(readlink "$home_dir/.claude/skills/usage-guide")" == "$REPO_ROOT/agents/skills/owned/usage-guide" ]] || fail "Claude usage guide skill source is incorrect"
[[ "$(readlink "$home_dir/.claude/skills/repo-activity-review")" == "$REPO_ROOT/agents/skills/owned/repo-activity-review" ]] || fail "Claude activity skill source is incorrect"

echo "scenario 2: repeated install is idempotent"
DOTAGENTS_HOME="$home_dir" XDG_STATE_HOME="$state_dir" "$REPO_ROOT/tooling/scripts/install.sh" --global >/dev/null
assert_link "$home_dir/.codex/AGENTS.md"

assert_link "$home_dir/.claude/skills/fsd-refactor"
[[ "$(readlink "$home_dir/.claude/skills/fsd-refactor")" == "$REPO_ROOT/agents/skills/owned/fsd-refactor" ]] || fail "repeated install changed the FSD source"

echo "scenario 3: existing file blocks install without changes"
conflict_home="$TEST_ROOT/conflict-home"
mkdir -p "$conflict_home/.claude"
printf '%s\n' 'user content' > "$conflict_home/.claude/CLAUDE.md"
if DOTAGENTS_HOME="$conflict_home" XDG_STATE_HOME="$TEST_ROOT/conflict-state" "$REPO_ROOT/tooling/scripts/install.sh" --global >/dev/null 2>&1; then
  fail "conflicting install should fail"
fi
grep -q 'user content' "$conflict_home/.claude/CLAUDE.md" || fail "conflicting file changed"
[[ ! -e "$conflict_home/.agents" ]] || fail "partial install occurred"

echo "scenario 4: reinstall repairs links after repository move"
moved_repo="$TEST_ROOT/moved-dotagents"
cp -R "$REPO_ROOT" "$moved_repo"
moved_repo="$(cd "$moved_repo" && pwd -P)"
DOTAGENTS_HOME="$home_dir" XDG_STATE_HOME="$state_dir" "$moved_repo/tooling/scripts/install.sh" --global >/dev/null
[[ "$(readlink "$home_dir/.agents/rules")" == "$moved_repo/agents/rules" ]] || fail "moved source was not applied"

assert_link "$home_dir/.claude/skills/fsd-refactor"
assert_link "$home_dir/.agents/skills/fsd-refactor"
[[ "$(readlink "$home_dir/.claude/skills/fsd-refactor")" == "$moved_repo/agents/skills/owned/fsd-refactor" ]] || fail "reinstall did not repair the FSD source after repository move"

echo "scenario 5: user-replaced file is preserved during uninstall"
modified_home="$TEST_ROOT/modified-home"
modified_state="$TEST_ROOT/modified-state"
mkdir -p "$modified_home"
DOTAGENTS_HOME="$modified_home" XDG_STATE_HOME="$modified_state" "$REPO_ROOT/tooling/scripts/install.sh" --global >/dev/null
unlink "$modified_home/.gemini/GEMINI.md"
printf '%s\n' 'user replacement' > "$modified_home/.gemini/GEMINI.md"
DOTAGENTS_HOME="$modified_home" XDG_STATE_HOME="$modified_state" "$REPO_ROOT/tooling/scripts/uninstall.sh" --global >/dev/null 2>&1
grep -q 'user replacement' "$modified_home/.gemini/GEMINI.md" || fail "user-replaced file was removed"
[[ ! -e "$modified_home/.claude/skills/product-development-workflow" ]] || fail "workflow skill link was not removed"
[[ ! -e "$modified_home/.claude/skills/fsd-refactor" && ! -L "$modified_home/.claude/skills/fsd-refactor" ]] || fail "FSD skill link was not removed"
[[ ! -e "$modified_home/.claude/skills/dotagents-promote" ]] || fail "promote skill link was not removed"
[[ ! -e "$modified_home/.claude/skills/usage-guide" ]] || fail "usage guide skill link was not removed"
[[ ! -e "$modified_home/.claude/skills/repo-activity-review" && ! -L "$modified_home/.claude/skills/repo-activity-review" ]] || fail "activity skill link was not removed"
[[ ! -e "$modified_home/.agents/skills/repo-activity-review" ]] || fail "activity shared discovery survived global removal"

echo "scenario 6: make install preserves conflicting user instructions, explicit force backs them up"
backup_home="$TEST_ROOT/backup-home"
backup_state="$TEST_ROOT/backup-state"
mkdir -p "$backup_home/.codex"
printf '%s\n' 'preserve me' > "$backup_home/.codex/AGENTS.md"
if DOTAGENTS_HOME="$backup_home" XDG_STATE_HOME="$backup_state" make -C "$REPO_ROOT" install >/dev/null 2>&1; then
  fail "make install replaced conflicting instructions without --force"
fi
grep -Fxq 'preserve me' "$backup_home/.codex/AGENTS.md" || fail "make install changed the user file"
DOTAGENTS_HOME="$backup_home" XDG_STATE_HOME="$backup_state" "$REPO_ROOT/tooling/scripts/install.sh" --global --force >/dev/null
assert_link "$backup_home/.codex/AGENTS.md"
DOTAGENTS_HOME="$backup_home" XDG_STATE_HOME="$backup_state" "$REPO_ROOT/tooling/scripts/uninstall.sh" --global >/dev/null
[[ -f "$backup_home/.codex/AGENTS.md" ]] || fail "backup was not restored"
grep -q 'preserve me' "$backup_home/.codex/AGENTS.md" || fail "restored content changed"

echo "scenario 7: clean project install uses reorganized adapters"
project_dir="$TEST_ROOT/project"
mkdir -p "$project_dir"
"$REPO_ROOT/tooling/scripts/install.sh" --project "$project_dir" >/dev/null
assert_link "$project_dir/.agents"
assert_link "$project_dir/AGENTS.md"
assert_link "$project_dir/CLAUDE.md"
assert_link "$project_dir/.claude/skills/product-development-workflow"
assert_link "$project_dir/.claude/skills/fsd-refactor"
assert_link "$project_dir/.agents/skills/fsd-refactor"
[[ -f "$project_dir/.agents/skills/fsd-refactor/agents/openai.yaml" ]] || fail "project FSD discovery does not expose metadata"
[[ "$(readlink "$project_dir/.claude/skills/fsd-refactor")" == "$REPO_ROOT/agents/skills/owned/fsd-refactor" ]] || fail "project Claude FSD skill source is incorrect"
assert_link "$project_dir/.claude/skills/dotagents-promote"
assert_link "$project_dir/.claude/skills/usage-guide"
assert_link "$project_dir/.claude/skills/repo-activity-review"
assert_link "$project_dir/.agents/skills/repo-activity-review"
[[ "$(readlink "$project_dir/.claude/skills/repo-activity-review")" == "$REPO_ROOT/agents/skills/owned/repo-activity-review" ]] || fail "project Claude activity skill source is incorrect"
[[ -f "$project_dir/.claude/skills/repo-activity-review/references/recurring.md" ]] || fail "project Claude install does not expose activity recurring guidance"
[[ -f "$project_dir/.agents/skills/repo-activity-review/references/recurring.md" ]] || fail "project shared discovery does not expose activity recurring guidance"
assert_link "$project_dir/GEMINI.md"
assert_link "$project_dir/.agents/skills/product-development-workflow"
[[ -f "$project_dir/.claude/skills/product-development-workflow/references/claude-code.md" ]] || fail "project Claude install does not expose Claude verification guidance"
[[ -f "$project_dir/.agents/skills/product-development-workflow/references/codex-cli.md" ]] || fail "project Codex install does not expose Codex verification guidance"
[[ -f "$project_dir/.agents/skills/product-development-workflow/references/brief-template.md" ]] || fail "project workflow does not expose the conditional Brief template"
[[ "$(readlink "$project_dir/AGENTS.md")" == "$REPO_ROOT/dist/codex/AGENTS.md" ]] || fail "project Codex adapter source is incorrect"
[[ "$(readlink "$project_dir/CLAUDE.md")" == "$REPO_ROOT/dist/claude/CLAUDE.md" ]] || fail "project Claude adapter source is incorrect"
[[ "$(readlink "$project_dir/GEMINI.md")" == "$REPO_ROOT/dist/gemini/GEMINI.md" ]] || fail "project Gemini adapter source is incorrect"
"$REPO_ROOT/tooling/scripts/uninstall.sh" --project "$project_dir" >/dev/null
[[ ! -e "$project_dir/.claude/skills/repo-activity-review" && ! -L "$project_dir/.claude/skills/repo-activity-review" ]] || fail "project activity skill link was not removed"
[[ ! -e "$project_dir/.agents/skills/repo-activity-review" ]] || fail "activity shared discovery survived project removal"

# Install from the original checkout again so the reinstall below repairs
# existing links even when an earlier step removed them.
"$REPO_ROOT/tooling/scripts/install.sh" --project "$project_dir" >/dev/null
"$moved_repo/tooling/scripts/install.sh" --project "$project_dir" >/dev/null
assert_link "$project_dir/.agents/skills/fsd-refactor"
[[ "$(readlink "$project_dir/.claude/skills/fsd-refactor")" == "$moved_repo/agents/skills/owned/fsd-refactor" ]] || fail "project reinstall did not repair the FSD source"
"$moved_repo/tooling/scripts/uninstall.sh" --project "$project_dir" >/dev/null
[[ ! -e "$project_dir/.claude/skills/fsd-refactor" && ! -L "$project_dir/.claude/skills/fsd-refactor" ]] || fail "project FSD link was not removed"

echo 'scenario: a project skill backup stays outside discovery and follows a project move'
skill_project="$TEST_ROOT/skill-project"
mkdir -p "$skill_project/.claude/skills/usage-guide"
printf 'local skill\n' > "$skill_project/.claude/skills/usage-guide/SKILL.md"
"$REPO_ROOT/tooling/scripts/install.sh" --project "$skill_project" --force > /dev/null
grep -Fq $'\t.claude/.dotagents-skill-backup.usage-guide.' "$skill_project/.dotagents-install.tsv" || fail 'project skill backup is not portable'
mv "$skill_project" "$skill_project-moved"
"$REPO_ROOT/tooling/scripts/uninstall.sh" --project "$skill_project-moved" > /dev/null
grep -Fxq 'local skill' "$skill_project-moved/.claude/skills/usage-guide/SKILL.md" || fail 'moved project lost its original skill'

echo "scenario 8: parent path hazards fail before making partial changes"
unsafe_global="$TEST_ROOT/unsafe-global"
unsafe_global_state="$TEST_ROOT/unsafe-global-state"
mkdir -p "$unsafe_global/.claude"
printf '%s\n' 'not a directory' > "$unsafe_global/.claude/skills"
if DOTAGENTS_HOME="$unsafe_global" XDG_STATE_HOME="$unsafe_global_state" "$REPO_ROOT/tooling/scripts/install.sh" --global >/dev/null 2>&1; then
  fail "global install should reject a non-directory parent"
fi
[[ ! -e "$unsafe_global/.agents" ]] || fail "global parent validation left partial links"
[[ ! -e "$unsafe_global/.claude/CLAUDE.md" ]] || fail "global parent validation left a partial adapter"

unsafe_project="$TEST_ROOT/unsafe-claude"
outside_parent="$TEST_ROOT/outside-claude"
mkdir -p "$unsafe_project" "$outside_parent"
ln -s "$outside_parent" "$unsafe_project/.claude"
if "$REPO_ROOT/tooling/scripts/install.sh" --project "$unsafe_project" >/dev/null 2>&1; then
  fail "project install should reject a symlinked .claude parent"
fi
[[ ! -e "$unsafe_project/.agents" ]] || fail "unsafe project install made partial changes"
[[ ! -e "$outside_parent/skills/product-development-workflow" ]] || fail "project install escaped through .claude"

echo "scenario 9: previous global installations can be safely removed"
aliased_home="$TEST_ROOT/aliased-home"
aliased_state="$TEST_ROOT/aliased-state"
aliased_manifest="$aliased_state/dotagents/install.tsv"
mkdir -p "$aliased_home/.claude" "$aliased_state/dotagents" "$aliased_home/.agents.backup"
ln -s "$moved_repo/agents" "$aliased_home/.agents"
ln -s ../.agents/skills "$aliased_home/.claude/skills"
printf '%s\t%s\t%s\n' "$aliased_home/.agents" "$moved_repo/agents" "$aliased_home/.agents.backup" > "$aliased_manifest"
skill="$aliased_home/.claude/skills/fsd-refactor"
source_skill="$moved_repo/agents/skills/owned/fsd-refactor"
printf '%s\t%s\t-\n' "$skill" "$source_skill" >> "$aliased_manifest"
aliased_uninstall() {
  DOTAGENTS_HOME="$aliased_home" XDG_STATE_HOME="$aliased_state" "$moved_repo/tooling/scripts/uninstall.sh" --global "$@"
}
! aliased_uninstall --dry-run >/dev/null 2>&1 || fail 'uninstall preview accepted a parent through .agents'
! aliased_uninstall >/dev/null 2>&1 || fail 'uninstall accepted a parent through .agents'
assert_link "$aliased_home/.agents"
[[ -L "$moved_repo/agents/skills/fsd-refactor" ]] || fail 'uninstall traversed the source link'
unlink "$aliased_home/.claude/skills"
mkdir "$aliased_home/.claude/skills"
ln -s "$source_skill" "$skill"
aliased_uninstall >/dev/null
[[ -d "$aliased_home/.agents" && ! -L "$aliased_home/.agents" ]] || fail 'uninstall did not restore the original .agents directory'
[[ ! -L "$skill" && ! -f "$aliased_manifest" ]] || fail 'previous installation was only partially removed'

echo "scenario 10: a global install into the real home runs only from main in the primary checkout"
guard_repo="$TEST_ROOT/guard-repo"
guard_home="$TEST_ROOT/guard-home"
mkdir -p "$guard_repo" "$guard_home"
cp -R "$REPO_ROOT"/. "$guard_repo"
rm -rf "$guard_repo/.git"
guard_repo="$(cd "$guard_repo" && pwd -P)"
git -C "$guard_repo" init -q
git -C "$guard_repo" symbolic-ref HEAD refs/heads/feature
guard_install() { env -u DOTAGENTS_HOME HOME="$guard_home" XDG_STATE_HOME="$guard_home/state" "$1/tooling/scripts/install.sh" --global; }
if guard_install "$guard_repo" >/dev/null 2>&1; then
  fail "global install ran from a branch other than main"
fi
[[ ! -e "$guard_home/.agents" ]] || fail "refused global install still created links"
guard_output="$(env -u DOTAGENTS_HOME HOME="$guard_home" XDG_STATE_HOME="$guard_home/state" "$guard_repo/tooling/scripts/install.sh" --dry-run --global)"
grep -q 'a real run would refuse' <<< "$guard_output" || fail "dry run did not warn about the branch"
git -C "$guard_repo" symbolic-ref HEAD refs/heads/main
git -C "$guard_repo" -c user.name=t -c user.email=t@example.com -c core.hooksPath=/dev/null add -A
git -C "$guard_repo" -c user.name=t -c user.email=t@example.com -c core.hooksPath=/dev/null commit -q -m 'chore: seed guard repository'
git -C "$guard_repo" worktree add -q --detach "$TEST_ROOT/guard-worktree"
if guard_output="$(guard_install "$TEST_ROOT/guard-worktree" 2>&1)"; then
  fail "global install ran from a linked worktree"
fi
grep -q 'linked worktree' <<< "$guard_output" || fail "worktree refusal did not name the cause"
[[ ! -e "$guard_home/.agents" ]] || fail "worktree install created links"
guard_install "$guard_repo" >/dev/null || fail "global install from main was refused"
assert_link "$guard_home/.agents/rules"

echo "scenario 11: entries dropped from the install list are removed on reinstall"
retired_home="$TEST_ROOT/retired-home"
retired_state="$TEST_ROOT/retired-state"
mkdir -p "$retired_home/.local/bin" "$retired_home/.config"
DOTAGENTS_HOME="$retired_home" XDG_STATE_HOME="$retired_state" "$REPO_ROOT/tooling/scripts/install.sh" --global >/dev/null
retired_manifest="$retired_state/dotagents/install.tsv"
ln -s "$REPO_ROOT/tooling/scripts/doctor.sh" "$retired_home/.local/bin/dotagents-retired"
printf '%s\t%s\t%s\n' "$retired_home/.local/bin/dotagents-retired" "$REPO_ROOT/tooling/scripts/doctor.sh" '-' >> "$retired_manifest"
printf '%s\n' 'original config' > "$retired_home/.config/tool.backup"
ln -s "$REPO_ROOT/README.md" "$retired_home/.config/tool"
printf '%s\t%s\t%s\n' "$retired_home/.config/tool" "$REPO_ROOT/README.md" "$retired_home/.config/tool.backup" >> "$retired_manifest"
DOTAGENTS_HOME="$retired_home" XDG_STATE_HOME="$retired_state" "$REPO_ROOT/tooling/scripts/install.sh" --global >/dev/null
[[ ! -e "$retired_home/.local/bin/dotagents-retired" && ! -L "$retired_home/.local/bin/dotagents-retired" ]] || fail "retired link was not removed"
grep -q 'original config' "$retired_home/.config/tool" || fail "retired entry backup was not restored"
! grep -Fq 'dotagents-retired' "$retired_manifest" || fail "retired entry stayed in the manifest"
assert_link "$retired_home/.agents/rules"

failure_bin="$TEST_ROOT/failure-bin"
mkdir -p "$failure_bin"
export INSTALL_TEST_REAL_LN="$(command -v ln)"
export INSTALL_TEST_REAL_MV="$(command -v mv)"
export INSTALL_TEST_REAL_UNLINK="$(command -v unlink)"
cat > "$failure_bin/ln" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [[ "${INSTALL_TEST_FAIL_TARGET:-}" == "${@: -1}" ]]; then
  if [[ "${INSTALL_TEST_SIGNAL:-error}" != "error" ]]; then
    "$INSTALL_TEST_REAL_LN" "$@"
    kill -s "$INSTALL_TEST_SIGNAL" "$PPID"
    exit 0
  fi
  exit 73
fi
exec "$INSTALL_TEST_REAL_LN" "$@"
EOF
cat > "$failure_bin/mv" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
if [[ "${@: -2:1}" == "${INSTALL_TEST_FAIL_RESTORE:-}" ]]; then exit 73; fi
if [[ "$1" == *.transaction.*/install.tsv && "${INSTALL_TEST_FAIL_MANIFEST:-}" == "$2" ]]; then
  if [[ "${INSTALL_TEST_SIGNAL:-error}" != "error" ]]; then
    "$INSTALL_TEST_REAL_MV" "$@"
    kill -s "$INSTALL_TEST_SIGNAL" "$PPID"
    exit 0
  fi
  exit 73
fi
exec "$INSTALL_TEST_REAL_MV" "$@"
EOF
cat > "$failure_bin/unlink" <<'EOF'
#!/usr/bin/env bash
if [[ "$1" == "${INSTALL_TEST_FAIL_UNLINK:-}" ]]; then exit 73; fi
if [[ "$1" == "${INSTALL_TEST_INTERRUPT_UNLINK:-}" ]]; then
  "$INSTALL_TEST_REAL_UNLINK" "$@" || exit 74
  kill -s "$INSTALL_TEST_SIGNAL" "$PPID"
  exit 0
fi
exec "$INSTALL_TEST_REAL_UNLINK" "$@"
EOF
cat > "$failure_bin/date" <<'EOF'
#!/usr/bin/env bash
printf '%s\n' '20000101000000'
EOF
chmod +x "$failure_bin/ln" "$failure_bin/mv" "$failure_bin/date" "$failure_bin/unlink"

echo "scenario: retry restores the backup of a legacy link after a move fails"
retry_home="$TEST_ROOT/uninstall-retry"
retry_state="$TEST_ROOT/uninstall-state"
retry_manifest="$retry_state/dotagents/install.tsv"
mkdir -p "$retry_home/.claude" "$retry_state/dotagents"
for link in first second third; do
  target="$retry_home/.claude/$link"
  ln -s "$REPO_ROOT/README.md" "$target"
  printf 'original %s\n' "$link" > "$target.backup"
  printf '%s\t%s\t%s\n' "$target" "$REPO_ROOT/README.md" "$target.backup" >> "$retry_manifest"
done
retry_remove() {
  DOTAGENTS_HOME="$retry_home" XDG_STATE_HOME="$retry_state" "$REPO_ROOT/tooling/scripts/uninstall.sh" --global
}
DOTAGENTS_HOME="$retry_home" XDG_STATE_HOME="$retry_state" "$REPO_ROOT/tooling/scripts/uninstall.sh" --global --dry-run > "$TEST_ROOT/preview"
grep -Fxq "Would remove managed link: $retry_home/.claude/first" "$TEST_ROOT/preview" || fail 'removal preview missed an owned link'
grep -Fxq "Would restore backup: $retry_home/.claude/first.backup -> $retry_home/.claude/first" "$TEST_ROOT/preview" || fail 'removal preview missed a backup'
assert_link "$retry_home/.claude/first"
if PATH="$failure_bin:$PATH" INSTALL_TEST_FAIL_RESTORE="$retry_home/.claude/second.backup" retry_remove >/dev/null 2>&1; then
  fail 'failed backup restore reported success'
fi
[[ "$(cat "$retry_home/.claude/first")" == 'original first' && ! -e "$retry_home/.claude/first.backup" ]] || fail 'first backup was not restored'
! grep -Fq "$retry_home/.claude/first" "$retry_manifest" || fail 'completed removal remained in the ledger'
assert_link "$retry_home/.claude/second"
assert_link "$retry_home/.claude/third"
[[ "$(wc -l < "$retry_manifest")" -eq 2 ]] || fail 'retry lost the remaining rows'
if PATH="$failure_bin:$PATH" INSTALL_TEST_FAIL_UNLINK="$retry_manifest" retry_remove >/dev/null 2>&1; then
  fail 'failed final legacy ledger cleanup reported success'
fi
[[ -f "$retry_manifest" && ! -s "$retry_manifest" ]] || fail 'completed legacy rows survived final cleanup failure'
retry_remove >/dev/null
for link in second third; do
  [[ "$(cat "$retry_home/.claude/$link")" == "original $link" && ! -e "$retry_home/.claude/$link.backup" ]] || fail "retry left an unrestored backup: $link"
done
[[ ! -e "$retry_manifest" ]] || fail 'retry left the completed ledger'

echo 'scenario: retry restores a backup even when recreating the owned link also failed'
for layout in legacy managed project; do
  restore_home="$TEST_ROOT/restore-$layout"
  mkdir -p "$restore_home/.claude"
  restore_env=(env DOTAGENTS_HOME="$restore_home" XDG_STATE_HOME="$restore_home/state")
  options=(--global)
  ledger="$restore_home/state/dotagents/install.tsv"
  target="$restore_home/.claude/CLAUDE.md"
  if [[ "$layout" == project ]]; then
    options=(--project "$restore_home")
    ledger="$restore_home/.dotagents-install.tsv"
    target="$restore_home/AGENTS.md"
  fi
  if [[ "$layout" == legacy ]]; then
    mkdir -p "${ledger%/*}"
    ln -s "$REPO_ROOT/README.md" "$target"
    printf 'original\n' > "$target.backup"
    printf '%s\t%s\t%s\n' "$target" "$REPO_ROOT/README.md" "$target.backup" > "$ledger"
  else
    printf 'original\n' > "$target"
    "${restore_env[@]}" "$REPO_ROOT/tooling/scripts/install.sh" "${options[@]}" --force > /dev/null
  fi
  source_link="$(readlink "$target")"
  backup="$(awk -F '\t' '$3 != "-" && NF == 3 {print $3}' "$ledger")"
  if [[ "$layout" == project ]]; then backup="$restore_home/$backup"; fi
  retry=("${restore_env[@]}" "$REPO_ROOT/tooling/scripts/uninstall.sh" "${options[@]}")
  if PATH="$failure_bin:$PATH" INSTALL_TEST_FAIL_RESTORE="$backup" INSTALL_TEST_FAIL_TARGET="$target" \
      "${retry[@]}" > "$TEST_ROOT/failed" 2>&1; then
    fail "$layout accepted a failed restore"
  fi
  [[ ! -e "$target" && ! -L "$target" && -f "$backup" ]] || fail "$layout did not exercise both failures"
  "${retry[@]}" --dry-run > "$TEST_ROOT/preview"
  grep -Fxq "Would restore backup: $backup -> $target" "$TEST_ROOT/preview" || fail "$layout preview lost pending restore"
  ! "${restore_env[@]}" "$REPO_ROOT/tooling/scripts/install.sh" "${options[@]}" --force > "$TEST_ROOT/failed" 2>&1 || fail "$layout installed over pending restore"
  grep -Fq 'backup restoration pending' "$TEST_ROOT/failed" || fail "$layout did not explain pending removal"
  # A newly arrived entry is never ours, even if it is an identical link.
  ln -s "$source_link" "$target"
  ! "${retry[@]}" > "$TEST_ROOT/failed" 2>&1 || fail "$layout ignored a newly occupied path"
  [[ -L "$target" && -f "$backup" ]] || fail "$layout overwrote a replacement"
  unlink "$target"
  "${retry[@]}" > /dev/null
  [[ ! -L "$target" && "$(cat "$target")" == original && ! -e "$backup" && ! -e "$ledger" ]] || fail "$layout retry did not finish"
done

echo "scenario: interrupted removal finishes the current backup and records only untouched rows"
for signal in HUP INT TERM; do
  project="$TEST_ROOT/stop-removal-$signal"
  ledger="$project/.dotagents-install.tsv"
  mkdir "$project"
  printf '%s\n' 'original project rules' > "$project/AGENTS.md"
  "$REPO_ROOT/tooling/scripts/install.sh" --project "$project" --force >/dev/null
  awk -F '\t' 'found {print} $1 == "AGENTS.md" {found=1}' "$ledger" > "$TEST_ROOT/pending"
  status=0
  PATH="$failure_bin:$PATH" INSTALL_TEST_INTERRUPT_UNLINK="$project/AGENTS.md" INSTALL_TEST_SIGNAL="$signal" \
    "$REPO_ROOT/tooling/scripts/uninstall.sh" --project "$project" > "$TEST_ROOT/interrupted" 2>&1 || status=$?
  [[ "$status" -eq $((128 + $(kill -l "$signal"))) ]] || fail "$signal returned status $status"
  [[ ! -L "$project/AGENTS.md" && "$(cat "$project/AGENTS.md")" == 'original project rules' ]] || fail "$signal skipped backup restoration"
  assert_link "$project/CLAUDE.md"
  cmp -s "$ledger" "$TEST_ROOT/pending" || fail "$signal left incorrect rows for retry"
  [[ ! -e "$ledger.lock" ]] || fail "$signal left a lock after removal"
  ! compgen -G "$ledger.remaining.*" >/dev/null || fail "$signal left a temporary ledger"
  "$REPO_ROOT/tooling/scripts/uninstall.sh" --project "$project" >/dev/null
  [[ ! -e "$ledger" && -z "$(find "$project" -type l)" && "$(cat "$project/AGENTS.md")" == 'original project rules' ]] || fail "$signal retry did not finish safely"
done

echo "scenario: project removal can retry a failed final ledger cleanup"
cleanup_project="$TEST_ROOT/project-cleanup-retry"
mkdir "$cleanup_project"
printf '%s\n' 'original project rules' > "$cleanup_project/AGENTS.md"
"$REPO_ROOT/tooling/scripts/install.sh" --project "$cleanup_project" --force >/dev/null
cleanup_manifest="$cleanup_project/.dotagents-install.tsv"
if PATH="$failure_bin:$PATH" INSTALL_TEST_FAIL_UNLINK="$cleanup_manifest" \
  "$REPO_ROOT/tooling/scripts/uninstall.sh" --project "$cleanup_project" >/dev/null 2>&1; then
  fail 'failed final project ledger cleanup reported success'
fi
[[ -f "$cleanup_manifest" && ! -s "$cleanup_manifest" ]] || fail 'completed project rows survived final cleanup failure'
"$REPO_ROOT/tooling/scripts/uninstall.sh" --project "$cleanup_project" >/dev/null
[[ ! -e "$cleanup_manifest" && "$(cat "$cleanup_project/AGENTS.md")" == 'original project rules' ]] || fail 'project cleanup retry did not preserve the restored file'

echo "scenario 12: failed or interrupted forced installs restore originals before retry"
for interruption in error TERM INT HUP; do
  failed_project="$TEST_ROOT/failed-project-$interruption"
  mkdir -p "$failed_project"
  printf '%s\n' 'original project rules' > "$failed_project/AGENTS.md"
  ln -s "$TEST_ROOT/missing-original" "$failed_project/CLAUDE.md"
  if PATH="$failure_bin:$PATH" INSTALL_TEST_FAIL_TARGET="$failed_project/CLAUDE.md" INSTALL_TEST_SIGNAL="$interruption" \
    "$REPO_ROOT/tooling/scripts/install.sh" --project "$failed_project" --force >/dev/null 2>&1; then
    fail "injected $interruption should stop the install"
  fi
  [[ ! -L "$failed_project/AGENTS.md" ]] || fail "$interruption left the new AGENTS link"
  grep -q 'original project rules' "$failed_project/AGENTS.md" || fail "$interruption lost the original AGENTS file"
  [[ "$(readlink "$failed_project/CLAUDE.md")" == "$TEST_ROOT/missing-original" ]] || fail "$interruption lost the original dangling link"
  [[ ! -e "$failed_project/.agents" && ! -L "$failed_project/.agents" ]] || fail "$interruption left a partial install"
  [[ ! -e "$failed_project/.dotagents-install.tsv" ]] || fail "$interruption committed a partial manifest"
  ! compgen -G "$failed_project/*.dotagents-backup.*" >/dev/null || fail "$interruption left orphaned backups"
  ! compgen -G "$failed_project/.dotagents-install.tsv.transaction.*" >/dev/null || fail "$interruption left transaction files"
  "$REPO_ROOT/tooling/scripts/install.sh" --project "$failed_project" --force >/dev/null
  "$REPO_ROOT/tooling/scripts/uninstall.sh" --project "$failed_project" >/dev/null
  grep -q 'original project rules' "$failed_project/AGENTS.md" || fail "$interruption retry lost the original backup record"
  [[ "$(readlink "$failed_project/CLAUDE.md")" == "$TEST_ROOT/missing-original" ]] || fail "$interruption retry did not restore the dangling backup on uninstall"
done

echo "scenario 13: a failed upgrade preserves managed links, the manifest, and existing backups"
upgrade_project="$TEST_ROOT/failed-upgrade"
mkdir -p "$upgrade_project"
printf '%s\n' 'rules before the first install' > "$upgrade_project/AGENTS.md"
"$REPO_ROOT/tooling/scripts/install.sh" --project "$upgrade_project" --force >/dev/null
cp "$upgrade_project/.dotagents-install.tsv" "$TEST_ROOT/upgrade-manifest"
upgrade_backup="$upgrade_project/$(awk -F '\t' '$1 == "AGENTS.md" { print $3 }' "$TEST_ROOT/upgrade-manifest")"
if PATH="$failure_bin:$PATH" INSTALL_TEST_FAIL_TARGET="$upgrade_project/CLAUDE.md" \
  "$moved_repo/tooling/scripts/install.sh" --project "$upgrade_project" >/dev/null 2>&1; then
  fail "injected upgrade failure should stop the install"
fi
cmp -s "$upgrade_project/.dotagents-install.tsv" "$TEST_ROOT/upgrade-manifest" || fail "failed upgrade changed the previous manifest"
while IFS=$'\t' read -r target source _; do
  [[ "$(readlink "$upgrade_project/$target")" == "$source" ]] || fail "failed upgrade did not restore managed link: $target"
done < "$TEST_ROOT/upgrade-manifest"
grep -q 'rules before the first install' "$upgrade_backup" || fail "failed upgrade changed an existing backup"
! compgen -G "$upgrade_project/.dotagents-install.tsv.transaction.*" >/dev/null || fail "failed upgrade left transaction files"
"$moved_repo/tooling/scripts/install.sh" --project "$upgrade_project" >/dev/null
"$moved_repo/tooling/scripts/uninstall.sh" --project "$upgrade_project" >/dev/null
grep -q 'rules before the first install' "$upgrade_project/AGENTS.md" || fail "upgrade retry lost the original backup record"

echo "scenario 14: manifest commit failure reverses retired-link removals and backup restores"
retired_project="$TEST_ROOT/failed-retirement"
mkdir -p "$retired_project"
"$REPO_ROOT/tooling/scripts/install.sh" --project "$retired_project" >/dev/null
retired_target="$retired_project/retired-config"
retired_backup="$retired_project/retired-config.backup"
ln -s "$REPO_ROOT/README.md" "$retired_target"
printf '%s\n' 'original retired config' > "$retired_backup"
printf '%s\t%s\t%s\n' "$retired_target" "$REPO_ROOT/README.md" "$retired_backup" >> "$retired_project/.dotagents-install.tsv"
cp "$retired_project/.dotagents-install.tsv" "$TEST_ROOT/retirement-manifest"
for interruption in error TERM; do
  if PATH="$failure_bin:$PATH" INSTALL_TEST_FAIL_MANIFEST="$retired_project/.dotagents-install.tsv" INSTALL_TEST_SIGNAL="$interruption" \
    "$REPO_ROOT/tooling/scripts/install.sh" --project "$retired_project" >/dev/null 2>&1; then
    fail "injected manifest $interruption should stop the install"
  fi
  cmp -s "$retired_project/.dotagents-install.tsv" "$TEST_ROOT/retirement-manifest" || fail "failed retirement changed the previous manifest"
  [[ "$(readlink "$retired_target")" == "$REPO_ROOT/README.md" ]] || fail "failed retirement did not restore the retired link"
  grep -q 'original retired config' "$retired_backup" || fail "failed retirement did not put the restored backup back"
  ! compgen -G "$retired_project/.dotagents-install.tsv.transaction.*" >/dev/null || fail "failed retirement left transaction files"
done
"$REPO_ROOT/tooling/scripts/install.sh" --project "$retired_project" >/dev/null
grep -q 'original retired config' "$retired_target" || fail "retirement retry did not restore the backup"

echo "scenario 15: rollback preserves an existing backup with the same timestamp"
collision_project="$TEST_ROOT/backup-collision"
mkdir -p "$collision_project"
printf '%s\n' 'current project rules' > "$collision_project/AGENTS.md"
collision_backup="$collision_project/AGENTS.md.dotagents-backup.20000101000000"
printf '%s\n' 'older project rules' > "$collision_backup"
if PATH="$failure_bin:$PATH" INSTALL_TEST_FAIL_TARGET="$collision_project/CLAUDE.md" \
  "$REPO_ROOT/tooling/scripts/install.sh" --project "$collision_project" --force >/dev/null 2>&1; then
  fail "injected failure with a backup collision should stop the install"
fi
grep -q 'current project rules' "$collision_project/AGENTS.md" || fail "backup collision lost the current original"
grep -q 'older project rules' "$collision_backup" || fail "backup collision overwrote an older backup"
[[ ! -e "$collision_backup.1" ]] || fail "backup collision left an orphaned backup"

echo 'scenario: unrecorded internal links require a backup and survive project moves'
for format in relative absolute; do
  old_project="$TEST_ROOT/project-$format"
  new_project="$TEST_ROOT/moved-$format"
  original="$REPO_ROOT/agents/templates/nextjs/AGENTS.md"
  mkdir "$old_project"
  ln -s "$original" "$old_project/AGENTS.md"
  "$REPO_ROOT/tooling/scripts/install.sh" --project "$old_project" --dry-run > "$TEST_ROOT/preview"
  grep -Fxq "Conflict (installation would stop): $old_project/AGENTS.md" "$TEST_ROOT/preview" || fail 'preview did not identify the conflicting link'
  "$REPO_ROOT/tooling/scripts/install.sh" --project "$old_project" --dry-run --force > "$TEST_ROOT/preview"
  grep -Fxq "Would back up and replace: $old_project/AGENTS.md" "$TEST_ROOT/preview" || fail 'force preview did not name the backup target'
  ! "$REPO_ROOT/tooling/scripts/install.sh" --project "$old_project" >/dev/null 2>&1 || fail 'unrecorded user link was adopted'
  [[ "$(readlink "$old_project/AGENTS.md")" == "$original" ]] || fail 'conflict changed user instructions'
  "$REPO_ROOT/tooling/scripts/install.sh" --project "$old_project" --force >/dev/null
  if [[ "$format" == absolute ]]; then
    ledger="$old_project/.dotagents-install.tsv"
    awk -F '\t' -v root="$old_project/" 'BEGIN { OFS="\t" } { $1=root $1; if ($3 != "-") $3=root $3; print }' "$ledger" > "$ledger.old"
    mv "$ledger.old" "$ledger"
  fi
  mv "$old_project" "$new_project"
  # Direct cleanup of an old moved ledger and reinstallation from a new-style
  # ledger must both use the destination project for target and backup names.
  if [[ "$format" == relative ]]; then
    "$REPO_ROOT/tooling/scripts/install.sh" --project "$new_project" >/dev/null
  fi
  "$REPO_ROOT/tooling/scripts/uninstall.sh" --project "$new_project" >/dev/null
  [[ "$(readlink "$new_project/AGENTS.md")" == "$original" && ! -e "$new_project/.dotagents-install.tsv" ]] || fail 'moved project did not restore user instructions'
done

echo 'scenario: damaged source is rejected before replacing working instructions'
mv "$moved_repo/dist/codex/AGENTS.md" "$TEST_ROOT/missing-host-entry"
! "$moved_repo/tooling/scripts/install.sh" --project "$new_project" --force > "$TEST_ROOT/source-error" 2>&1 || fail 'install accepted missing host file'
grep -Fq "$moved_repo/dist/codex/AGENTS.md" "$TEST_ROOT/source-error" || fail 'missing host file not named'
[[ "$(readlink "$new_project/AGENTS.md")" == "$original" && ! -e "$new_project/.agents" ]] || fail 'damaged source changed project'
mv "$TEST_ROOT/missing-host-entry" "$moved_repo/dist/codex/AGENTS.md"

echo 'scenario: retired user replacements retain their backup record until resolved'
retired_target="$retired_project/previous-setting"
retired_backup="$retired_project/previous-setting.backup"
printf '%s\n' 'new local setting' > "$retired_target"
printf '%s\n' 'original setting' > "$retired_backup"
printf 'previous-setting\t%s\tprevious-setting.backup\n' "$REPO_ROOT/README.md" >> "$retired_project/.dotagents-install.tsv"
"$REPO_ROOT/tooling/scripts/install.sh" --project "$retired_project" >/dev/null
grep -Fq 'previous-setting.backup' "$retired_project/.dotagents-install.tsv" || fail 'retirement orphaned the backup record'
grep -q 'new local setting' "$retired_target" || fail 'retirement changed the user replacement'
mv "$retired_target" "$TEST_ROOT/user-setting"
ln -s "$REPO_ROOT/README.md" "$retired_target"
"$REPO_ROOT/tooling/scripts/uninstall.sh" --project "$retired_project" >/dev/null
grep -q 'original setting' "$retired_target" || fail 'remaining backup could not be restored'

echo "All install scenarios passed."
