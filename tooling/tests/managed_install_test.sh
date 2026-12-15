#!/usr/bin/env bash
set -euo pipefail
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd -P)"
TEST_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/dotagents-managed-test.XXXXXX")"
TEST_ROOT="$(cd "$TEST_ROOT" && pwd -P)"
trap 'rm -r "$TEST_ROOT"' EXIT
fail() { echo "test failed: $*" >&2; exit 1; }
source_repo="$TEST_ROOT/source"
mkdir "$source_repo"
cp -R "$REPO_ROOT/agents" "$REPO_ROOT/dist" "$REPO_ROOT/tooling" "$source_repo/"
use_home() {
  home_dir="$TEST_ROOT/$1"
  state_dir="$TEST_ROOT/$1-state"
  manifest="$state_dir/dotagents/install.tsv"
  metadata="${manifest}.meta.tsv"
  mkdir -p "$home_dir" "$state_dir"
}
install_managed() { DOTAGENTS_HOME="$home_dir" XDG_STATE_HOME="$state_dir" "$source_repo/tooling/scripts/install.sh" --global --layout managed "$@" > "$TEST_ROOT/output" 2>&1; }
remove() { DOTAGENTS_HOME="$home_dir" XDG_STATE_HOME="$state_dir" "$source_repo/tooling/scripts/uninstall.sh" --global "$@" > "$TEST_ROOT/output" 2>&1; }
doctor() { DOTAGENTS_HOME="$home_dir" XDG_STATE_HOME="$state_dir" "$REPO_ROOT/tooling/scripts/doctor.sh" > "$TEST_ROOT/output" 2>&1; }
snapshot() {
  find "$@" -type d -print | LC_ALL=C sort
  find "$@" -type l -exec sh -c 'for p do printf "%s -> %s\n" "$p" "$(readlink "$p")"; done' sh {} + | LC_ALL=C sort
  find "$@" -type f -exec cksum {} + | LC_ALL=C sort
}

echo 'scenario: managed install preserves a real shared namespace and seeds only absent user settings'
use_home fresh
mkdir -p "$home_dir/.agents/skills/foreign" "$home_dir/.claude/skills/foreign"
printf '%s\n' 'foreign shared skill' > "$home_dir/.agents/skills/foreign/SKILL.md"
printf '%s\n' 'foreign Claude skill' > "$home_dir/.claude/skills/foreign/SKILL.md"
printf '%s\n' 'foreign root content' > "$home_dir/.agents/foreign-note"
snapshot "$source_repo/agents" > "$TEST_ROOT/source-before"
snapshot "$home_dir" "$state_dir" > "$TEST_ROOT/dry-before"
install_managed --dry-run
snapshot "$home_dir" "$state_dir" > "$TEST_ROOT/dry-after"
cmp -s "$TEST_ROOT/dry-before" "$TEST_ROOT/dry-after" || fail 'managed dry-run mutated targets or state'
install_managed
[[ -d "$home_dir/.agents" && ! -L "$home_dir/.agents" && ! -L "$home_dir/.agents/skills" ]] || fail 'managed shared directories are symbolic links'
for path in rules hooks templates; do
  [[ "$(readlink "$home_dir/.agents/$path")" == "$source_repo/agents/$path" ]] || fail "missing compatible shared $path path"
done
[[ "$(readlink "$home_dir/.agents/skills/fsd-refactor")" == "$source_repo/agents/skills/owned/fsd-refactor" ]] || fail 'shared owned skill points to wrong source'
for config in .claude/settings.json .codex/hooks.json; do
  [[ -f "$home_dir/$config" && ! -L "$home_dir/$config" ]] || fail 'settings seed is not a regular file'
  jq -e 'keys == ["hooks"]' "$home_dir/$config" >/dev/null || fail 'seed imported unrelated host policy'
  ! grep -Fq "$home_dir/$config" "$manifest" || fail 'user-owned seed became an owned ledger target'
done
[[ "$(head -n 1 "$manifest")" == '# dotagents-layout=managed-v1' ]] || fail 'managed ledger marker is absent'
grep -Fqx $'layout\tmanaged' "$metadata" || fail 'layout is not explicitly recorded'
doctor || fail 'doctor rejected fresh managed layout'
mkdir "$home_dir/.agents/skills/added-by-tool"
printf '%s\n' 'added after installation' > "$home_dir/.agents/skills/added-by-tool/SKILL.md"
[[ ! -e "$source_repo/agents/skills/added-by-tool" ]] || fail 'another tool wrote through the shared namespace into source'
# Every declared fixed/skill link is checked, independently of enumeration.
while IFS=$'\t' read -r target source _; do
  [[ "$target" != '# dotagents-layout=managed-v1' ]] || continue
  unlink "$target"
  ! doctor || fail "doctor ignored missing managed link: $target"
  grep -Fq "$target" "$TEST_ROOT/output" || fail "doctor did not name managed target: $target"
  ln -s "$source" "$target"
done < "$manifest"
doctor || fail 'doctor rejected restored managed links'
printf '%s\n' '{"userPreference":true,"hooks":{"PreToolUse":[]}}' > "$home_dir/.claude/settings.json"
cp "$home_dir/.claude/settings.json" "$TEST_ROOT/user-settings"
install_managed --force
cmp -s "$TEST_ROOT/user-settings" "$home_dir/.claude/settings.json" || fail 'repeat install overwrote settings'
! doctor || fail 'doctor ignored missing user hook registration'
grep -Fq 'manually integrate the PreToolUse hook' "$TEST_ROOT/output" || fail 'manual hook repair is not actionable'
snapshot "$source_repo/agents" > "$TEST_ROOT/source-after"
cmp -s "$TEST_ROOT/source-before" "$TEST_ROOT/source-after" || fail 'managed writes changed tracked source'
remove
[[ ! -e "$manifest" && ! -e "$metadata" ]] || fail 'managed remove retained a completed ledger'
cmp -s "$TEST_ROOT/user-settings" "$home_dir/.claude/settings.json" || fail 'remove changed user settings'
[[ -f "$home_dir/.codex/hooks.json" ]] || fail 'remove deleted an adopted seed'
grep -q 'foreign shared skill' "$home_dir/.agents/skills/foreign/SKILL.md" || fail 'remove deleted foreign shared skill'
grep -q 'foreign Claude skill' "$home_dir/.claude/skills/foreign/SKILL.md" || fail 'remove deleted foreign Claude skill'
grep -q 'foreign root content' "$home_dir/.agents/foreign-note" || fail 'remove deleted foreign shared content'
grep -q 'added after installation' "$home_dir/.agents/skills/added-by-tool/SKILL.md" || fail 'remove deleted a skill added by another tool'
doctor || fail 'leftover user-owned directories imply an installation'
grep -q '^skip: host entry points' "$TEST_ROOT/output" || fail 'doctor inferred ownership from a shared directory'

echo 'scenario: overlapping writers cannot replace the installation ledger'
use_home overlap
mkdir -p "$home_dir/.claude" "$TEST_ROOT/overlap-bin"
printf 'original\n' > "$home_dir/.claude/CLAUDE.md"
cat > "$TEST_ROOT/overlap-bin/mv" <<'WRAPPER'
#!/usr/bin/env bash
set -euo pipefail
export PATH="$ORIGINAL_PATH"
if [[ "$2" == "$XDG_STATE_HOME/dotagents/install.tsv" && ! -e "$OTHER_OUTPUT" ]]; then
  # Run a competing writer after links have changed but before the ledger is
  # published. Restoring PATH prevents recursive interception of its own mv.
  if "$OTHER_SCRIPT" --global ${OTHER_OPTION:-} > "$OTHER_OUTPUT" 2>&1; then
    echo "competing writer succeeded" >&2
    exit 1
  fi
fi
exec mv "$@"
WRAPPER
chmod +x "$TEST_ROOT/overlap-bin/mv"
ORIGINAL_PATH="$PATH" PATH="$TEST_ROOT/overlap-bin:$PATH" OTHER_OUTPUT="$TEST_ROOT/other-remove" \
  OTHER_SCRIPT="$source_repo/tooling/scripts/uninstall.sh" install_managed --force
grep -Fq 'installation lock' "$TEST_ROOT/other-remove" || fail 'uninstall entered an active installation'
[[ ! -e "$manifest.lock" ]] || fail 'install retained its lock'
ORIGINAL_PATH="$PATH" PATH="$TEST_ROOT/overlap-bin:$PATH" OTHER_OUTPUT="$TEST_ROOT/other-install" \
  OTHER_SCRIPT="$source_repo/tooling/scripts/install.sh" OTHER_OPTION=--force remove
