#!/usr/bin/env bash

set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
# Both adapters share the detection logic; run every case against each.
HOOKS=("$ROOT/hooks/codex/handoff-reminder.sh" "$ROOT/hooks/claude/handoff-reminder.sh")
TMP=$(mktemp -d)
PASS=0
FAIL=0

cleanup() { rm -rf "$TMP"; }
trap cleanup EXIT

run() {
  local name="$1" source="$2" current="$3" cwd="$4" expected="$5"
  local input out
  input=$(jq -nc --arg source "$source" --arg transcript "$current" --arg cwd "$cwd" \
    '{source:$source, transcript_path:$transcript, cwd:$cwd}')
  out=$(printf '%s\n' "$input" | bash "$HOOK")
  if [[ "$out" == *"$expected"* ]]; then
    echo "  ✅ $name"; PASS=$((PASS+1))
  else
    echo "  ❌ $name"; FAIL=$((FAIL+1))
  fi
}

run_empty() {
  local name="$1" source="$2" current="$3" cwd="$4" input out
  input=$(jq -nc --arg source "$source" --arg transcript "$current" --arg cwd "$cwd" \
    '{source:$source, transcript_path:$transcript, cwd:$cwd}')
  out=$(printf '%s\n' "$input" | bash "$HOOK")
  if [[ -z "$out" ]]; then
    echo "  ✅ $name"; PASS=$((PASS+1))
  else
    echo "  ❌ $name"; FAIL=$((FAIL+1))
  fi
}

SESSIONS="$TMP/sessions"; PROJECT="$TMP/project"
mkdir -p "$SESSIONS" "$PROJECT"
PREV="$SESSIONS/previous.jsonl"; CURRENT="$SESSIONS/current.jsonl"
for _ in $(seq 1 50); do echo '{}'; done > "$PREV"
echo '{}' > "$CURRENT"

for HOOK in "${HOOKS[@]}"; do
echo "handoff-reminder tests: ${HOOK#$ROOT/}"
touch -r "$PREV" "$PROJECT/handoff-feature.md"
run "fresh handoff is injected" "clear" "$CURRENT" "$PROJECT" "fresh handoff exists"
run_empty "non-clear does nothing" "startup" "$CURRENT" "$PROJECT"
rm "$PROJECT/handoff-feature.md"
run "missing handoff offers options" "clear" "$CURRENT" "$PROJECT" "High fidelity"

# /handoff writes into an existing plan instead of a separate file.
mkdir -p "$PROJECT/.claudedocs"
printf '# Plan\n\n## Goal\nx\n' > "$PROJECT/.claudedocs/plan-feature.md"
touch -r "$PREV" "$PROJECT/.claudedocs/plan-feature.md"
run "plan without a Handoff section is not a handoff" "clear" "$CURRENT" "$PROJECT" "High fidelity"
printf '\n## Handoff\n### Next Step\n- y\n' >> "$PROJECT/.claudedocs/plan-feature.md"
touch -r "$PREV" "$PROJECT/.claudedocs/plan-feature.md"
run "plan with a Handoff section is injected" "clear" "$CURRENT" "$PROJECT" "fresh handoff exists: $PROJECT/.claudedocs/plan-feature.md"
touch -t 202001010000 "$PROJECT/.claudedocs/plan-feature.md"
run "stale plan Handoff is not fresh" "clear" "$CURRENT" "$PROJECT" "High fidelity"
rm -rf "$PROJECT/.claudedocs"
done

echo "PASS=$PASS FAIL=$FAIL"
[[ "$FAIL" == 0 ]]
