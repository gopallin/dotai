#!/usr/bin/env bash

# The ctx segment must show ONE ratio. Since Claude Code 2.1.336
# `used_percentage` is a share of the auto-compact window, not of
# `context_window_size`, and the line once read "337k/1000k 84%": a token
# count over one denominator beside a percentage over another. The rule these
# assertions hold is that tokens / shown-denominator agrees with the shown
# percentage — so they fail if the denominator goes back to the full window.

set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SL="$ROOT/statusline/claude/statusline.sh"

PASS=0
FAIL=0
ok()  { PASS=$((PASS+1)); }
bad() { FAIL=$((FAIL+1)); echo "❌ $1" >&2; }

# run <used_pct|null> <total_input_tokens> <window> → status line, colours stripped
run() {
  jq -cn --argjson p "$1" --argjson t "$2" --argjson w "$3" \
    '{model:{display_name:"M"},
      context_window:{used_percentage:$p,total_input_tokens:$t,context_window_size:$w}}' \
    | bash "$SL" | sed $'s/\x1b\\[[0-9;]*m//g'
}

expect() {
  local label=$1 want=$2 out=$3
  case "$out" in
    *"$want"*) ok ;;
    *) bad "$label: wanted '$want' in '$out'" ;;
  esac
}

# The reported case: 84% of the auto-compact window, 1M real window.
out=$(run 84 337000 1000000)
expect "auto-compact denominator" "337k/401k 84%" "$out"
case "$out" in *1000k*) bad "full window still shown beside an auto-compact percentage: $out" ;; *) ok ;; esac

# Auto-compact off: the percentage IS of the real window, so that is the denominator.
expect "auto-compact off" "337k/1000k 34%" "$(run 33.7 337000 1000000)"

# A rounded-down percentage must not derive a denominator above the real window.
expect "clamped to the real window" "199k/200k 99%" "$(run 99 199400 200000)"

# Nothing to derive from: fall back to the real window, never divide by zero.
expect "zero percent" "0/200k 0%" "$(run 0 0 200000)"

# Before the first API call the percentage is null.
expect "null percentage" "ctx [░░░░░░░░] —" "$(run null 0 200000)"

echo "statusline: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
