#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd -P)"
failures=0

ok() { echo "ok: $*"; }
bad() { echo "error: $*" >&2; failures=$((failures + 1)); }

for tool in rg jq; do
  command -v "$tool" >/dev/null 2>&1 || { echo "error: $tool is required; run ./tooling/scripts/doctor.sh or make deps" >&2; exit 1; }
done

required=(
  AGENTS.md README.md LICENSE .gitignore dotagents.toml Makefile
  agents/README.md
  agents/rules/coding.md agents/rules/git.md
  agents/rules/security.md agents/rules/workflow.md agents/rules/documentation.md
  agents/workflows/README.md
  agents/workflows/product-development/WORKFLOW.md
  agents/hooks/README.md
  agents/hooks/commit-message/check.sh
  agents/hooks/commit-message/pre-tool-use.sh
  agents/hooks/commit-message/commit-msg
  agents/skills/README.md
  agents/skills/owned/README.md
  agents/skills/owned/product-development-workflow/SKILL.md
  agents/skills/owned/product-development-workflow/agents/openai.yaml
  agents/skills/owned/product-development-workflow/references/brief-template.md
  agents/skills/owned/product-development-workflow/references/codex-cli.md
  agents/skills/owned/product-development-workflow/references/claude-code.md
  agents/skills/owned/product-development-workflow/references/model-fit.md
  agents/skills/owned/fsd-refactor/SKILL.md
  agents/skills/owned/fsd-refactor/agents/openai.yaml
  agents/skills/owned/dotagents-promote/SKILL.md
  agents/skills/owned/dotagents-promote/agents/openai.yaml
  agents/skills/owned/dotagents-promote/scripts/resolve-source.sh
  agents/skills/owned/usage-guide/SKILL.md
  agents/skills/owned/usage-guide/agents/openai.yaml
  agents/skills/owned/usage-guide/assets/guide.css
  agents/skills/owned/usage-guide/assets/skeleton.html
  agents/skills/owned/usage-guide/scripts/render.sh
  agents/skills/owned/usage-guide/scripts/inline_assets.py
  agents/skills/owned/repo-activity-review/SKILL.md
  agents/skills/owned/repo-activity-review/references/recurring.md
  agents/skills/owned/repo-activity-review/scripts/branch_activity.py
  tooling/tests/branch_activity_test.sh
  agents/skills/owned/repo-activity-review/agents/openai.yaml
  agents/skills/owned/next-work/SKILL.md
  agents/skills/owned/next-work/agents/openai.yaml
  agents/skills/owned/session-handoff/SKILL.md
  agents/skills/owned/session-handoff/agents/openai.yaml
  agents/skills/owned/delegate-task/SKILL.md
  agents/skills/owned/delegate-task/agents/openai.yaml
  agents/skills/owned/delegate-task/references/herdr.md
  agents/skills/owned/delegate-task/scripts/herdr_delegate.py
  tooling/tests/delegate_task_test.sh
  agents/profiles/README.md
  agents/integrations/README.md
  agents/integrations/skills/modern-web-guidance/README.md
  agents/integrations/skills/modern-web-guidance/run.sh
  agents/adapters/claude/CLAUDE.md agents/adapters/codex/AGENTS.md
  agents/adapters/codex/hooks.json agents/adapters/codex/models.toml
  tooling/scripts/codex-model.py tooling/tests/codex_model_test.sh
  agents/adapters/gemini/GEMINI.md agents/registry/README.md
  agents/registry/skills.toml agents/registry/mcp.toml agents/registry/hooks.toml
  agents/registry/plugins.toml agents/registry/sources.lock
  tooling/scripts/install.sh tooling/scripts/uninstall.sh tooling/scripts/check.sh
  tooling/scripts/install_choices.py tooling/scripts/install_menu.py
  tooling/scripts/install_files.py tooling/scripts/install_merge.py tooling/scripts/install_extras.py
  tooling/tests/install_menu_test.sh tooling/tests/install_menu_test.py
  tooling/tests/install_files_test.sh tooling/tests/install_merge_test.sh
  tooling/tests/install_extras_test.sh tooling/tests/install_extras_test.py
  tooling/scripts/build.sh
  tooling/scripts/check-sources.sh
  tooling/scripts/doctor.sh
  tooling/scripts/mcp-servers.sh tooling/scripts/mcp_servers.py
  tooling/scripts/external_skills.py
  tooling/tests/mcp_servers_test.sh
  tooling/scripts/lib/owned-skills.sh
  tooling/scripts/project.sh
  tooling/scripts/lib/project-evidence.sh
  tooling/tests/project_test.sh
  tooling/scripts/lib/install-layout.sh
  agents/adapters/claude/hooks.example.json
  tooling/tests/managed_install_test.sh
  tooling/scripts/check-owned-skills.sh
  tooling/tests/owned_skills_test.sh
  agents/templates/generic/AGENTS.md agents/templates/nextjs/AGENTS.md
  agents/templates/context-docs/README.md agents/templates/context-docs/domain-overview.md
  agents/templates/context-docs/interface-contract.md agents/templates/context-docs/integration-map.md
  tooling/tests/install_test.sh tooling/tests/structure_test.sh
  tooling/tests/eval_test.sh
  tooling/tests/work_selection_test.sh
  tooling/tests/model_fit_test.sh
  tooling/tests/sources_test.sh
  tooling/tests/modern_web_guidance_test.sh
  tooling/tests/hooks_test.sh
  tooling/tests/build_test.sh
  tooling/evals/lib/arguments.sh
  tooling/evals/lib/output.sh
  tooling/evals/work-selection/README.md
  tooling/evals/work-selection/cases.json
  tooling/evals/work-selection/evaluate.py
  tooling/evals/product-development/README.md
  tooling/evals/product-development/case-contract.jq
  tooling/evals/product-development/cases.json
  tooling/evals/product-development/decision.schema.json
  tooling/evals/product-development/routing-prompt.md
  tooling/evals/commit-message/README.md
  tooling/evals/commit-message/cases.json
  tooling/evals/commit-message/message.schema.json
  tooling/evals/commit-message/prompt.md
  tooling/evals/commit-message/run.sh
  tooling/evals/product-development/run.sh
  tooling/evals/product-development/score.sh
  tooling/evals/product-development/behavior.sh
  tooling/evals/product-development/behavior/scenarios.json
  tooling/evals/product-development/behavior/decision.schema.json
  tooling/evals/product-development/behavior/prompt.md
  tooling/evals/product-development/fixtures/codex.jsonl
  tooling/evals/product-development/fixtures/claude.jsonl
  tooling/README.md
  docs/README.md
  docs/decisions/README.md
  docs/designs/product-development-workflow.md
  docs/evals/product-development-workflow-model-behavior.md
  docs/evals/product-development-workflow-model-fit.md
  docs/decisions/0001-living-context-docs.md
  docs/decisions/0002-rule-authoring-criterion.md
  docs/decisions/0003-generated-host-entry-points.md
  dist/README.md
  dist/claude/CLAUDE.md dist/codex/AGENTS.md dist/gemini/GEMINI.md
)
for path in "${required[@]}"; do
  [[ -f "$REPO_ROOT/$path" ]] || bad "missing required file: $path"
