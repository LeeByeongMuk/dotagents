#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd -P)"
TEST_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/dotagents-project-test.XXXXXX")"
TEST_ROOT="$(cd "$TEST_ROOT" && pwd -P)"
trap 'rm -r "$TEST_ROOT"' EXIT
CLI="$REPO_ROOT/tooling/scripts/project.sh"
fail() { echo "test failed: $*" >&2; exit 1; }
run() {
  local expected="$1" actual=0; shift
  "$CLI" "$@" > "$TEST_ROOT/output" 2>&1 || actual=$?
  [[ "$actual" -eq "$expected" ]] || { cat "$TEST_ROOT/output" >&2; fail "exit $actual, expected $expected"; }
}
snapshot() {
  (cd "$1" && find . -print | LC_ALL=C sort && find . -type f -exec cksum {} \; | LC_ALL=C sort && find . -type l -exec readlink {} \; | LC_ALL=C sort) > "$2"
}

echo 'scenario: inspect, doctor and preview are read-only; apply works without global dotagents'
project="$TEST_ROOT/fresh project"
mkdir "$project" "$TEST_ROOT/empty-home"
export HOME="$TEST_ROOT/empty-home"
export DOTAGENTS_HOME="$HOME"
export XDG_STATE_HOME="$TEST_ROOT/unused-state"
snapshot "$project" "$TEST_ROOT/before"
run 0 inspect "$project"
run 1 doctor "$project"
grep -q 'gap: no regular project-local instruction' "$TEST_ROOT/output" || fail 'doctor missed instructions'
run 1 doctor "$project" --json
jq -e '.context == [] and .gaps == ["context","instructions","verification"]' "$TEST_ROOT/output" >/dev/null ||
  fail 'missing evidence not reported'
run 0 init "$project"
grep -q 'preview only' "$TEST_ROOT/output" || fail 'default init applied'
run 0 init "$project" --dry-run --template nextjs
snapshot "$project" "$TEST_ROOT/after"
cmp "$TEST_ROOT/before" "$TEST_ROOT/after" || fail 'read-only commands wrote project files'
run 0 init "$project" --apply
[[ -f "$project/AGENTS.md" && ! -L "$project/AGENTS.md" ]] || fail 'no regular local AGENTS'
[[ -f "$project/.ai-context/README.md" ]] || fail 'no project context guide'
grep -Fq 'agents/templates/generic/AGENTS.md' "$project/AGENTS.md" || fail 'no template provenance'
grep -Fq 'Verification section' "$project/AGENTS.md" || fail 'no local verification guidance'
[[ ! -e "$project/.agents" && ! -e "$HOME/.agents" && ! -e "$XDG_STATE_HOME" ]] || fail 'global dependency or link created'
run 0 doctor "$project"
grep -q 'no passing checks established' "$TEST_ROOT/output" || fail 'doctor overclaimed validation'
snapshot "$project" "$TEST_ROOT/before"
run 0 init "$project" --template nextjs --apply
run 0 inspect "$project"
snapshot "$project" "$TEST_ROOT/after"
cmp "$TEST_ROOT/before" "$TEST_ROOT/after" || fail 'rerun changed starter files'

echo 'scenario: explicit Next.js template does not select dependencies or tools'
mkdir "$TEST_ROOT/nextjs"
run 0 init "$TEST_ROOT/nextjs" --template nextjs --apply
grep -Fq 'agents/templates/nextjs/AGENTS.md' "$TEST_ROOT/nextjs/AGENTS.md" || fail 'wrong template'
grep -Fq 'agents/templates/nextjs/fsd-optional.md' "$TEST_ROOT/nextjs/AGENTS.md" || fail 'missing repository path for optional FSD guidance'
[[ ! -e "$TEST_ROOT/nextjs/package.json" ]] || fail 'init created package configuration'

echo 'scenario: existing instructions, context, docs and config remain byte-identical'
existing="$TEST_ROOT/existing"
mkdir -p "$existing/.ai-context" "$existing/docs" "$existing/.claude"
for file in AGENTS.md CLAUDE.md GEMINI.md .ai-context/README.md docs/domain.md .claude/settings.json; do
  printf 'user-owned %s\n' "$file" > "$existing/$file"
