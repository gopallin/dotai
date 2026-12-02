#!/usr/bin/env bash
#
# skill-probe.test.sh — pins the rename of `ship` → `deliver` and the two
# mechanisms that came with it.
#
# 2026-12-02: Claude Code 2.1.330 reserves `ship` / `ship-local` / `steward`
# for bundled skills and does not load a user skill with one of those names.
# dotai's `ship` was installed correctly and was dead; /ship ran the built-in.
#
# What this suite pins:
#   1. skill-probe.sh names a dotai skill or command the CLI did not load, and
#      says nothing is wrong only when every one of them is listed.
#   2. "Could not verify" is a third outcome. An unparsable or empty answer must
#      never read as a pass — that would be the inert check this repo keeps
#      shipping — and never as a collision either.
#   3. The probe always exits 0: it reports, the owner decides.
#   4. The retired `ship` directory is removed from all three skills roots, but
#      ONLY when it is dotai's. A different skill at the same path survives.
#   5. Nothing installed still tells anyone to type /ship.
#
# No test here calls the real CLI: the probe reads DOTAI_SKILL_PROBE_JSON.

set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PROBE="$ROOT/scripts/claude/skill-probe.sh"
PASS=0
FAIL=0

ok()  { PASS=$((PASS + 1)); }
bad() { FAIL=$((FAIL + 1)); echo "FAIL: $*" >&2; }

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