grep -Fq 'installation lock' "$TEST_ROOT/other-install" || fail 'install entered an active removal'
[[ ! -e "$manifest.lock" && ! -e "$manifest" && ! -e "$metadata" ]] || fail 'removal left records or a lock'
[[ "$(cat "$home_dir/.claude/CLAUDE.md")" == original && -z "$(find "$home_dir" -type l)" ]] || fail 'overlap lost the backup or orphaned links'

echo 'scenario: a hook registration must belong to one valid JSON document'
use_home invalid-settings
install_managed
config="$home_dir/.codex/hooks.json"
cp "$config" "$TEST_ROOT/good-seed"
{ printf '{}\n'; cat "$TEST_ROOT/good-seed"; } > "$config"
! doctor || fail 'two JSON documents passed registration checks'
jq '.hooks.PreToolUse |= {"0": .[0]}' "$TEST_ROOT/good-seed" > "$config"
! doctor || fail 'non-array PreToolUse passed registration checks'
cp "$TEST_ROOT/good-seed" "$config"
doctor || fail 'valid single settings document rejected'

echo 'scenario: added and retired skills manage only their individual shared and Claude links'
use_home dynamic
mkdir -p "$source_repo/agents/skills/owned/fixture-managed" "$home_dir/.agents/skills/fixture-managed" "$home_dir/.claude/skills"
printf '%s\n' '---' 'name: fixture-managed' 'description: Managed fixture skill.' '---' > "$source_repo/agents/skills/owned/fixture-managed/SKILL.md"
cp "$source_repo/agents/registry/skills.toml" "$TEST_ROOT/dynamic-registry"
cat >> "$source_repo/agents/registry/skills.toml" <<'REGISTRY'

[[skills]]
id = "fixture-managed"
kind = "owned"
source = "agents/skills/owned/fixture-managed"
license = "MIT"
hosts = ["claude", "codex", "gemini"]
profiles = ["default", "full"]
workflows = []
optional = true
enabled_by_default = true
REGISTRY
ln -s owned/fixture-managed "$source_repo/agents/skills/fixture-managed"
printf '%s\n' 'original shared fixture' > "$home_dir/.agents/skills/fixture-managed/note"
printf '%s\n' 'original Claude fixture' > "$home_dir/.claude/skills/fixture-managed"
install_managed --force
for target in "$home_dir/.agents/skills/fixture-managed" "$home_dir/.claude/skills/fixture-managed"; do
  [[ "$(readlink "$target")" == "$source_repo/agents/skills/owned/fixture-managed" ]] || fail 'new managed skill source is wrong'
done
doctor || fail 'doctor rejected dynamically added managed skill'
unlink "$home_dir/.agents/skills/fixture-managed"
! doctor || fail 'doctor ignored new shared skill missing link'
grep -Fq 'missing: shared skill link (fixture-managed)' "$TEST_ROOT/output" || fail 'doctor did not identify new shared skill'
ln -s "$source_repo/agents/skills/owned/fixture-managed" "$home_dir/.agents/skills/fixture-managed"
rm -r "$source_repo/agents/skills/owned/fixture-managed"
unlink "$source_repo/agents/skills/fixture-managed"
mv "$TEST_ROOT/dynamic-registry" "$source_repo/agents/registry/skills.toml"
install_managed
grep -q 'original shared fixture' "$home_dir/.agents/skills/fixture-managed/note" || fail 'retired shared skill backup was lost'
grep -q 'original Claude fixture' "$home_dir/.claude/skills/fixture-managed" || fail 'retired Claude skill backup was lost'
! grep -q fixture-managed "$manifest" || fail 'retired managed skill stayed in ledger'
remove

echo 'scenario: existing settings, owned-name conflicts, and user replacements survive removal'
use_home conflicts
mkdir -p "$home_dir/.agents/skills/fsd-refactor" "$home_dir/.agents/rules" "$home_dir/.claude" "$home_dir/.codex"
printf '%s\n' 'foreign name collision' > "$home_dir/.agents/skills/fsd-refactor/note"
printf '%s\n' 'foreign rules' > "$home_dir/.agents/rules/note"
printf '%s\n' '{"userClaude":true}' > "$home_dir/.claude/settings.json"
printf '%s\n' '{"userCodex":true}' > "$home_dir/.codex/hooks.json"
snapshot "$home_dir" "$state_dir" > "$TEST_ROOT/before"
! install_managed || fail 'managed conflict was replaced without force'
snapshot "$home_dir" "$state_dir" > "$TEST_ROOT/after"
cmp -s "$TEST_ROOT/before" "$TEST_ROOT/after" || fail 'conflict refusal mutated files'
install_managed --force
jq -e '.userClaude == true' "$home_dir/.claude/settings.json" >/dev/null || fail '--force replaced user Claude config'
jq -e '.userCodex == true' "$home_dir/.codex/hooks.json" >/dev/null || fail '--force replaced user Codex config'
! doctor || fail 'missing user hook registrations passed'
[[ "$(grep -c '^missing: .*required commit hook registration' "$TEST_ROOT/output")" -eq 2 ]] || fail 'both required hook diagnostics are not present'
unlink "$home_dir/.agents/skills/usage-guide"
printf '%s\n' 'user replacement' > "$home_dir/.agents/skills/usage-guide"
remove
[[ "$(cat "$home_dir/.agents/skills/usage-guide")" == 'user replacement' ]] || fail 'remove deleted user replacement'
grep -q 'foreign name collision' "$home_dir/.agents/skills/fsd-refactor/note" || fail 'remove lost owned-name backup'
grep -q 'foreign rules' "$home_dir/.agents/rules/note" || fail 'remove lost fixed-entry backup'
[[ -f "$metadata" ]] || fail 'partial removal lost its managed layout metadata'
cp "$metadata" "$TEST_ROOT/partial-metadata"
rm "$metadata"
! doctor || fail 'partial managed ledger without metadata passed'
! remove || fail 'partial managed ledger lost its layout guard'
mv "$TEST_ROOT/partial-metadata" "$metadata"

echo 'scenario: unrecorded exact, alternate, and dangling links into the checkout are user-owned'
use_home unrecorded-links
mkdir -p "$home_dir/.agents/skills" "$home_dir/.claude/skills" "$home_dir/.gemini"
shared_skill="$home_dir/.agents/skills/fsd-refactor"
claude_skill="$home_dir/.claude/skills/fsd-refactor"
gemini_rules="$home_dir/.gemini/GEMINI.md"
expected_skill="$source_repo/agents/skills/owned/fsd-refactor"
alternate_skill="$source_repo/agents/skills/owned/usage-guide"
missing_rules="$source_repo/missing-rules"
ln -s "$alternate_skill" "$shared_skill"
ln -s "$expected_skill" "$claude_skill"
ln -s "$missing_rules" "$gemini_rules"
snapshot "$home_dir" "$state_dir" > "$TEST_ROOT/before"
install_managed --dry-run
grep -Fq '3 conflict(s) found' "$TEST_ROOT/output" || fail 'preview missed an unrecorded symlink conflict'
! install_managed || fail 'unrecorded links were adopted without force'
snapshot "$home_dir" "$state_dir" > "$TEST_ROOT/after"
cmp -s "$TEST_ROOT/before" "$TEST_ROOT/after" || fail 'conflict handling changed unrecorded links'
install_managed --force
[[ "$(readlink "$shared_skill")" == "$expected_skill" ]] || fail 'force did not install the owned shared skill'
[[ "$(readlink "$gemini_rules")" == "$source_repo/dist/gemini/GEMINI.md" ]] || fail 'force did not install the host rules'
for target in "$shared_skill" "$claude_skill" "$gemini_rules"; do
  backup="$(awk -F '\t' -v target="$target" '$1 == target { print $3 }' "$manifest")"
  [[ -L "$backup" ]] || fail "force did not record an original link backup: $target"
done
install_managed
remove
[[ "$(readlink "$shared_skill")" == "$alternate_skill" ]] || fail 'uninstall lost original alternate-source link'
[[ "$(readlink "$claude_skill")" == "$expected_skill" ]] || fail 'uninstall lost original exact-source link'
[[ "$(readlink "$gemini_rules")" == "$missing_rules" ]] || fail 'uninstall lost original dangling link'

echo 'scenario: host-only partial ledgers still require managed metadata'
use_home partial-host
install_managed
unlink "$home_dir/.claude/CLAUDE.md"
printf '%s\n' 'user host rules' > "$home_dir/.claude/CLAUDE.md"
remove
[[ "$(wc -l < "$manifest" | tr -d ' ')" -eq 2 ]] || fail 'expected only marker and modified host row after partial removal'
rm "$metadata"
! doctor || fail 'host-only managed ledger without metadata passed'
! remove || fail 'host-only managed ledger lost its layout guard'

