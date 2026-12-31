#!/usr/bin/env bash

# review-judge exists because the agent that wrote a change grades it against what
# it meant, not what it wrote, and writes its own justifications into any brief it
# hands a reviewer. On nxl-shipping-server MR !997 a judge given only the reviewer's
# claims plus the code overturned two proposed fixes the reviewer had argued for.
#
# Each assertion below pins one rule whose loss would quietly put the author back
# in the loop: the author's rationale leaking into a brief, the reviewer's argument
# leaking to the judge, a self-review fallback when a subagent fails, new files
# missing from the diff, or the step drifting after /precommit where it can no
# longer change what gets committed.

set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SKILL="$ROOT/skills/review-judge/SKILL.md"
PLAN="$ROOT/commands/plan.md"
NEXT="$ROOT/commands/next-ticket.md"

PASS=0
FAIL=0
ok()  { PASS=$((PASS+1)); }
bad() { FAIL=$((FAIL+1)); echo "❌ $1" >&2; }

# Same flattening as map-command.test.sh: prose is hard-wrapped at 80 columns, so a
# phrase is often split across lines with `**` in the middle.
has()  { grep -qi -e "$2" "$1" || tr '\n' ' ' < "$1" | tr -s ' ' | tr -d '*' | grep -qi -e "$2"; }
want() { has "$1" "$2" && ok || bad "$3"; }
deny() { has "$1" "$2" && bad "$3" || ok; }

# Print the lines of FILE from the heading matching START up to (not including)
# the next heading matching STOP.
section() { awk -v s="$2" -v e="$3" '$0 ~ s {on=1; print; next} on && $0 ~ e {exit} on' "$1"; }

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

[ -f "$SKILL" ] && ok || { bad "skills/review-judge/SKILL.md missing"; echo "PASS=$PASS FAIL=$FAIL"; exit 1; }

# ── Discoverable as a skill ──────────────────────────────────────────────────
grep -Fqx 'name: review-judge' "$SKILL" && ok || bad "SKILL.md has no 'name: review-judge' frontmatter"
grep -q '^description: ' "$SKILL" && ok || bad "SKILL.md has no description: frontmatter"

# ── Model tier: one below the main agent, for BOTH subagents ─────────────────
# A judge on the author's own model shares its blind spots; the user chose
# "one tier below" for reviewer and judge alike.
grep -Eq '^\| *Fable *\| *`opus` *\| *`opus` *\|' "$SKILL" && ok || bad "Fable must map to opus/opus"
grep -Eq '^\| *Opus *\| *`sonnet` *\| *`sonnet` *\|' "$SKILL" && ok || bad "Opus must map to sonnet/sonnet"
grep -Eq '^\| *Sonnet *\| *`haiku` *\| *`haiku` *\|' "$SKILL" && ok || bad "Sonnet must map to haiku/haiku"
grep -Eq '^\| *Haiku *\| *— *\| *— *\|' "$SKILL" && ok || bad "Haiku must have no tier below it"
want "$SKILL" 'cannot run: no model below Haiku' "no refusal text for a Haiku main agent"
deny "$SKILL" '`fable`' "a subagent model of fable can never be one tier below anything"

# ── The reviewer brief carries the spec, never the author's case ─────────────
section "$SKILL" '^## Step 3' '^## Step 4' > "$TMP/reviewer"
[ -s "$TMP/reviewer" ] && ok || bad "no '## Step 3' reviewer section"
want "$TMP/reviewer" 'Constraints & Success Criteria' "reviewer brief does not pass the plan's Constraints"
want "$TMP/reviewer" 'How It Fails' "reviewer brief does not pass How It Fails"
deny "$TMP/reviewer" 'Chosen Direction' "reviewer brief passes Chosen Direction — the author's rationale"
deny "$TMP/reviewer" 'Alternatives' "reviewer brief passes the plan's alternatives — the author's rationale"
want "$SKILL" 'Never include.*Chosen Direction' "Step 2 no longer forbids passing Chosen Direction"
want "$TMP/reviewer" 'reviewer-rules' "reviewer brief does not point at the reviewer-rules skill (one source)"

# The reviewer must split findings from reasoning, or the judge cannot be handed
# one without the other.
want "$TMP/reviewer" '^## Findings' "reviewer brief does not ask for a ## Findings section"
want "$TMP/reviewer" '^## Notes' "reviewer brief does not ask for a separate ## Notes section"

# ── The judge gets the findings, never the reviewer's argument ───────────────
section "$SKILL" '^## Step 4' '^## Step 5' > "$TMP/judge"
[ -s "$TMP/judge" ] && ok || bad "no '## Step 4' judge section"
want "$TMP/judge" 'Findings. section only' "judge is not limited to the reviewer's ## Findings"
want "$TMP/judge" 'never its .## Notes' "judge step does not forbid passing the reviewer's ## Notes"
# Inside the brief itself, no placeholder may carry the notes.
awk '/^```/{n++; next} n==1' "$TMP/judge" > "$TMP/judge-brief"
[ -s "$TMP/judge-brief" ] && ok || bad "judge step has no brief template"
deny "$TMP/judge-brief" 'Notes' "the judge brief template has a slot for the reviewer's notes"
for v in upheld 'partly upheld' rejected 'cannot tell'; do
  want "$TMP/judge-brief" "$v" "judge brief does not offer the verdict '$v'"