SKILLS=()
for d in "$ROOT/skills"/*/; do
  [ -f "$d/SKILL.md" ] && SKILLS+=("$(basename "$d")")
done
COMMANDS=()
for f in "$ROOT/commands"/*.md; do
  [ -f "$f" ] && COMMANDS+=("$(basename "$f" .md)")
done

# init_record <skills…> -- <commands…>  → one stream-json init line
init_record() {
  local s=() c=() seen=0 a
  for a in "$@"; do
    if [ "$a" = "--" ]; then seen=1; continue; fi
    if [ "$seen" -eq 0 ]; then s+=("$a"); else c+=("$a"); fi
  done
  jq -n -c \
    --argjson skills "$(printf '%s\n' ${s[@]+"${s[@]}"} | jq -R . | jq -s 'map(select(. != ""))')" \
    --argjson cmds   "$(printf '%s\n' ${c[@]+"${c[@]}"} | jq -R . | jq -s 'map(select(. != ""))')" \
    '{type:"system", subtype:"init", claude_code_version:"9.9.9", skills:$skills, slash_commands:$cmds}'
}

run_probe() {   # run_probe <fixture file> → prints output, sets RC
  OUT=$(DOTAI_SKILL_PROBE_JSON="$1" bash "$PROBE" 2>&1)
  RC=$?
}

# ── 1. Everything loaded → says so, names nothing ────────────────────────────

init_record "${SKILLS[@]}" extra-bundled -- "${COMMANDS[@]}" "${SKILLS[@]}" help > "$TMP/all.jsonl"
run_probe "$TMP/all.jsonl"
[ "$RC" -eq 0 ] && ok || bad "probe exited $RC with everything loaded"
printf '%s' "$OUT" | grep -q '✅ Claude Code 9.9.9 loaded all' && ok \
  || bad "probe did not confirm a fully loaded set: $OUT"
printf '%s' "$OUT" | grep -q 'NOT LOADED' && bad "probe reported a miss when nothing was missing" || ok

# ── 2. The 2026-12-02 shape: one skill absent, a look-alike listed ───────────
#
# `deliver` is dropped and `deliver-local` listed in its place — exactly how
# `ship` vanished while `ship-local` appeared. A substring match would pass it.

OTHERS=()
for s in "${SKILLS[@]}"; do [ "$s" = "deliver" ] || OTHERS+=("$s"); done
init_record "${OTHERS[@]}" deliver-local -- "${COMMANDS[@]}" deliver-local > "$TMP/shadowed.jsonl"
run_probe "$TMP/shadowed.jsonl"
[ "$RC" -eq 0 ] && ok || bad "probe exited $RC on a shadowed skill — it must only report"
printf '%s' "$OUT" | grep -q 'NOT LOADED' && ok || bad "probe missed a shadowed skill: $OUT"
printf '%s' "$OUT" | grep -Eq '^ +/deliver +\(skill\)$' && ok \
  || bad "probe did not name /deliver as the unloaded skill: $OUT"
printf '%s' "$OUT" | grep -q '✅ Claude Code' && bad "probe printed a pass alongside a miss" || ok
# Only the missing one is named — a warning that lists everything gets ignored.
[ "$(printf '%s\n' "$OUT" | grep -Ec '^ +/[a-z-]+ +\((skill|command)\)$')" = "1" ] && ok \
  || bad "probe named more than the one unloaded skill: $OUT"

# ── 3. A missing COMMAND is named as a command ───────────────────────────────

REST=()
for c in "${COMMANDS[@]}"; do [ "$c" = "plan" ] || REST+=("$c"); done
init_record "${SKILLS[@]}" -- "${REST[@]}" > "$TMP/nocmd.jsonl"
run_probe "$TMP/nocmd.jsonl"
printf '%s' "$OUT" | grep -Eq '^ +/plan +\(command\)$' && ok \
  || bad "probe did not name /plan as an unloaded command: $OUT"

# ── 4. "Could not verify" is neither a pass nor a collision ──────────────────

unverified_case() {   # unverified_case <label> <fixture>
  run_probe "$2"
  [ "$RC" -eq 0 ] && ok || bad "$1: probe exited $RC"
  printf '%s' "$OUT" | grep -q 'Could not verify' && ok || bad "$1: no 'Could not verify' line: $OUT"
  printf '%s' "$OUT" | grep -q 'This is NOT a pass' && ok || bad "$1: did not say it is not a pass"
  printf '%s' "$OUT" | grep -q '✅' && bad "$1: printed a pass it could not have checked" || ok
  printf '%s' "$OUT" | grep -q 'NOT LOADED' && bad "$1: reported a collision it could not have seen" || ok
}

: > "$TMP/empty.jsonl"
unverified_case "empty output" "$TMP/empty.jsonl"

printf 'Error: not logged in\nrun /login\n' > "$TMP/garbage.jsonl"
unverified_case "non-JSON output" "$TMP/garbage.jsonl"

# The format changed: an init record with no arrays must not be read as "zero
# skills loaded, so all of them collide".
printf '%s\n' '{"type":"system","subtype":"init","claude_code_version":"9.9.9"}' > "$TMP/noarrays.jsonl"
unverified_case "init without arrays" "$TMP/noarrays.jsonl"

printf '%s\n' '{"type":"result","subtype":"success"}' > "$TMP/noinit.jsonl"
unverified_case "no init record" "$TMP/noinit.jsonl"

unverified_case "missing fixture" "$TMP/does-not-exist.jsonl"

# A warning line before the init record must not hide it.
{ printf 'warning: something on stderr leaked\n'; cat "$TMP/all.jsonl"; } > "$TMP/noisy.jsonl"
run_probe "$TMP/noisy.jsonl"
printf '%s' "$OUT" | grep -q '✅ Claude Code 9.9.9 loaded all' && ok \
  || bad "a non-JSON line before the init record broke the parse: $OUT"

# ── 5. The probe is wired where it runs, and only there ──────────────────────

grep -q 'scripts/claude/skill-probe.sh\|claude/skill-probe\.sh' "$ROOT/install.sh" && ok \
  || bad "install.sh does not run the skill probe after the Claude install"
# In the sub-installer it would make a real CLI call on every test run.
grep -q 'skill-probe' "$ROOT/scripts/claude/install.sh" \
  && bad "scripts/claude/install.sh calls skill-probe — the suites run it directly, with a real CLI on PATH" || ok
# Claude Code only: no verified machine-readable listing exists for the others.
for cli in codex agy; do
  [ -e "$ROOT/scripts/$cli/skill-probe.sh" ] \
    && bad "scripts/$cli/skill-probe.sh exists — there is no verified listing to read there" || ok
done
# Reporting only: the probe must not be able to change anything.
grep -Eq '(^|[^#]*[[:space:]])(rm|mv|cp|sed -i|tee)[[:space:]]|>[[:space:]]*"?\$HOME' "$PROBE" \
  && bad "skill-probe.sh contains a write — it must only report" || ok

# ── 6. The retired `ship` skill is removed, but only when it is dotai's ──────

# Every description dotai ever shipped for it began this way and named /ship.
OLD_DOTAI='---
name: ship
description: Run full test suite, execute L1/L2/L3 simulated code review, commit changes, push feature branch, and create a GitLab Merge Request via API. Trigger when user says "ship it", "test and push", "open MR", or uses /ship.
---
# Ship Workflow'

NOT_DOTAI='---
name: ship
description: Pack an order and print its shipping label.
---
# Someone else'"'"'s ship'

roots_for() {   # roots_for <home> → the three skills roots
  printf '%s\n' "$1/.claude/skills" "$1/.codex/skills" "$1/.gemini/config/skills"
}

seed_home() {   # seed_home <home> <SKILL.md body>
  mkdir -p "$1/.codex" "$1/.gemini/antigravity-cli"
  printf '[tui]\nanimations = false\n' > "$1/.codex/config.toml"
  echo '{}' > "$1/.gemini/antigravity-cli/settings.json"
  local r
  while IFS= read -r r; do
    mkdir -p "$r/ship"
    printf '%s\n' "$2" > "$r/ship/SKILL.md"
  done < <(roots_for "$1")
}

install_all() {   # install_all <home> → combined output
  local cli
  for cli in claude codex agy; do
    HOME="$1" bash "$ROOT/scripts/$cli/install.sh" 2>&1 || echo "INSTALLER_FAILED $cli"
  done
}

H1="$TMP/home-dotai"
seed_home "$H1" "$OLD_DOTAI"
OUT=$(install_all "$H1")
printf '%s' "$OUT" | grep -q 'INSTALLER_FAILED' && bad "an installer failed during cleanup: $OUT" || ok
while IFS= read -r r; do
  [ ! -e "$r/ship" ] && ok || bad "dotai's retired ship skill is still installed at $r/ship"
  [ -f "$r/deliver/SKILL.md" ] && ok || bad "deliver skill not installed at $r/deliver"
  grep -Fqx 'name: deliver' "$r/deliver/SKILL.md" 2>/dev/null && ok \
    || bad "$r/deliver/SKILL.md does not declare 'name: deliver'"
done < <(roots_for "$H1")
[ "$(printf '%s\n' "$OUT" | grep -c 'removed retired /ship skill')" = "3" ] && ok \
  || bad "expected three 'removed retired /ship skill' lines, one per CLI: $OUT"

# Idempotent: a second run has nothing to remove and says nothing about it.
OUT=$(install_all "$H1")
printf '%s' "$OUT" | grep -q 'retired /ship\|kept .*ship' && bad "second install still talks about ship: $OUT" || ok

H2="$TMP/home-foreign"
seed_home "$H2" "$NOT_DOTAI"
OUT=$(install_all "$H2")
while IFS= read -r r; do
  grep -q 'shipping label' "$r/ship/SKILL.md" 2>/dev/null && ok \
    || bad "a ship skill that is NOT dotai's was deleted or altered at $r/ship"
done < <(roots_for "$H2")
[ "$(printf '%s\n' "$OUT" | grep -c 'kept .*/ship — it is not dotai')" = "3" ] && ok \
  || bad "expected three 'kept …/ship' lines for a foreign skill: $OUT"