echo 'scenario: legacy migration is explicit and cannot write through .agents even with force'
use_home legacy
mkdir -p "$(dirname "$manifest")"
ln -s "$source_repo/agents" "$home_dir/.agents"
printf '%s\t%s\t-\n' "$home_dir/.agents" "$source_repo/agents" > "$manifest"
mv "$manifest" "$TEST_ROOT/legacy-ledger"
ln -s "$TEST_ROOT/legacy-ledger" "$manifest"
! remove || fail 'uninstall followed a symbolic legacy ledger'
[[ -L "$home_dir/.agents" && -L "$manifest" ]] || fail 'a symbolic ledger changed the legacy install'
unlink "$manifest"
mv "$TEST_ROOT/legacy-ledger" "$manifest"
! doctor || fail 'doctor accepted the retired layout'
grep -Fq 'uninstall.sh --dry-run --global' "$TEST_ROOT/output" || fail 'missing migration guidance'
snapshot "$source_repo/agents" "$home_dir" "$state_dir" > "$TEST_ROOT/before"
! install_managed --force || fail 'managed install traversed a legacy .agents link'
snapshot "$source_repo/agents" "$home_dir" "$state_dir" > "$TEST_ROOT/after"
cmp -s "$TEST_ROOT/before" "$TEST_ROOT/after" || fail 'legacy refusal wrote through source or changed the install'
remove
install_managed
doctor || fail 'explicit uninstall/reinstall migration failed'
! DOTAGENTS_HOME="$home_dir" XDG_STATE_HOME="$state_dir" "$source_repo/tooling/scripts/install.sh" --global --layout legacy --force > "$TEST_ROOT/output" 2>&1 || fail 'retired layout was accepted'
remove
# Even a foreign directory with a source-looking rule is not managed ownership.
mkdir -p "$home_dir/.agents/rules"
printf '%s\n' 'unrelated rule' > "$home_dir/.agents/rules/git.md"
doctor || fail 'foreign shared directory was treated as managed installation'
grep -q '^skip: host entry points' "$TEST_ROOT/output" || fail 'foreign source-looking directory was inferred as installed'

echo 'scenario: legacy removal lets go of targets the user changed so the migration can finish'
use_home legacy-changed
mkdir -p "$(dirname "$manifest")" "$home_dir/.claude" "$home_dir/.codex" "$home_dir/.gemini"
kept_backup="$home_dir/.claude/CLAUDE.md.dotagents-backup.20260101000000"
ln -s "$source_repo/dist/gemini/GEMINI.md" "$home_dir/.gemini/GEMINI.md"
printf '%s\n' 'original gemini rules' > "$home_dir/.gemini/GEMINI.md.backup"
printf '%s\n' 'user rules written after install' > "$home_dir/.claude/CLAUDE.md"
printf '%s\n' 'original claude rules' > "$kept_backup"
{
  printf '%s\t%s\t%s\n' "$home_dir/.gemini/GEMINI.md" "$source_repo/dist/gemini/GEMINI.md" "$home_dir/.gemini/GEMINI.md.backup"
  printf '%s\t%s\t%s\n' "$home_dir/.claude/CLAUDE.md" "$source_repo/dist/claude/CLAUDE.md" "$kept_backup"
  printf '%s\t%s\t-\n' "$home_dir/.codex/AGENTS.md" "$source_repo/dist/codex/AGENTS.md"
} > "$manifest"
! install_managed || fail 'managed install ignored a previous installation'
grep -Fq 'previous installation found' "$TEST_ROOT/output" || fail 'the previous installation was not named'
remove || fail 'legacy removal failed over changed targets'
grep -Fxq "Released modified or missing target: $home_dir/.claude/CLAUDE.md" "$TEST_ROOT/output" || fail 'a replaced legacy target was not reported'
grep -Fxq "Its earlier backup remains at: $kept_backup" "$TEST_ROOT/output" || fail 'the backup of a replaced legacy target was not reported'
grep -Fxq "Released modified or missing target: $home_dir/.codex/AGENTS.md" "$TEST_ROOT/output" || fail 'a deleted legacy target was not reported'
[[ ! -L "$home_dir/.gemini/GEMINI.md" && "$(cat "$home_dir/.gemini/GEMINI.md")" == 'original gemini rules' ]] || fail 'an unchanged legacy link did not get its backup back'
[[ "$(cat "$home_dir/.claude/CLAUDE.md")" == 'user rules written after install' ]] || fail 'legacy removal changed a user file'
[[ "$(cat "$kept_backup")" == 'original claude rules' ]] || fail 'legacy removal moved a backup it could not restore'
[[ ! -e "$home_dir/.codex/AGENTS.md" && ! -L "$home_dir/.codex/AGENTS.md" ]] || fail 'legacy removal recreated a deleted target'
[[ ! -e "$state_dir/dotagents" ]] || fail 'legacy removal kept records for targets the user changed'
! install_managed || fail 'managed install replaced kept user files without a choice'
grep -Fq 'Conflicts detected' "$TEST_ROOT/output" || fail 'kept user files did not become ordinary conflicts'
install_managed --exclude .claude/CLAUDE.md --exclude .gemini/GEMINI.md
doctor || fail 'migration after releasing changed targets failed'

echo 'scenario: failed link inspection cannot release ownership or commit an exclusion'
use_home unreadable-link
mkdir -p "$TEST_ROOT/readlink-bin" "$home_dir/.claude" "${manifest%/*}"
target="$home_dir/.claude/CLAUDE.md"
source_file="$source_repo/dist/claude/CLAUDE.md"
printf 'original instructions\n' > "$target.backup"
ln -s "$source_file" "$target"
printf '%s\t%s\t%s\n' "$target" "$source_file" "$target.backup" > "$manifest"
cat > "$TEST_ROOT/readlink-bin/readlink" <<'WRAPPER'
#!/usr/bin/env bash
if [[ "$1" == "$UNREADABLE_LINK" ]]; then
  if [[ "${INTERRUPT_READ:-}" == yes ]]; then kill -s TERM "$$"; fi
  exit 73
fi
exec "$REAL_READLINK" "$@"
WRAPPER
chmod +x "$TEST_ROOT/readlink-bin/readlink"
failed_read() {
  REAL_READLINK="$(command -v readlink)" UNREADABLE_LINK="$target" PATH="$TEST_ROOT/readlink-bin:$PATH" "$@"
}
cp "$manifest" "$TEST_ROOT/legacy-before"
! failed_read remove --dry-run || fail 'removal preview ignored readlink failure'
! failed_read remove || fail 'unreadable legacy link was released'
grep -Fq "cannot read link: $target" "$TEST_ROOT/output" || fail 'missing link inspection diagnostic'
cmp -s "$manifest" "$TEST_ROOT/legacy-before" && [[ -L "$target" && -f "$target.backup" ]] || fail 'legacy retry information was lost'
remove
grep -Fxq 'original instructions' "$target" || fail 'retry did not restore the backup'
install_managed --force
unlink "$home_dir/.agents/rules"
snapshot "$home_dir" "$state_dir" > "$TEST_ROOT/before"
! failed_read install_managed --dry-run --exclude .claude/CLAUDE.md || fail 'exclusion preview ignored readlink failure'
if INTERRUPT_READ=yes failed_read install_managed --exclude .claude/CLAUDE.md; then
  fail 'interrupted readlink committed an exclusion'
fi
snapshot "$home_dir" "$state_dir" > "$TEST_ROOT/after"
cmp -s "$TEST_ROOT/before" "$TEST_ROOT/after" || fail 'failed link inspection changed managed files or records'
install_managed --exclude .claude/CLAUDE.md
grep -Fxq 'original instructions' "$target" || fail 'exclusion retry did not restore the backup'

echo 'scenario: symlinked shared parents and settings are fail-closed'
for parent in .agents .agents/skills .claude; do
  use_home "unsafe-${parent//\//-}"
  mkdir -p "$(dirname "$home_dir/$parent")"
  ln -s "$source_repo/agents" "$home_dir/$parent"
  snapshot "$home_dir" "$state_dir" "$source_repo/agents" > "$TEST_ROOT/before"
  ! install_managed --force || fail "managed install accepted symlinked $parent"
  snapshot "$home_dir" "$state_dir" "$source_repo/agents" > "$TEST_ROOT/after"
  cmp -s "$TEST_ROOT/before" "$TEST_ROOT/after" || fail "managed refusal mutated $parent source"
