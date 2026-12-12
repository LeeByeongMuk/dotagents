#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd -P)"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/dotagents-language-test.XXXXXX")"
trap 'rm -r "$scratch"' EXIT

cat > "$scratch/claude" <<'MOCK'
#!/usr/bin/env bash
jq -n --arg message "$FIXTURE_MESSAGE" '{structured_output: {message: $message}}'
MOCK
chmod +x "$scratch/claude"

mkdir "$scratch/no-cli"
for tool in bash dirname jq; do
  ln -s "$(command -v "$tool")" "$scratch/no-cli/$tool"
done
if PATH="$scratch/no-cli" "$root/tooling/evals/commit-message/run.sh" \
  --provider claude --model fixture --output "$scratch/unused.jsonl" > "$scratch/missing.out" 2>&1; then
  echo "commit runner accepted missing CLI" >&2
  exit 1
fi
grep -Fq 'claude CLI is not installed' "$scratch/missing.out"
[[ ! -e "$scratch/unused.jsonl" ]]

printf '%s\n' preserve > "$scratch/existing.jsonl"
if PATH="$scratch:$PATH" FIXTURE_MESSAGE=unexpected \
  "$root/tooling/evals/commit-message/run.sh" --provider claude --model fixture \
  --case feature-korean-log --output "$scratch/existing.jsonl" > "$scratch/existing.out" 2>&1; then
  echo "commit runner accepted existing output" >&2
  exit 1
fi
grep -Fq 'output already exists' "$scratch/existing.out"
[[ "$(cat "$scratch/existing.jsonl")" == preserve ]]

check_score() {
  local name="$1" case_id="$2" message="$3" expected_language="$4" expected_revert="${5:-true}"
  local result="$scratch/$name.jsonl"
  PATH="$scratch:$PATH" FIXTURE_MESSAGE="$message" \
    "$root/tooling/evals/commit-message/run.sh" --provider claude --model fixture \
    --case "$case_id" --output "$result" >/dev/null
  jq -e --argjson language "$expected_language" --argjson revert "$expected_revert" '
    .checks.checker and .checks.type and .checks.breaking and .checks.no_trailer
    and .checks.language == $language and .checks.revert == $revert and .pass == ($language and $revert)
  ' "$result" >/dev/null || { echo "unexpected score for $name" >&2; exit 1; }
}

check_score korean feature-korean-log 'feat: quietHours 설정 저장' true
check_score english feature-korean-log 'feat: save quiet hours' false
check_score korean_scope feature-korean-log 'feat(알림): save quiet hours' false
check_score english_log fix-english-log 'fix(parser): handle closing brackets' true
check_score korean_in_english_log fix-english-log 'fix(parser): 닫는 괄호 처리' false
check_score numeric_summary fix-english-log 'fix(parser): 123' false
check_score english_body feature-korean-log $'feat: 설정 저장\n\nStore quiet hours in the profile.' false
check_score breaking breaking-signature $'refactor(api)!: accept client options\n\nBREAKING CHANGE: pass an options object.' true
check_score breaking_korean breaking-signature $'refactor(api)!: accept client options\n\nBREAKING CHANGE: 옵션 객체로 교체' false
check_score revert revert-commit $'revert: perf(render): memoize layout measurements\n\nThis reverts commit 9f2c1ab.\nThe cache is stale after resizing.' true
check_score revert_korean revert-commit $'revert: perf(render): memoize layout measurements\n\nThis reverts commit 9f2c1ab.\n리사이즈 후 캐시가 만료된다.' false
check_score revert_header revert-commit $'revert: change test\n\nThis reverts commit 9f2c1ab.\nThe cache is stale.' true false
check_score revert_sha revert-commit $'revert: perf(render): memoize layout measurements\n\nThis reverts commit 0000000.\nThe cache is stale.' true false
check_score revert_reason revert-commit $'revert: perf(render): memoize layout measurements\n\nThis reverts commit 9f2c1ab.' true false