done
snapshot "$existing" "$TEST_ROOT/before"
run 0 init "$existing" --apply
snapshot "$existing" "$TEST_ROOT/after"
cmp "$TEST_ROOT/before" "$TEST_ROOT/after" || fail 'overwrote existing project files'

echo 'scenario: instruction and .agents links are preserved without reading foreign targets'
foreign="$TEST_ROOT/foreign"
linked="$TEST_ROOT/linked"
mkdir "$foreign" "$linked"
printf '# Verification\nforeign instructions\n' > "$foreign/AGENTS.md"
ln -s "$foreign/AGENTS.md" "$linked/AGENTS.md"
ln -s "$foreign" "$linked/.agents"
ln -s "$foreign" "$linked/docs"
ln -s "$foreign/missing" "$linked/CLAUDE.md"
ln -s "$foreign/package.json" "$linked/package.json"
snapshot "$foreign" "$TEST_ROOT/foreign-before"
run 1 doctor "$linked"
grep -q 'gap: no regular project-local instruction' "$TEST_ROOT/output" || fail 'followed foreign instructions'
run 0 init "$linked" --apply
[[ -L "$linked/AGENTS.md" && -L "$linked/.agents" && -L "$linked/CLAUDE.md" ]] || fail 'replaced a link'
snapshot "$foreign" "$TEST_ROOT/foreign-after"
cmp "$TEST_ROOT/foreign-before" "$TEST_ROOT/foreign-after" || fail 'mutated foreign link targets'

echo 'scenario: context directory escape is rejected atomically'
escape="$TEST_ROOT/escape"
mkdir "$escape"
ln -s "$foreign" "$escape/.ai-context"
snapshot "$escape" "$TEST_ROOT/before"
run 1 init "$escape" --apply
snapshot "$escape" "$TEST_ROOT/after"
cmp "$TEST_ROOT/before" "$TEST_ROOT/after" || fail 'partial write before symlink rejection'
ln -s "$existing" "$TEST_ROOT/alias"
run 1 init "$TEST_ROOT/alias/" --apply
mkdir "$TEST_ROOT/parent"
ln -s "$TEST_ROOT/parent" "$TEST_ROOT/parent-alias"
mkdir "$TEST_ROOT/parent/child"
run 1 init "$TEST_ROOT/parent-alias/child" --apply
[[ ! -e "$TEST_ROOT/parent/child/AGENTS.md" ]] || fail 'followed symlink ancestor'
run 1 init "$HOME" --apply
run 1 init "$REPO_ROOT" --apply
run 1 init / --apply
run 1 init "$TEST_ROOT/not-created" --apply
[[ ! -e "$TEST_ROOT/not-created" ]] || fail 'created unselected parent directory'

echo 'scenario: home aliases and case aliases do not bypass protected directory checks'
protected_parent="$TEST_ROOT/protected-home-parent"
protected_home="$protected_parent/HomeFolder"
mkdir -p "$protected_home" "$TEST_ROOT/tool-config/.claude/child"
ln -s "$protected_home" "$TEST_ROOT/home-link"
HOME="$TEST_ROOT/home-link" run 1 init "$protected_home" --apply
HOME="$TEST_ROOT/home-link" run 1 init "$protected_parent" --apply
[[ ! -e "$protected_home/AGENTS.md" && ! -e "$protected_parent/AGENTS.md" ]] || fail 'initialized home behind a symlink alias'
if [[ "$protected_parent/homefolder" -ef "$protected_home" ]]; then
  HOME="$protected_home" run 1 init "$protected_parent/homefolder" --apply
  run 1 init "$TEST_ROOT/tool-config/.CLAUDE/child" --apply
  [[ ! -e "$protected_home/AGENTS.md" && ! -e "$TEST_ROOT/tool-config/.claude/child/AGENTS.md" ]] || fail 'initialized protected directory through alternate case'
fi