done
mkdir "$TEST_ROOT/project"
! "$source_repo/tooling/scripts/install.sh" --project "$TEST_ROOT/project" --layout managed > "$TEST_ROOT/output" 2>&1 || fail 'project install accepted unsupported managed layout'
[[ -z "$(find "$TEST_ROOT/project" -mindepth 1 -print)" ]] || fail 'managed project refusal mutated project'
use_home unsafe-settings
mkdir "$home_dir/.claude"
ln -s "$source_repo/agents/adapters/claude/hooks.example.json" "$home_dir/.claude/settings.json"
! install_managed --force || fail 'managed mode adopted a tracked settings link'
[[ ! -e "$home_dir/.agents" ]] || fail 'settings symlink refusal partially installed'

echo 'scenario: retirement cannot follow a parent link installed by the same upgrade'
use_home retired-parent
install_managed
unlink "$home_dir/.agents/rules"
mkdir "$home_dir/.agents/rules"
ln -s "$source_repo/agents/hooks" "$source_repo/agents/rules/retired"
printf '%s\t%s\t-\n' "$home_dir/.agents/rules/retired" "$source_repo/agents/hooks" >> "$manifest"
snapshot "$source_repo/agents" "$home_dir" "$state_dir" > "$TEST_ROOT/before"
! install_managed --force || fail 'retirement followed a newly installed parent link'
snapshot "$source_repo/agents" "$home_dir" "$state_dir" > "$TEST_ROOT/after"
cmp -s "$TEST_ROOT/before" "$TEST_ROOT/after" || fail 'unsafe retirement changed the source or installation'
unlink "$source_repo/agents/rules/retired"

use_home metadata
install_managed
cp "$metadata" "$TEST_ROOT/good-metadata"
cp "$manifest" "$TEST_ROOT/good-manifest"
echo 'scenario: missing, malformed, duplicate, or mismatched metadata never triggers mutation'
for damage in missing version duplicate unknown root source header orphan; do
  cp "$TEST_ROOT/good-metadata" "$metadata"
  cp "$TEST_ROOT/good-manifest" "$manifest"
  case "$damage" in
    missing) rm "$metadata" ;;
    version) sed $'s/version\t1/version\t2/' "$TEST_ROOT/good-metadata" > "$metadata" ;;
    duplicate) printf 'layout\tmanaged\n' >> "$metadata" ;;
    unknown) printf 'unknown\tvalue\n' >> "$metadata" ;;
    root) sed $'s/target_root\t.*/target_root\t\/wrong-home/' "$TEST_ROOT/good-metadata" > "$metadata" ;;
    source) sed $'s/agents\t.*/agents\trelative-source/' "$TEST_ROOT/good-metadata" > "$metadata" ;;
    header) tail -n +2 "$TEST_ROOT/good-manifest" > "$manifest" ;;
    orphan) rm "$manifest" ;;
  esac
  snapshot "$home_dir" "$state_dir" > "$TEST_ROOT/before"
  ! doctor || fail "$damage metadata was accepted by doctor"
  ! install_managed --force || fail "$damage metadata was accepted by install"
  ! remove || fail "$damage metadata was accepted by remove"
  snapshot "$home_dir" "$state_dir" > "$TEST_ROOT/after"
  cmp -s "$TEST_ROOT/before" "$TEST_ROOT/after" || fail "$damage metadata caused mutations"
done
cp "$TEST_ROOT/good-metadata" "$metadata"
echo 'scenario: damaged ledger rows cannot redirect a backup or relinquish a managed link'
printf 'unrelated\n' > "$TEST_ROOT/unrelated"
for damage in outside settings traversal duplicate truncated excluded; do
  awk -F '\t' -v damage="$damage" -v outside="$TEST_ROOT/unrelated" -v settings="$home_dir/.claude/settings.json" '
    BEGIN { OFS="\t" }
    $1 ~ /CLAUDE\.md$/ {
      if (damage == "duplicate") print
      if (damage == "truncated") { print $1, $2; next }
      if (damage == "outside") $3=outside
      if (damage == "settings") $3=settings
      if (damage == "traversal") $3=$1 ".backup/../settings.json"
      if (damage == "excluded") $3=$1 ".backup"
    }
    { print }
  ' "$TEST_ROOT/good-manifest" > "$manifest"
  if [[ "$damage" == excluded ]]; then
    printf '%s\n' "$home_dir/.claude/CLAUDE.md.backup" > "$manifest.excluded.tsv"
  fi
  snapshot "$home_dir" "$state_dir" "$TEST_ROOT/unrelated" > "$TEST_ROOT/before"
  ! doctor || fail "doctor accepted a damaged ledger ($damage)"
  ! install_managed --exclude .claude/CLAUDE.md || fail "exclusion accepted a damaged ledger ($damage)"
  ! remove || fail "uninstall accepted a damaged ledger ($damage)"
  snapshot "$home_dir" "$state_dir" "$TEST_ROOT/unrelated" > "$TEST_ROOT/after"
  cmp -s "$TEST_ROOT/before" "$TEST_ROOT/after" || fail "a damaged ledger caused changes ($damage)"
  [[ "$damage" != excluded ]] || unlink "$manifest.excluded.tsv"
done
cp "$TEST_ROOT/good-manifest" "$manifest"
# Uninstall must also refuse a replaced shared parent instead of unlinking source.
mv "$home_dir/.agents" "$home_dir/saved-agents"
ln -s "$source_repo/agents" "$home_dir/.agents"
snapshot "$source_repo/agents" > "$TEST_ROOT/before"
! remove || fail 'uninstall traversed a replaced shared root'
snapshot "$source_repo/agents" > "$TEST_ROOT/after"
cmp -s "$TEST_ROOT/before" "$TEST_ROOT/after" || fail 'uninstall changed source through a replaced root'
unlink "$home_dir/.agents"
mv "$home_dir/saved-agents" "$home_dir/.agents"

echo 'scenario: source relocation updates recorded layout/source without overwriting adopted configs'
moved_repo="$TEST_ROOT/moved"
cp -R "$source_repo" "$moved_repo"
old_repo="$source_repo"
source_repo="$moved_repo"
cp "$home_dir/.claude/settings.json" "$TEST_ROOT/adopted-settings"
install_managed
[[ "$(readlink "$home_dir/.agents/rules")" == "$moved_repo/agents/rules" ]] || fail 'managed update did not relocate fixed links'
grep -Fqx "$(printf 'agents\t%s' "$moved_repo/agents")" "$metadata" || fail 'recorded source did not relocate'
cmp -s "$TEST_ROOT/adopted-settings" "$home_dir/.claude/settings.json" || fail 'managed update replaced adopted config'
doctor || fail 'doctor used caller instead of recorded relocated source'
remove
source_repo="$old_repo"

echo 'scenario: the installed promotion skill resolves the managed primary checkout'
source_repo="$TEST_ROOT/promotion-source"
mkdir "$source_repo"
cp -R "$REPO_ROOT/agents" "$REPO_ROOT/dist" "$REPO_ROOT/tooling" "$REPO_ROOT/dotagents.toml" "$source_repo/"
git -C "$source_repo" init -q --initial-branch=main
promote_resolver='scripts/resolve-source.sh'
resolve_promote() {
  DOTAGENTS_HOME="$home_dir" XDG_STATE_HOME="$state_dir" "$1/$promote_resolver" 2> "$TEST_ROOT/output"
}
use_home promote-managed
install_managed
managed_skill="$home_dir/.agents/skills/dotagents-promote"
[[ "$(resolve_promote "$managed_skill")" == "$source_repo" ]] || fail 'managed promotion did not resolve the installed checkout'
[[ "$(resolve_promote "$home_dir/.claude/skills/dotagents-promote")" == "$source_repo" ]] || fail 'Claude promotion did not resolve the managed checkout'
cp "$metadata" "$TEST_ROOT/promotion-metadata"
while IFS=$'\t' read -r key value; do
  [[ "$key" != agents ]] || value="$moved_repo/agents"
  printf '%s\t%s\n' "$key" "$value"