# One list, sourced — a pasted copy in an installer is how the lists drift.
for cli in claude codex agy; do
  grep -q 'source "\$DOTAI_DIR/scripts/lib/retired-skills.sh"' "$ROOT/scripts/$cli/install.sh" && ok \
    || bad "scripts/$cli/install.sh does not source scripts/lib/retired-skills.sh"
  grep -q 'DOTAI_RETIRED_SKILLS=' "$ROOT/scripts/$cli/install.sh" \
    && bad "scripts/$cli/install.sh carries its own retired-skills list" || ok
done

# ── 7. Nothing installed still says /ship ────────────────────────────────────
#
# A leftover "/ship" in a skill, command or hook sends the reader to the
# built-in. retired-skills.sh is the one file that must name it. Docs keep it
# where they describe what happened before the rename.

[ ! -e "$ROOT/skills/ship" ] && ok || bad "skills/ship still exists in the repo"
LEFT=$(grep -rnE '(^|[^A-Za-z0-9_.-])/ship([^A-Za-z0-9_-]|$)|skills/ship([^A-Za-z0-9_-]|$)' \
  "$ROOT/skills" "$ROOT/commands" "$ROOT/hooks" "$ROOT/scripts" "$ROOT/install.sh" "$ROOT/GLOBAL_RULES.md" \
  2>/dev/null | grep -v '/scripts/lib/retired-skills\.sh:' | grep -v '/scripts/claude/skill-probe\.sh:')
[ -z "$LEFT" ] && ok || bad "installed files still reference /ship: $LEFT"

echo ""
echo "skill-probe: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ] || exit 1
echo 'SKILL_PROBE_TEST_STATUS=PASS'