echo 'scenario: another checkout and its descendants from the same repository are protected'
source_main="$TEST_ROOT/source-main"
source_worktree="$TEST_ROOT/source-worktree"
mkdir -p "$source_main/tooling/scripts/lib" "$source_main/agents/templates/context-docs" "$source_main/agents/templates/generic"
cp "$CLI" "$source_main/tooling/scripts/project.sh"
cp "$REPO_ROOT/tooling/scripts/lib/paths.sh" "$source_main/tooling/scripts/lib/paths.sh"
cp "$REPO_ROOT/agents/templates/generic/AGENTS.md" "$source_main/agents/templates/generic/AGENTS.md"
cp "$REPO_ROOT/agents/templates/context-docs/project-readme.md" "$source_main/agents/templates/context-docs/project-readme.md"
git -C "$source_main" init -q
git -C "$source_main" add .
git -C "$source_main" -c user.name=Fixture -c user.email=fixture@example.test -c core.hooksPath=/dev/null commit -qm fixture
git -C "$source_main" worktree add --detach "$source_worktree" HEAD >/dev/null 2>&1
snapshot "$source_main" "$TEST_ROOT/before"
old_cli="$CLI"
CLI="$source_worktree/tooling/scripts/project.sh"
run 1 init "$source_main" --apply
grep -q 'including linked worktrees' "$TEST_ROOT/output" || fail 'did not diagnose shared source repository'
run 1 init "$source_main/agents" --apply
snapshot "$source_main" "$TEST_ROOT/after"
cmp "$TEST_ROOT/before" "$TEST_ROOT/after" || fail 'modified the primary source checkout'
CLI="$old_cli"

echo 'scenario: unsupported templates and context file conflicts make no partial changes'
invalid="$TEST_ROOT/invalid"
mkdir "$invalid"
run 1 init "$invalid" --template unknown --apply
[[ ! -e "$invalid/AGENTS.md" ]] || fail 'invalid template wrote files'
printf 'user file\n' > "$invalid/.ai-context"
snapshot "$invalid" "$TEST_ROOT/before"
run 1 init "$invalid" --apply
snapshot "$invalid" "$TEST_ROOT/after"
cmp "$TEST_ROOT/before" "$TEST_ROOT/after" || fail 'context conflict wrote files'

echo 'scenario: failed staging before the first publication removes the temporary directory'
mkdir "$TEST_ROOT/staging-failure" "$TEST_ROOT/staging-bin"
cat > "$TEST_ROOT/staging-bin/cat" <<'EOF'
#!/usr/bin/env bash
exit 9
EOF
chmod +x "$TEST_ROOT/staging-bin/cat"
snapshot "$TEST_ROOT/staging-failure" "$TEST_ROOT/before"
PATH="$TEST_ROOT/staging-bin:$PATH" run 9 init "$TEST_ROOT/staging-failure" --apply
snapshot "$TEST_ROOT/staging-failure" "$TEST_ROOT/after"
cmp "$TEST_ROOT/before" "$TEST_ROOT/after" || fail 'failed staging left temporary files or directories'

echo 'scenario: failed second publication rolls back newly created files and directories'
mkdir "$TEST_ROOT/failure" "$TEST_ROOT/bin"
real_ln="$(command -v ln)"
cat > "$TEST_ROOT/bin/ln" <<'EOF'
#!/usr/bin/env bash
if [[ "$1" == */README.md ]]; then exit 9; fi
exec "$REAL_LN" "$@"
EOF
chmod +x "$TEST_ROOT/bin/ln"
export REAL_LN="$real_ln"
snapshot "$TEST_ROOT/failure" "$TEST_ROOT/before"
PATH="$TEST_ROOT/bin:$PATH" run 9 init "$TEST_ROOT/failure" --apply
snapshot "$TEST_ROOT/failure" "$TEST_ROOT/after"
cmp "$TEST_ROOT/before" "$TEST_ROOT/after" || fail 'failed init left partial files or staging data'