done < "$TEST_ROOT/promotion-metadata" > "$metadata"
! resolve_promote "$managed_skill" || fail 'managed promotion accepted a mismatched recorded source'
mv "$TEST_ROOT/promotion-metadata" "$metadata"
unlink "$home_dir/.agents/rules"
ln -s "$moved_repo/agents/rules" "$home_dir/.agents/rules"
! resolve_promote "$managed_skill" || fail 'managed promotion accepted a mismatched live rules link'
unlink "$home_dir/.agents/rules"
ln -s "$source_repo/agents/rules" "$home_dir/.agents/rules"
git -C "$source_repo" symbolic-ref HEAD refs/heads/not-main
! resolve_promote "$managed_skill" || fail 'promotion accepted a primary checkout off main'
git -C "$source_repo" symbolic-ref HEAD refs/heads/main
rm "$metadata"
! resolve_promote "$managed_skill" || fail 'managed promotion accepted an incomplete installation record'
use_home promote-legacy
ln -s "$source_repo/agents" "$home_dir/.agents"
! resolve_promote "$home_dir/.agents/skills/dotagents-promote" || fail 'promotion accepted the retired layout'
use_home promote-foreign
mkdir "$home_dir/.agents"
ln -s "$source_repo/agents/rules" "$home_dir/.agents/rules"
! resolve_promote "$source_repo/agents/skills/owned/dotagents-promote" || fail 'promotion inferred ownership from an unrecorded shared directory'
source_repo="$old_repo"

echo "scenario: an excluded entry point or skill stays the user's and the choice is remembered"
use_home excluded
excluded_record="${manifest}.excluded.tsv"
mkdir -p "$home_dir/.claude/skills/usage-guide" "$home_dir/.codex"
printf '%s\n' 'my Claude instructions' > "$home_dir/.claude/CLAUDE.md"
printf '%s\n' 'my Codex instructions' > "$home_dir/.codex/AGENTS.md"
printf '%s\n' 'my own skill' > "$home_dir/.claude/skills/usage-guide/SKILL.md"
snapshot "$home_dir" "$state_dir" > "$TEST_ROOT/before"
install_managed --dry-run
grep -Fq '3 conflict(s) found' "$TEST_ROOT/output" || fail 'preview missed the existing entry points and skill'
grep -Fq -- '--exclude PATH' "$TEST_ROOT/output" || fail 'preview did not offer to keep an existing item'
install_managed --dry-run --exclude .claude/CLAUDE.md --exclude "$home_dir/.claude/skills/usage-guide/"
grep -Fq '1 conflict(s) found' "$TEST_ROOT/output" || fail 'excluded targets still counted as conflicts'
grep -Fxq "Conflict (installation would stop): $home_dir/.codex/AGENTS.md" "$TEST_ROOT/output" || fail 'preview lost the conflict that was not excluded'
for target in "$home_dir/.claude/CLAUDE.md" "$home_dir/.claude/skills/usage-guide"; do
  grep -Fxq "  $target" "$TEST_ROOT/output" || fail "preview did not list the excluded target: $target"
  ! grep -Fq "  $target -> " "$TEST_ROOT/output" || fail "preview still listed an excluded target as installed: $target"
done
! install_managed --exclude .claude/CLAUDE.md --exclude .claude/skills/usage-guide || fail 'a conflict that was not excluded did not stop the install'
grep -Fq -- '--exclude PATH' "$TEST_ROOT/output" || fail 'the refusal did not offer to keep the existing item'
snapshot "$home_dir" "$state_dir" > "$TEST_ROOT/after"
cmp -s "$TEST_ROOT/before" "$TEST_ROOT/after" || fail 'a preview or a refused install with exclusions changed files'
install_managed --force --exclude .claude/CLAUDE.md --exclude .claude/skills/usage-guide
[[ ! -L "$home_dir/.claude/CLAUDE.md" && "$(cat "$home_dir/.claude/CLAUDE.md")" == 'my Claude instructions' ]] || fail 'an excluded entry point was replaced'
[[ ! -L "$home_dir/.claude/skills/usage-guide" && "$(cat "$home_dir/.claude/skills/usage-guide/SKILL.md")" == 'my own skill' ]] || fail 'an excluded skill was replaced'
[[ "$(readlink "$home_dir/.codex/AGENTS.md")" == "$source_repo/dist/codex/AGENTS.md" ]] || fail '--force did not replace the conflict that was not excluded'
[[ "$(readlink "$home_dir/.agents/skills/usage-guide")" == "$source_repo/agents/skills/owned/usage-guide" ]] || fail 'excluding the Claude skill link also left out the shared one'
[[ -z "$(find "$home_dir/.claude" -name '*.dotagents-backup.*')" ]] || fail 'an excluded target was backed up'
for target in "$home_dir/.claude/CLAUDE.md" "$home_dir/.claude/skills/usage-guide"; do
  ! grep -Fq "$target"$'\t' "$manifest" || fail "an excluded target entered the ledger: $target"
done
printf '%s\n' "$home_dir/.claude/CLAUDE.md" "$home_dir/.claude/skills/usage-guide" | cmp -s - "$excluded_record" || fail 'the exclusions were not recorded'
doctor || fail 'doctor rejected an install with exclusions'
grep -Fxq "excluded: host entry point ($home_dir/.claude/CLAUDE.md); left out of this install by choice" "$TEST_ROOT/output" || fail 'doctor did not report the excluded entry point'
grep -Fxq 'excluded: Claude skill link (usage-guide); left out of this install by choice' "$TEST_ROOT/output" || fail 'doctor did not report the excluded skill'
grep -Fxq 'ok: shared skill link (usage-guide)' "$TEST_ROOT/output" || fail 'doctor stopped checking the shared link of an excluded Claude skill'
# A plain reinstall follows the recorded choice, and a retired name is dropped from it.
snapshot "$home_dir" "$state_dir" > "$TEST_ROOT/before"
printf '%s\n' "$home_dir/.claude/skills/no-longer-owned" >> "$excluded_record"
install_managed
grep -Fq 'Excluded (not managed on this machine' "$TEST_ROOT/output" || fail 'a reinstall did not show the recorded exclusions'
snapshot "$home_dir" "$state_dir" > "$TEST_ROOT/after"
cmp -s "$TEST_ROOT/before" "$TEST_ROOT/after" || fail 'a reinstall did not keep exactly the recorded exclusions'

echo 'scenario: including a target again applies the ordinary conflict rule'
! install_managed --include .claude/CLAUDE.md || fail 'an included target with an existing file did not conflict'
snapshot "$home_dir" "$state_dir" > "$TEST_ROOT/after"
cmp -s "$TEST_ROOT/before" "$TEST_ROOT/after" || fail 'a refused inclusion changed the install or the recorded choice'
install_managed --force --include .claude/CLAUDE.md
[[ "$(readlink "$home_dir/.claude/CLAUDE.md")" == "$source_repo/dist/claude/CLAUDE.md" ]] || fail 'an included entry point was not installed'
printf '%s\n' "$home_dir/.claude/skills/usage-guide" | cmp -s - "$excluded_record" || fail 'the inclusion was not recorded'

echo 'scenario: excluding an installed target removes the link and gives back what it replaced'
unlink "$home_dir/.codex/AGENTS.md"
printf '%s\n' 'rewritten by hand' > "$home_dir/.codex/AGENTS.md"
codex_backup="$(awk -F '\t' -v target="$home_dir/.codex/AGENTS.md" '$1 == target { print $3 }' "$manifest")"
claude_backup="$(awk -F '\t' -v target="$home_dir/.claude/CLAUDE.md" '$1 == target { print $3 }' "$manifest")"
choices=(--exclude .claude/CLAUDE.md --exclude .codex/AGENTS.md --exclude .agents/skills/fsd-refactor)
snapshot "$home_dir" "$state_dir" > "$TEST_ROOT/before"
install_managed --dry-run "${choices[@]}"
grep -Fxq "Would restore backup: $claude_backup -> $home_dir/.claude/CLAUDE.md" "$TEST_ROOT/output" || fail 'preview missed backup restoration'
grep -Fxq "Would remove managed link: $home_dir/.agents/skills/fsd-refactor" "$TEST_ROOT/output" || fail 'preview missed link removal'
grep -Fxq "Would leave modified or missing target untouched: $home_dir/.codex/AGENTS.md" "$TEST_ROOT/output" || fail 'preview missed the user-edited target'
grep -Fxq "Would keep earlier backup at: $codex_backup" "$TEST_ROOT/output" || fail 'preview missed the retained backup'
snapshot "$home_dir" "$state_dir" > "$TEST_ROOT/after"
cmp -s "$TEST_ROOT/before" "$TEST_ROOT/after" || fail 'exclusion preview changed targets or state'
install_managed "${choices[@]}"
[[ ! -L "$home_dir/.claude/CLAUDE.md" && "$(cat "$home_dir/.claude/CLAUDE.md")" == 'my Claude instructions' ]] || fail 'excluding an installed entry point did not restore the original file'
[[ ! -e "$home_dir/.agents/skills/fsd-refactor" && ! -L "$home_dir/.agents/skills/fsd-refactor" ]] || fail 'excluding a link with nothing behind it left the link'
# A target changed since install is the user's now: it is kept and the ledger lets go of it.
[[ "$(cat "$home_dir/.codex/AGENTS.md")" == 'rewritten by hand' ]] || fail 'an excluded target changed after install was replaced'
[[ -f "$codex_backup" && "$(cat "$codex_backup")" == 'my Codex instructions' ]] || fail 'the earlier backup of an excluded target was lost'
grep -Fxq "Its earlier backup remains at: $codex_backup" "$TEST_ROOT/output" || fail 'the remaining backup was not named'
for target in "$home_dir/.claude/CLAUDE.md" "$home_dir/.codex/AGENTS.md" "$home_dir/.agents/skills/fsd-refactor"; do
  ! grep -Fq "$target"$'\t' "$manifest" || fail "the ledger kept an excluded target: $target"
