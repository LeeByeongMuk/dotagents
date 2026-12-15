#!/usr/bin/env bash

# An omitted selector requests the whole batch. A missing or empty value for
# an explicit selector (e.g. --case "$CASE") must never do so by accident.
require_eval_value() {
  [[ $# -ge 2 && -n "$2" && "$2" != --* && "$2" != -h ]] || fail "$1 requires a value"
}

validate_eval_effort() {
  if [[ "$PROVIDER" == claude ]]; then
    [[ "$EFFORT" =~ ^(low|medium|high|xhigh|max)$ ]] || fail "Claude --effort must be low, medium, high, xhigh, or max"
  else
    [[ "$EFFORT" =~ ^(none|low|medium|high|xhigh|max|ultra)$ ]] || fail "Codex --effort must be none, low, medium, high, xhigh, max, or ultra"
  fi
}