echo 'scenario: verification evidence is reported without executing or exposing script commands'
evidence="$TEST_ROOT/evidence"
mkdir -p "$evidence/docs/context"
printf '# Project rules\n' > "$evidence/CLAUDE.md"
cat > "$evidence/package.json" <<'EOF'
{"scripts":{"test":"touch SHOULD_NOT_EXIST","lint:ci":"echo PRIVATE_COMMAND_CONTENT","dev":"echo unrelated"}}
EOF
printf 'lock evidence\n' > "$evidence/pnpm-lock.yaml"
snapshot "$evidence" "$TEST_ROOT/before"
run 0 doctor "$evidence"
grep -q 'verification candidate: package.json script test' "$TEST_ROOT/output" || fail 'missed package script'
grep -q 'package manager evidence: pnpm-lock.yaml' "$TEST_ROOT/output" || fail 'missed lockfile'
! grep -Eq 'PRIVATE_COMMAND_CONTENT|SHOULD_NOT_EXIST|script dev' "$TEST_ROOT/output" || fail 'exposed command contents or unrelated metadata'
snapshot "$evidence" "$TEST_ROOT/after"
cmp "$TEST_ROOT/before" "$TEST_ROOT/after" || fail 'inspect executed project scripts'
cat > "$evidence/package.json" <<'EOF'
{"scripts":{"test":null,"build":false,"check":[],"typecheck":{},"lint":" \t\n"}}
EOF
run 1 doctor "$evidence"
grep -Fq 'no recognized verification script names with nonblank commands' "$TEST_ROOT/output" || fail 'no command evidence gap was reported'
! grep -Fq 'verification candidate:' "$TEST_ROOT/output" || fail 'invalid or blank script was accepted as evidence'
printf '{"scripts":{"lint":"echo command"}}\n{}\n' > "$evidence/package.json"
run 1 doctor "$evidence"
grep -q 'package.json is invalid' "$TEST_ROOT/output" || fail 'multiple JSON values counted as package metadata'
printf '{invalid\n' > "$evidence/package.json"
run 1 doctor "$evidence"
grep -q 'package.json is invalid' "$TEST_ROOT/output" || fail 'invalid package metadata accepted'
# A verification heading must not hide an explicitly malformed scripts field.
printf '# Verification\n' > "$evidence/CLAUDE.md"
for value in false null '[]'; do
  printf '{"scripts":%s}\n' "$value" > "$evidence/package.json"
  run 1 doctor "$evidence"
  grep -q 'scripts is not an object' "$TEST_ROOT/output" || fail 'invalid scripts field accepted'
done

echo 'scenario: JSON summarizes only known root evidence and preserves doctor exit status'
structured="$TEST_ROOT/do-not-print-this-path"
mkdir -p "$structured/docs/architecture"
printf '## Verification\n' > "$structured/AGENTS.md"
printf '## 검증 방법\n' > "$structured/GEMINI.md"
ln -s "$foreign/AGENTS.md" "$structured/CLAUDE.md"
ln -s "$foreign" "$structured/.agents"
printf 'PRIVATE_LOCK_DATA\n' > "$structured/package-lock.json"
cat > "$structured/package.json" <<'EOF'
{"description":"HIDDEN_METADATA","scripts":{
  "test":"touch SHOULD_NOT_EXIST","test:PRIVATE_JOB_NAME":"PRIVATE_COMMAND",
  "lint:ci":"one","typecheck":"two","dev":"three","build":"  ","check\n":"not a command name"
}}
EOF
snapshot "$structured" "$TEST_ROOT/before"
run 0 doctor "$structured" --json
jq -se 'length == 1 and .[0] == {
  version: 1, scope: "project-root", commandsExecuted: false, package: "valid", placeholders: null, selectedContext: null,
  instructions: ["AGENTS.md","GEMINI.md"], context: ["docs/architecture"],
  lockfiles: ["package-lock.json"], linksSkipped: [".agents","CLAUDE.md"],
  verification: {headings: ["AGENTS.md","GEMINI.md"], scriptGroups: ["lint","test","typecheck"]},
  gaps: []
}' "$TEST_ROOT/output" >/dev/null || fail 'unexpected root evidence'
! grep -Eq 'PRIVATE_|HIDDEN_|SHOULD_NOT_EXIST|do-not-print-this-path' "$TEST_ROOT/output" || fail 'JSON exposed local inputs'
cp "$TEST_ROOT/output" "$TEST_ROOT/doctor.json"
run 0 inspect "$structured" --json
cmp "$TEST_ROOT/doctor.json" "$TEST_ROOT/output" || fail 'inspect and doctor evidence diverged'
snapshot "$structured" "$TEST_ROOT/after"
cmp "$TEST_ROOT/before" "$TEST_ROOT/after" || fail 'structured inspection mutated files'
printf '{"scripts":false}\n' > "$structured/package.json"
run 1 doctor "$structured" --json
jq -e '.package == "invalid" and .gaps == ["package"]' "$TEST_ROOT/output" >/dev/null || fail 'malformed scripts hidden by heading'
run 0 inspect "$structured" --json
jq -e '.gaps == ["package"]' "$TEST_ROOT/output" >/dev/null || fail 'inspect did not preserve error evidence'
run 1 doctor "$structured" --apply
run 1 doctor "$structured" --json --json
run 1 inspect "$structured" --check-placeholders --check-placeholders
run 1 init "$structured" --json --apply