done
[[ "$(find "$home_dir" -name '*.dotagents-backup.*')" == "$codex_backup" ]] || fail 'excluding installed targets left other backups behind'
doctor || fail 'doctor rejected targets excluded after install'
[[ "$(grep -c '^excluded: ' "$TEST_ROOT/output")" -eq 4 ]] || fail 'doctor did not report every excluded target'

echo 'scenario: a selection that cannot be meant and a damaged record are refused before any change'
snapshot "$home_dir" "$state_dir" > "$TEST_ROOT/before"
refuse() {
  local reason="$1"
  shift
  ! install_managed --force "$@" || fail "an invalid selection was accepted: $*"
  grep -Fq "$reason" "$TEST_ROOT/output" || fail "an invalid selection was refused for another reason: $*"
}
refuse 'only host entry points and owned skill links can be excluded' --exclude .agents/rules
refuse 'only host entry points and owned skill links can be excluded' --exclude .claude/settings.json
refuse 'only host entry points and owned skill links can be excluded' --exclude .claude/skills/not-an-owned-skill
refuse 'only host entry points and owned skill links can be excluded' --exclude ../outside
refuse 'it is not excluded' --include .agents/skills/usage-guide
refuse 'cannot exclude and include the same target' --exclude .claude/CLAUDE.md --include .claude/CLAUDE.md
refuse 'requires a target path' --exclude
! "$source_repo/tooling/scripts/install.sh" --project "$TEST_ROOT/project" --exclude CLAUDE.md > "$TEST_ROOT/output" 2>&1 || fail 'a project install accepted an exclusion'
[[ -z "$(find "$TEST_ROOT/project" -mindepth 1 -print)" ]] || fail 'a refused project exclusion mutated the project'
snapshot "$home_dir" "$state_dir" > "$TEST_ROOT/after"
cmp -s "$TEST_ROOT/before" "$TEST_ROOT/after" || fail 'a refused selection changed files'
cp "$excluded_record" "$TEST_ROOT/good-exclusions"
for damage in outside relative traversal separator empty duplicate owned directory; do
  case "$damage" in
    outside) printf '%s\n' '/elsewhere/.claude/CLAUDE.md' > "$excluded_record" ;;
    relative) printf '%s\n' '.claude/CLAUDE.md' > "$excluded_record" ;;
    traversal) printf '%s\n' "$home_dir/.claude/../.claude/CLAUDE.md" > "$excluded_record" ;;
    separator) printf '%s\t%s\n' "$home_dir/.claude/CLAUDE.md" 'extra' > "$excluded_record" ;;
    empty) : > "$excluded_record" ;;
    duplicate) cat "$TEST_ROOT/good-exclusions" "$TEST_ROOT/good-exclusions" > "$excluded_record" ;;
    owned) printf '%s\n' "$home_dir/.gemini/GEMINI.md" > "$excluded_record" ;;
    directory) rm "$excluded_record"; mkdir "$excluded_record" ;;
  esac
  snapshot "$home_dir" "$state_dir" > "$TEST_ROOT/before"
  ! doctor || fail "a damaged exclusion record ($damage) was accepted by doctor"
  grep -Fq 'invalid: exclusion record' "$TEST_ROOT/output" || fail "doctor did not name the damaged exclusion record ($damage)"
  ! install_managed --force || fail "a damaged exclusion record ($damage) was accepted by install"
  ! remove || fail "a damaged exclusion record ($damage) was accepted by uninstall"
  grep -Fq "$excluded_record" "$TEST_ROOT/output" || fail "uninstall did not identify the damaged exclusion record ($damage)"
  snapshot "$home_dir" "$state_dir" > "$TEST_ROOT/after"
  cmp -s "$TEST_ROOT/before" "$TEST_ROOT/after" || fail "a damaged exclusion record ($damage) caused changes"
  [[ "$damage" != directory ]] || rmdir "$excluded_record"
done
cp "$TEST_ROOT/good-exclusions" "$excluded_record"
doctor || fail 'doctor rejected the restored exclusion record'

echo 'scenario: uninstall ends the exclusions and leaves the kept files alone'
mkdir "$TEST_ROOT/cleanup-bin"
cat > "$TEST_ROOT/cleanup-bin/unlink" <<'WRAPPER'
#!/usr/bin/env bash
[[ "$1" != "$BLOCKED_RECORD" ]] || exit 73
exec "$REAL_UNLINK" "$@"
WRAPPER
chmod +x "$TEST_ROOT/cleanup-bin/unlink"
real_unlink="$(command -v unlink)"
if PATH="$TEST_ROOT/cleanup-bin:$PATH" REAL_UNLINK="$real_unlink" BLOCKED_RECORD="$excluded_record" remove; then
  fail 'uninstall reported success after exclusion cleanup failed'
fi
[[ -f "$metadata" && -f "$excluded_record" && "$(cat "$manifest")" == '# dotagents-layout=managed-v1' ]] || fail 'exclusion cleanup failure lost the remaining install state'
# Both remaining sidecar cleanup steps can fail independently.
for blocked in "$metadata" "$manifest"; do
  if PATH="$TEST_ROOT/cleanup-bin:$PATH" REAL_UNLINK="$real_unlink" BLOCKED_RECORD="$blocked" remove; then
    fail "uninstall reported success after cleanup failed for $blocked"
  fi
  [[ -f "$manifest" && ! -e "$excluded_record" ]] || fail 'missing retry information'
  ! install_managed || fail 'install accepted an unfinished removal'
  ! doctor || fail 'doctor accepted an unfinished removal'
  DOTAGENTS_HOME="$home_dir" XDG_STATE_HOME="$state_dir" "$source_repo/tooling/scripts/uninstall.sh" --global --dry-run > "$TEST_ROOT/output"
  grep -Fq 'would finish removing installation records' "$TEST_ROOT/output" || fail 'cleanup preview omitted the pending operation'
done
remove
[[ ! -e "$manifest" && ! -e "$metadata" && ! -e "$excluded_record" ]] || fail 'uninstall kept the exclusion record'
[[ "$(cat "$home_dir/.claude/CLAUDE.md")" == 'my Claude instructions' ]] || fail 'uninstall changed an excluded entry point'
[[ "$(cat "$home_dir/.codex/AGENTS.md")" == 'rewritten by hand' ]] || fail 'uninstall changed an excluded target that the user rewrote'
[[ "$(cat "$home_dir/.claude/skills/usage-guide/SKILL.md")" == 'my own skill' ]] || fail 'uninstall changed an excluded skill'
[[ -z "$(find "$home_dir" -type l -print)" ]] || fail 'uninstall left links behind'
# The kept files conflict again: a later install does not inherit the choice.
install_managed --dry-run
grep -Fq '3 conflict(s) found' "$TEST_ROOT/output" || fail 'a new install inherited exclusions from a removed one'
! grep -Fq 'Excluded (' "$TEST_ROOT/output" || fail 'a new install without exclusions reported some'

echo 'scenario: a fresh install cannot adopt orphaned exclusions'
mkdir -p "$(dirname "$manifest")"
cp "$TEST_ROOT/good-exclusions" "$excluded_record"
snapshot "$home_dir" "$state_dir" > "$TEST_ROOT/before"
for command in install_managed remove doctor; do
  ! "$command" || fail "$command accepted orphaned exclusions"
  grep -Fq 'exclusion record without a managed installation' "$TEST_ROOT/output" || fail "$command did not explain the orphaned record"
done
snapshot "$home_dir" "$state_dir" > "$TEST_ROOT/after"
cmp -s "$TEST_ROOT/before" "$TEST_ROOT/after" || fail 'orphaned exclusions caused changes'