done
# The judge gets the same spec as the reviewer, so the same leak is possible.
deny "$TMP/judge" 'Chosen Direction' "judge step passes Chosen Direction — the author's rationale"
deny "$TMP/judge" 'Alternatives' "judge step passes the plan's alternatives — the author's rationale"
# Without these the judge, in ticket mode, verifies against a whole-branch diff
# with no idea which files the ticket owns, and may infer a missing spec section.
want "$TMP/judge-brief" 'Focus files' "judge brief has no ticket-mode focus-files line"
want "$TMP/judge-brief" 'do not infer one' "judge brief has no missing-section line"

# ── Ticket mode and a thin plan (How It Fails #3, #4) ───────────────────────
want "$TMP/reviewer" 'Focus files' "reviewer brief has no ticket-mode focus-files line"
want "$SKILL" 'name the ticket.s .Scope. files as the focus' "ticket mode does not focus the review on the ticket's Scope files"
want "$TMP/reviewer" 'do not infer one' "reviewer brief has no missing-section line"

# ── The other ways it can go wrong ───────────────────────────────────────────
# A wrong base hands the reviewer someone else's commits as this change.
want "$SKILL" 'origin/master' "no origin/master fallback when origin/HEAD is unset"
want "$SKILL" 'BASE=none.*stop and ask the user' "a failed merge-base does not stop and ask"
want "$SKILL" 'Empty diff and no untracked files' "no handling for an empty diff"
want "$SKILL" 'no approved spec was available' "a by-hand run without a plan does not say it had no spec"

# ── A failed subagent never becomes a self-review ────────────────────────────
want "$SKILL" 'Never fall back to reviewing your own change' "no ban on self-review in place of the skill"
want "$SKILL" 'Do not review the change yourself' "subagent failure path allows a self-review"
want "$SKILL" 'do not continue to .\?/precommit.\? silently' "subagent failure path continues silently"

# ── Uncommitted work and new files are in the diff ───────────────────────────
want "$SKILL" 'git merge-base HEAD' "diff base is not the merge-base"
want "$SKILL" 'git ls-files --others --exclude-standard' "untracked new files are not collected — they would never be reviewed"

# ...but the new plan file is itself untracked, and reading it hands the subagents
# Chosen Direction through the back door. Caught on this skill's own first run.
want "$SKILL" 'Drop the plan from that list' "the plan file is not removed from the untracked list"
want "$TMP/reviewer" 'Do not open: <plan file>' "reviewer brief does not forbid opening the plan file"
want "$TMP/judge-brief" 'Do not open: <plan file>' "judge brief does not forbid opening the plan file"
want "$TMP/reviewer" ":!<plan file>" "reviewer's diff command does not exclude the plan file"

# ── Relay verbatim, then act per verdict ─────────────────────────────────────
want "$SKILL" 'verbatim' "no verbatim-relay rule"
want "$SKILL" "Main agent's note" "the main agent's own view is not kept in a separate block"
want "$SKILL" "partly upheld.*judge's corrected way" "partly-upheld fixes do not follow the judge's correction"
want "$SKILL" 'rejected.*do not fix' "rejected findings are not left unfixed"
want "$SKILL" 'cannot tell.*ask the user' "cannot-tell verdicts are not escalated to the user"
want "$SKILL" 'may not skip it on your own' "the main agent may silently skip a verdict it dislikes"
want "$SKILL" 'No second review round' "the no-second-round decision is missing"

# ── Claude Code only, everywhere it is invoked ───────────────────────────────
want "$SKILL" 'Claude Code only' "SKILL.md does not say it is Claude Code only"
want "$PLAN" 'Claude Code only: on Codex/agy' "plan.md Step 9 does not tell Codex/agy to skip the step"
want "$NEXT" 'Claude Code only: on Codex/agy' "next-ticket.md does not tell Codex/agy to skip the step"

# ── Wired in BEFORE /precommit ───────────────────────────────────────────────
section "$PLAN" '^## Step 9' '^## ' > "$TMP/step9"
want "$TMP/step9" 'review-judge' "plan.md Step 9 does not run review-judge"
want "$TMP/step9" 'review-judge. skill before.*/precommit' "plan.md Step 9 does not run review-judge before /precommit"

RJ=$(grep -n 'review-judge' "$NEXT" | head -1 | cut -d: -f1)
PC=$(grep -n 'Run `/precommit`' "$NEXT" | head -1 | cut -d: -f1)
if [ -n "$RJ" ] && [ -n "$PC" ] && [ "$RJ" -lt "$PC" ]; then ok; else
  bad "next-ticket.md does not run review-judge before /precommit"
fi
want "$NEXT" 'ticket mode' "next-ticket.md does not call review-judge in ticket mode"

# ── Parity: a new skill is listed in the CLAUDE.md structure tree ────────────
grep -q 'review-judge/SKILL.md' "$ROOT/CLAUDE.md" && ok || bad "CLAUDE.md structure tree does not list review-judge"

echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