echo 'scenario: a stock starter is visible as a draft only when explicitly checked'
for starter in "$project" "$TEST_ROOT/nextjs"; do
  snapshot "$starter" "$TEST_ROOT/before"
  run 0 doctor "$starter" --json
  jq -e '.gaps == [] and .placeholders == null' "$TEST_ROOT/output" >/dev/null || fail 'default policy changed'
  run 1 doctor "$starter" --check-placeholders --json
  jq -e '.placeholders == ["AGENTS.md"] and .gaps == ["placeholders"]' "$TEST_ROOT/output" >/dev/null || fail 'fresh template looked complete'
  run 0 inspect "$starter" --json --check-placeholders
  jq -e '.gaps == ["placeholders"]' "$TEST_ROOT/output" >/dev/null || fail 'missing starter gap'
  run 1 doctor "$starter" --check-placeholders
  grep -q 'unresolved .* starter text' "$TEST_ROOT/output" || fail 'no useful placeholder hint'
  snapshot "$starter" "$TEST_ROOT/after"
  cmp "$TEST_ROOT/before" "$TEST_ROOT/after" || fail 'starter check wrote files'
done
printf '# Local\n## 검증\nmake check\n' > "$project/AGENTS.md"
printf '# 선택\n- Language: `[TypeScript / JavaScript]`\n' > "$project/CLAUDE.md"
run 1 doctor "$project" --check-placeholders --json
jq -e '.placeholders == ["CLAUDE.md"]' "$TEST_ROOT/output" >/dev/null || fail 'partially customized host starter missed'
printf '# Local [reference](guide.md)\n- `[domain value]`\n' > "$project/CLAUDE.md"
run 0 doctor "$project" --json --check-placeholders
jq -e '.placeholders == [] and .gaps == []' "$TEST_ROOT/output" >/dev/null || fail 'customized instructions mistaken for a starter'
run 1 doctor "$linked" --json --check-placeholders
# Applying the starter above added a local context directory next to the linked docs.
jq -e '.placeholders == [] and .instructions == [] and .context == [".ai-context"] and
  .linksSkipped == [".agents","AGENTS.md","CLAUDE.md","docs/architecture","docs/context","package.json"] and
  .package == "link" and .gaps == ["instructions","verification"]' "$TEST_ROOT/output" >/dev/null ||
  fail 'linked evidence was counted'