failure_bin="$TEST_ROOT/failure-bin"
mkdir "$failure_bin"
export MANAGED_TEST_LN="$(command -v ln)" MANAGED_TEST_MV="$(command -v mv)"
for operation in ln mv; do
  cat > "$failure_bin/$operation" <<'WRAPPER'
#!/usr/bin/env bash
set -euo pipefail
operation="${0##*/}"
real="$MANAGED_TEST_MV"
[[ "$operation" != ln ]] || real="$MANAGED_TEST_LN"
target="${@: -1}"
if [[ "$operation" == ln && "$target" == */ ]]; then
  source_path="${@: -2:1}"
  target="${target%/}/${source_path##*/}"
fi
if [[ "$target" == "${HOST_CREATE_TARGET:-}" ]]; then
  case "$HOST_CREATE_KIND" in
    file) printf '%s\n' '{"createdByHost":true}' > "$target" ;;
    directory) mkdir "$target" ;;
    symlink) "$MANAGED_TEST_LN" -s "$HOST_OUTSIDE" "$target" ;;
  esac
fi
if [[ "$operation" == "${FAIL_OPERATION:-}" && "$target" == "$FAIL_TARGET" && "$1" != */previous-* ]]; then
  case "${HOST_CHANGE_SEED:-}" in
    replace) cp "$HOST_SETTINGS" "$HOST_SETTINGS.replacement"; "$MANAGED_TEST_MV" "$HOST_SETTINGS.replacement" "$HOST_SETTINGS" ;;
    edit) printf '%s\n' '{"editedByHost":true}' > "$HOST_SETTINGS" ;;
  esac
  if [[ "$FAIL_SIGNAL" != error ]]; then
    "$real" "$@"
    kill -s "$FAIL_SIGNAL" "$PPID"
    exit 0
  fi
  exit 73
fi
exec "$real" "$@"
WRAPPER
  chmod +x "$failure_bin/$operation"
done

echo 'scenario: replacing a skill keeps backups outside both discovery directories'
use_home skill-backups
for host in .agents .claude; do
  target="$home_dir/$host/skills/usage-guide"
  mkdir -p "$target"
  printf '%s\n' '---' 'name: usage-guide' "description: local $host" '---' 'local instructions' > "$target/SKILL.md"
done
install_managed --force
for host in .agents .claude; do
  target="$home_dir/$host/skills/usage-guide"
  backup="$(awk -F '\t' -v path="$target" '$1 == path { print $3 }' "$manifest")"
  [[ "$backup" == "$home_dir/$host/.dotagents-skill-backup.usage-guide."* ]] || fail 'backup is still discoverable as a skill'
  grep -Fq "local $host" "$backup/SKILL.md" || fail 'skill backup contents changed'
  [[ -L "$target" && -z "$(find "$home_dir/$host/skills" -name SKILL.md)" ]] || fail 'duplicate skill under discovery root'
done
# Model a ledger from before skill backups moved outside skills/.
mv "$backup" "$target.dotagents-backup.20260101000000"
awk -F '\t' -v path="$target" 'BEGIN {OFS=FS} $1 == path {$3=$1 ".dotagents-backup.20260101000000"} {print}' "$manifest" > "$TEST_ROOT/old-backups"
cp "$TEST_ROOT/old-backups" "$manifest"
snapshot "$home_dir" "$state_dir" > "$TEST_ROOT/before"
install_managed --dry-run
grep -Fq "Would move skill backup: $target.dotagents-backup." "$TEST_ROOT/output" || fail 'preview missed old skill backup'
if PATH="$failure_bin:$PATH" FAIL_OPERATION=mv FAIL_TARGET="$metadata" FAIL_SIGNAL=error install_managed; then
  fail 'expected metadata failure during backup relocation'
fi
snapshot "$home_dir" "$state_dir" > "$TEST_ROOT/after"
cmp -s "$TEST_ROOT/before" "$TEST_ROOT/after" || fail 'failed relocation lost the old skill backup or ledger'
install_managed
[[ -z "$(find "$home_dir/.claude/skills" -name SKILL.md)" ]] || fail 'reinstall left old backup discoverable'
doctor || fail 'doctor rejected relocated backups'
cp "$manifest" "$TEST_ROOT/relocated"
for invalid in .agents/.dotagents-skill-backup.usage-guide.1 .claude/.dotagents-skill-backup.other.1; do
  awk -F '\t' -v path="$target" -v bad="$home_dir/$invalid" 'BEGIN {OFS=FS} $1 == path {$3=bad} {print}' "$TEST_ROOT/relocated" > "$manifest"
  ! remove || fail 'accepted a backup for another host or skill'
  grep -Fq 'invalid global installation ledger' "$TEST_ROOT/output" || fail 'wrong backup was not diagnosed'
done
cp "$TEST_ROOT/relocated" "$manifest"
install_managed --exclude .claude/skills/usage-guide
grep -Fq 'local .claude' "$target/SKILL.md" || fail 'exclusion did not restore the relocated backup'
remove
grep -Fq 'local .agents' "$home_dir/.agents/skills/usage-guide/SKILL.md" || fail 'removal did not restore the shared skill'

echo 'scenario: interrupted managed removal preserves the remaining links and exclusions'
use_home stop-removal
mkdir -p "$home_dir/.claude"
printf '%s\n' 'original host rules' > "$home_dir/.claude/CLAUDE.md"
install_managed --force --exclude .gemini/GEMINI.md
status=0
PATH="$failure_bin:$PATH" FAIL_OPERATION=mv FAIL_TARGET="$home_dir/.claude/CLAUDE.md" FAIL_SIGNAL=TERM remove || status=$?
[[ "$status" -eq 143 && ! -e "$manifest.lock" ]] || fail 'interrupted removal did not stop cleanly'
[[ "$(cat "$home_dir/.claude/CLAUDE.md")" == 'original host rules' ]] || fail 'lost restored host file'
[[ -L "$home_dir/.codex/AGENTS.md" && -f "$metadata" && -f "$manifest.excluded.tsv" ]] || fail 'lost pending work or sidecars'
grep -Fxq '# dotagents-layout=managed-v1' "$manifest" || fail 'lost managed ledger header'
! grep -Fq "$home_dir/.claude/CLAUDE.md" "$manifest" || fail 'completed row remained pending'
remove
[[ ! -e "$manifest" && ! -e "$metadata" && ! -e "$manifest.excluded.tsv" && -z "$(find "$home_dir" -type l)" ]] || fail 'retry left records or links'
[[ "$(cat "$home_dir/.claude/CLAUDE.md")" == 'original host rules' ]] || fail 'retry touched the restored file'

echo 'scenario: a concurrent directory or identical link is never entered or rolled back'
for kind in directory symlink; do
  use_home "late-link-$kind"
  target="$home_dir/.agents/rules"
  outside="$source_repo/agents/rules"
  snapshot "$outside" > "$TEST_ROOT/before"
  if PATH="$failure_bin:$PATH" HOST_CREATE_TARGET="$target" HOST_CREATE_KIND="$kind" HOST_OUTSIDE="$outside" install_managed; then
    fail "installer accepted a concurrent $kind at the link target"
  fi
  snapshot "$outside" > "$TEST_ROOT/after"
  cmp -s "$TEST_ROOT/before" "$TEST_ROOT/after" || fail 'installer followed a concurrent link into the source'
  [[ ! -e "$manifest" && ! -e "$metadata" ]] || fail 'concurrent link conflict committed state'
  if [[ "$kind" == symlink ]]; then
    [[ "$(readlink "$target")" == "$outside" ]] || fail 'rollback removed a concurrent link'
  else
    [[ -d "$target" && -z "$(ls -A "$target")" ]] || fail 'installer wrote into a concurrent directory'
  fi
done

echo 'scenario: a host can publish its own settings at the same instant as the seed'
for kind in file directory symlink; do
  use_home "late-settings-$kind"
  target="$home_dir/.claude/settings.json"
  outside="$home_dir/other-settings"
  mkdir "$outside"
  printf '%s\n' 'unrelated content' > "$outside/note"
  if PATH="$failure_bin:$PATH" HOST_CREATE_TARGET="$target" HOST_CREATE_KIND="$kind" HOST_OUTSIDE="$outside" install_managed; then
    [[ "$kind" == file ]] || fail "installer accepted a concurrent settings $kind"
    jq -e '.createdByHost == true' "$target" >/dev/null || fail 'seed overwrote settings created concurrently by the host'
    [[ -f "$manifest" && -f "$metadata" ]] || fail 'concurrent regular settings prevented install'
  else
    [[ "$kind" != file ]] || fail 'concurrent regular settings prevented install'
    [[ ! -e "$manifest" && ! -e "$metadata" ]] || fail 'settings conflict committed partial state'
    [[ ! -e "$home_dir/.codex/hooks.json" && ! -L "$home_dir/.claude/CLAUDE.md" ]] || fail 'settings conflict left installed targets'
    case "$kind" in
      directory) [[ -d "$target" && -z "$(ls -A "$target")" ]] || fail 'seed wrote into the concurrent settings directory' ;;
      symlink) [[ "$(readlink "$target")" == "$outside" ]] || fail 'seed replaced the concurrent settings symlink' ;;
    esac
  fi
  [[ "$(ls -A "$outside")" == note ]] || fail 'seed followed a concurrent settings symlink'
  [[ -z "$(find "$home_dir" -name '.dotagents-seed.*')" ]] || fail 'seed staging directory survived publication'