done
[[ "$failures" -eq 0 ]] && ok "required files exist"

broken="$(find "$REPO_ROOT" -path "$REPO_ROOT/.git" -prune -o -type l ! -exec test -e {} \; -print)"
if [[ -n "$broken" ]]; then
  bad "broken symbolic link(s) found"
else
  ok "no broken symbolic links"
fi

for script in "$REPO_ROOT"/tooling/scripts/*.sh "$REPO_ROOT"/tooling/scripts/lib/*.sh "$REPO_ROOT"/tooling/tests/*.sh "$REPO_ROOT"/tooling/evals/{lib,commit-message,product-development}/*.sh; do
  bash -n "$script" || bad "shell syntax failed: ${script#"$REPO_ROOT/"}"
done
ok "shell syntax"

if "$REPO_ROOT/tooling/scripts/build.sh" --check >/dev/null 2>&1; then
  ok "generated host files are current"
else
  bad "generated host files are out of date; run make build"
fi

for test_script in "$REPO_ROOT"/tooling/tests/*_test.sh; do
  test_name="$(basename "$test_script" _test.sh)"
  if "$test_script" >/dev/null; then
    ok "test: $test_name"
  else
    bad "test failed: $test_name"
  fi
done

hardcoded="$(rg -l --fixed-strings "$REPO_ROOT" "$REPO_ROOT" -g '!README.md' -g '!tooling/scripts/check.sh' -g '!.git/**' || true)"
if [[ -n "$hardcoded" ]]; then
  bad "repository absolute path is hardcoded outside README"
else
  ok "no repository absolute path hardcoding"
fi

suspicious_files="$(find "$REPO_ROOT" -path "$REPO_ROOT/.git" -prune -o -type f \( -name '.env' -o -name 'auth.json' -o -name 'credentials.json' -o -name 'cookies.json' -o -name '*.pem' -o -name '*.key' -o -name '*.p12' \) -print)"
if [[ -n "$suspicious_files" ]]; then
  bad "suspicious secret-bearing filename(s) found"
else
  ok "no suspicious secret-bearing files"
fi

secret_hits="$(rg -l --hidden -g '!.git/**' -g '!tooling/scripts/check.sh' -g '!README.md' -g '!*.example.*' '(sk-[A-Za-z0-9_-]{20,}|gh[pousr]_[A-Za-z0-9]{20,}|AKIA[0-9A-Z]{16}|-----BEGIN (RSA |EC |OPENSSH )?PRIVATE KEY-----)' "$REPO_ROOT" || true)"
if [[ -n "$secret_hits" ]]; then
  bad "possible secret pattern found (values suppressed)"
else
  ok "no likely secret values"
fi

duplicate=0
for adapter in "$REPO_ROOT/agents/adapters/claude/CLAUDE.md" "$REPO_ROOT/agents/adapters/codex/AGENTS.md" "$REPO_ROOT/agents/adapters/gemini/GEMINI.md"; do
  for rule in "$REPO_ROOT"/agents/rules/*.md; do
    first_rule="$(sed -n '3p' "$rule")"
    if [[ -n "$first_rule" ]] && grep -Fq -- "$first_rule" "$adapter"; then
      duplicate=1
    fi
  done
done
if [[ "$duplicate" -eq 1 ]]; then
  bad "common rule text appears copied into a tool adapter"
else
  ok "tool adapters remain thin"
fi

dry_home="$(mktemp -d "${TMPDIR:-/tmp}/dotagents-check.XXXXXX")"
trap 'rm -r "$dry_home"' EXIT
if DOTAGENTS_HOME="$dry_home" XDG_STATE_HOME="$dry_home/state" "$REPO_ROOT/tooling/scripts/install.sh" --dry-run --global >/dev/null; then
  ok "install dry-run"
else
  bad "install dry-run failed"
fi

if [[ "$failures" -gt 0 ]]; then
  echo "$failures check(s) failed." >&2
  exit 1
fi
echo "All checks passed."