echo 'scenario: code samples and heading prefixes do not establish verification'
cat > "$project/AGENTS.md" <<'EOF'
## ValidationHelpers
## VerificationSuite
## 검증대기열
## 검증되지 않은 아이디어
## 검증방법론
## 검증하기전
## 검증_v2
####### Verification
````md
## Verification
```
## 검증
````
   ~~~bash
# Validation
   ~~~
EOF
run 1 doctor "$project" --json
jq -e '.verification.headings == [] and .gaps == ["verification"]' "$TEST_ROOT/output" >/dev/null || fail 'an example counted as guidance'
printf '  ### VaLiDaTiOn (CI)\r\n' >> "$project/AGENTS.md"
run 0 doctor "$project" --json
jq -e '.verification.headings == ["AGENTS.md"] and .gaps == []' "$TEST_ROOT/output" >/dev/null || fail 'real verification heading missed'
for heading in '## 검증' '## 검증 방법' '## 검증(CI)' '### 검증·배포' '## 검증: 로컬' \
               '## 검증방법' '## 검증하기' '### 검증ㆍ배포' '## 검증（CI）' '## 검증：로컬'; do
  printf '%s\n' "$heading" > "$project/AGENTS.md"
  run 0 doctor "$project" --json
  jq -e '.verification.headings == ["AGENTS.md"] and .gaps == []' "$TEST_ROOT/output" >/dev/null || fail "missed $heading"
done

echo 'scenario: selected documentation must be present, local and outside managed roots'
custom="$TEST_ROOT/custom"
mkdir -p "$custom/docs/설계 문서"
printf '# Verification\n' > "$custom/AGENTS.md"
printf 'PRIVATE_CUSTOM_TEXT\n' > "$custom/docs/설계 문서/책임.md"
ln -s "$custom/docs/설계 문서" "$custom/docs/linked"
ln -s "$custom/docs/설계 문서/책임.md" "$custom/linked.md"
mkfifo "$custom/pipe.md"
run 1 doctor "$custom" --json
jq -e '.gaps == ["context"] and .selectedContext == null' "$TEST_ROOT/output" >/dev/null || fail 'unexpected default context'
run 0 doctor "$custom" --context 'docs/설계 문서/책임.md' --json --check-placeholders
jq -e '.selectedContext == "document" and .gaps == [] and .context == []' "$TEST_ROOT/output" >/dev/null || fail 'local document unrecognized'
! grep -Eq 'PRIVATE_CUSTOM_TEXT|설계 문서|책임.md' "$TEST_ROOT/output" || fail 'selected path or contents leaked'
run 0 doctor "$custom" --json --context 'docs/설계 문서'
jq -e '.selectedContext == "directory"' "$TEST_ROOT/output" >/dev/null || fail 'local directory unrecognized'
mkdir "$custom/.ai-context"
for path in 'docs/linked/책임.md' linked.md; do
  run 1 doctor "$custom" --context "$path" --json
  jq -e '.selectedContext == "link" and .gaps == ["context"]' "$TEST_ROOT/output" >/dev/null || fail 'link or alternate context accepted'
done
run 0 inspect "$custom" --context missing.md --json
jq -e '.selectedContext == "missing" and .gaps == ["context"]' "$TEST_ROOT/output" >/dev/null || fail 'wrong missing context status'
run 1 doctor "$custom" --context pipe.md --json
jq -e '.selectedContext == "unsupported"' "$TEST_ROOT/output" >/dev/null || fail 'special file counted as documentation'
for path in '' /tmp . .. 'docs/../AGENTS.md' 'docs//context' .GiT/objects .agents/skills $'docs/\nnotes.md'; do
  run 1 doctor "$custom" --json --context "$path"
done
run 1 doctor "$custom" --context
run 1 inspect "$custom" --context docs --context docs
run 1 init "$custom" --context docs --apply

echo 'scenario: only actual missing evidence prints a gap and paths remain local'
printf '{"scripts":{}}\n' > "$custom/package.json"
run 0 doctor "$custom"
! grep -q '^gap:' "$TEST_ROOT/output" || fail 'a valid heading still printed a gap'
(
  cd "$TEST_ROOT"
  mkdir ./- shadow shadow/custom
  export CDPATH="$TEST_ROOT/shadow"
  run 0 doctor custom --json
  jq -se 'length == 1 and .[0].gaps == []' "$TEST_ROOT/output" >/dev/null || fail 'CDPATH redirected inspection'
  run 1 inspect - --json
  run 0 inspect ./- --json
  jq -se 'length == 1 and .[0].gaps == ["context","instructions","verification"]' "$TEST_ROOT/output" >/dev/null ||
    fail 'dash path redirected inspection'
)

echo 'All project readiness scenarios passed.'