done

echo 'scenario: rollback preserves host edits and same-byte replacement inodes'
for change in replace edit; do
  use_home "rollback-user-settings-$change"
  target="$home_dir/.claude/settings.json"
  if PATH="$failure_bin:$PATH" FAIL_OPERATION=mv FAIL_TARGET="$metadata" FAIL_SIGNAL=TERM HOST_CHANGE_SEED="$change" HOST_SETTINGS="$target" install_managed; then
    fail 'metadata interruption did not fail installation'
  fi
  [[ ! -e "$manifest" && ! -e "$metadata" ]] || fail 'metadata interruption committed partial state'
  [[ ! -e "$home_dir/.codex/hooks.json" ]] || fail 'unchanged Codex seed survived rollback'
  case "$change" in
    replace) cmp -s "$source_repo/agents/adapters/claude/hooks.example.json" "$target" || fail 'rollback removed the host replacement with the same bytes' ;;
    edit) jq -e '.editedByHost == true' "$target" >/dev/null || fail 'rollback removed the host edit' ;;
  esac
done

echo 'scenario: failure, INT, and TERM recover links, settings seeds, manifest, and metadata'
for signal in error INT TERM; do
  for stage in link seed ledger metadata; do
    use_home "rollback-$stage-$signal"
    mkdir -p "$home_dir/.claude" "$home_dir/.agents/skills/foreign"
    printf '%s\n' 'original host rules' > "$home_dir/.claude/CLAUDE.md"
    case "$stage" in
      link) operation=ln; target="$home_dir/.agents/skills/fsd-refactor" ;;
      seed) operation=ln; target="$home_dir/.codex/hooks.json" ;;
      ledger) operation=mv; target="$manifest" ;;
      metadata) operation=mv; target="$metadata" ;;
    esac
    if PATH="$failure_bin:$PATH" FAIL_OPERATION="$operation" FAIL_TARGET="$target" FAIL_SIGNAL="$signal" install_managed --force; then
      fail "$stage $signal injection did not fail"
    fi
    [[ ! -L "$home_dir/.claude/CLAUDE.md" && "$(cat "$home_dir/.claude/CLAUDE.md")" == 'original host rules' ]] || fail "$stage $signal lost original host file"
    [[ ! -e "$manifest" && ! -e "$metadata" ]] || fail "$stage $signal committed partial state"
    [[ ! -e "$manifest.lock" ]] || fail "$stage $signal left the installation locked"
    [[ ! -e "$home_dir/.claude/settings.json" && ! -e "$home_dir/.codex/hooks.json" ]] || fail "$stage $signal left uncommitted seeds"
    [[ -d "$home_dir/.agents/skills/foreign" ]] || fail "$stage $signal lost foreign content"
    [[ -z "$(find "$home_dir" -type l -print)" ]] || fail "$stage $signal left installed links"
    [[ -z "$(find "$home_dir" "$state_dir" -name '*.dotagents-backup.*' -o -name '*.transaction.*' -o -name '.dotagents-seed.*')" ]] || fail "$stage $signal left recovery files after successful rollback"
  done
done

echo 'scenario: an interrupted exclusion record restores the links and the previous choice'
use_home rollback-exclusions
excluded_record="${manifest}.excluded.tsv"
mkdir -p "$home_dir/.claude"
printf '%s\n' 'original host rules' > "$home_dir/.claude/CLAUDE.md"
for signal in error INT TERM; do
  if PATH="$failure_bin:$PATH" FAIL_OPERATION=mv FAIL_TARGET="$excluded_record" FAIL_SIGNAL="$signal" install_managed --exclude .claude/CLAUDE.md; then
    fail "exclusion record $signal injection did not fail"
  fi
  [[ "$(cat "$home_dir/.claude/CLAUDE.md")" == 'original host rules' ]] || fail "exclusion record $signal changed the excluded file"
  [[ ! -e "$manifest" && ! -e "$metadata" && ! -e "$excluded_record" ]] || fail "exclusion record $signal committed partial state"
  [[ ! -e "$home_dir/.claude/settings.json" && ! -e "$home_dir/.codex/hooks.json" ]] || fail "exclusion record $signal left uncommitted seeds"
  [[ -z "$(find "$home_dir" -type l -print)" ]] || fail "exclusion record $signal left installed links"
  [[ -z "$(find "$home_dir" "$state_dir" -name '*.dotagents-backup.*' -o -name '*.transaction.*' -o -name '.dotagents-seed.*')" ]] || fail "exclusion record $signal left recovery files after successful rollback"
done
install_managed --exclude .claude/CLAUDE.md
snapshot "$home_dir" "$state_dir" > "$TEST_ROOT/before"
for change in '--exclude .codex/AGENTS.md' '--force --include .claude/CLAUDE.md'; do
  read -r -a arguments <<< "$change"
  if PATH="$failure_bin:$PATH" FAIL_OPERATION=mv FAIL_TARGET="$metadata" FAIL_SIGNAL=TERM install_managed "${arguments[@]}"; then
    fail "an interrupted change of exclusions did not fail: $change"
  fi
  snapshot "$home_dir" "$state_dir" > "$TEST_ROOT/after"
  cmp -s "$TEST_ROOT/before" "$TEST_ROOT/after" || fail "an interrupted change of exclusions was not undone: $change"
done
if PATH="$failure_bin:$PATH" FAIL_OPERATION=mv FAIL_TARGET="$excluded_record" FAIL_SIGNAL=TERM install_managed --exclude .codex/AGENTS.md; then
  fail 'an interrupted exclusion record update did not fail'
fi
snapshot "$home_dir" "$state_dir" > "$TEST_ROOT/after"
cmp -s "$TEST_ROOT/before" "$TEST_ROOT/after" || fail 'an interrupted exclusion record update did not restore the previous choice'
install_managed --force --include .claude/CLAUDE.md
[[ ! -e "$excluded_record" ]] || fail 'the exclusion record outlived its last entry'
[[ "$(readlink "$home_dir/.claude/CLAUDE.md")" == "$source_repo/dist/claude/CLAUDE.md" ]] || fail 'the last included target was not installed'
# An unreadable record is a failure of its own, even when every link is in place.
doctor || fail 'doctor rejected a complete install without exclusions'
printf '%s\n' 'not-an-absolute-target' > "$excluded_record"
! doctor || fail 'doctor passed a complete install with an unreadable exclusion record'
rm "$excluded_record"
remove
[[ "$(cat "$home_dir/.claude/CLAUDE.md")" == 'original host rules' ]] || fail 'uninstall after an inclusion lost the original file'

echo 'scenario: a failed upgrade restores the previous ledger and metadata together'
use_home failed-upgrade
install_managed
cp "$manifest" "$TEST_ROOT/upgrade-manifest"
cp "$metadata" "$TEST_ROOT/upgrade-metadata"
source_repo="$moved_repo"
if PATH="$failure_bin:$PATH" FAIL_OPERATION=mv FAIL_TARGET="$metadata" FAIL_SIGNAL=TERM install_managed; then
  fail 'metadata commit interruption did not fail the upgrade'
fi
cmp -s "$manifest" "$TEST_ROOT/upgrade-manifest" || fail 'failed upgrade changed ledger'
cmp -s "$metadata" "$TEST_ROOT/upgrade-metadata" || fail 'failed upgrade changed layout/source metadata'
while IFS=$'\t' read -r target source _; do
  [[ "$target" != '# dotagents-layout=managed-v1' ]] || continue
  [[ "$(readlink "$target")" == "$source" ]] || fail 'failed upgrade did not restore recorded link'
done < "$manifest"
doctor || fail 'doctor rejected recovered managed upgrade'
! compgen -G "${manifest}.transaction.*" >/dev/null || fail 'failed upgrade left recovery files after successful rollback'
echo 'All managed install scenarios passed.'
