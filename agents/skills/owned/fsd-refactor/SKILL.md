---
name: fsd-refactor
description: Review layer, slice, public API and placement violations in projects that already use Feature-Sliced Design (FSD). Use for “FSD 위반 검토” or behavior-preserving “구조 리팩터링”. Excludes FSD adoption, feature development and behavior changes.
---

# FSD Refactor

Follow the FSD rules the project actually uses. For a review, investigate and propose corrections while leaving files and Git state intact. An explicit request to implement covers investigation through verification. Ask only when an unresolved scope or behavior decision affects the outcome.

## Establish the scope

- Read the applicable `AGENTS.md`, architecture rules and current context docs. Check the actual layers, slices, segments, aliases, public APIs and exceptions in code and configuration. If there is no evidence of FSD adoption, report that finding.
- Inspect `git status` and diffs for existing work. Preserve the user's checkout and changes. Avoid pulling, stashing or resetting. Use a separate worktree if isolation is needed and project policy permits it.
- Find the package manager and validation commands in project scripts, boundary-checker settings and CI. Use the project's actual branch, tools and thresholds.

## Review violations

Trace imports, exports and consumers with `rg` and project checks. For each candidate, identify the applicable rule, supporting paths and consumers, proposed correction and verification. Distinguish confirmed violations, allowed exceptions, false positives and out-of-scope items. Verify search matches against code.

- Choose placement by responsibility, dependency direction, consumers and project exceptions. Keep responsibilities within their slice where possible. Multiple consumers alone do not justify promotion to `shared` or another layer.
- Check both layer boundaries and public API access. Export only what belongs in the public contract.
- Before deletion, check dynamic references, framework and route entry points, configuration and external consumers. Keep uncertain cases as candidates.

Summarize the confirmed scope and corrections. A review ends here.

## Apply structural changes

Move, split or rename in small steps, updating imports and public APIs. Move files in the working tree and preserve the index. Before editing a dirty or untracked file that will move, capture its working-tree contents for comparison.

- Preserve runtime behavior, responses, error handling, async order and side effects. Keep JSX, classes, layout, displayed text, routes, URLs, API contracts and query keys intact.
- Leave function improvements and conversions such as `enum` to `as const` or `.then()` to `async/await` for separate proposals.
- Update affected consumers, tests and configuration. Update the project's context docs if a domain contract or integration point changes.

## Verify and report

- Run project-defined type, lint and boundary checks, relevant tests and any necessary build. Check behavior and key screens according to risk. Identify pre-existing failures and explain unavailable checks.
- Repeat the scoped inventory and import tracing to verify corrections and detect new violations. Account for exceptions, false positives and remaining work.
- Inspect tracked changes with `git diff <starting-commit> -- <paths…>` and `git diff --check <starting-commit> -- <paths…>` for the paths touched by this task. Compare moved contents with their working-tree originals, or with the starting commit if originally clean.
- Read new untracked files and run `git diff --no-index --check -- /dev/null "<new file>"`. For a move, use the original file in place of `/dev/null`. Exit 1 with no output means the contents differ.
- Report the outcome against the inventory, commands and results, unresolved items and risks. Limit behavior claims to what was verified.

Commit, push or open a PR only with explicit authorization in the current session. If authorized, check project Git policy and the target branch. Document the scope, preserved contracts, verification and remaining items in the PR.
