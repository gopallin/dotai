---
name: review-judge
description: After a /plan implementation (or one /next-ticket slice) is written and before /precommit, run two isolated subagents one model tier below the main agent — a reviewer that reads the diff against the plan's spec, then a judge that verifies each finding against the code — and relay both verbatim before fixing what the judge upheld. Claude Code only. Invoked by /plan Step 9 and /next-ticket Step 4; also usable by hand on the current branch.
---

# review-judge — the author does not grade its own work

The agent that wrote a change carries its own rationale. Asked to review, it
judges against what it meant, not what it wrote; asked to brief a reviewer, it
writes its justifications into the brief. This skill keeps the author out of both
roles. A **reviewer** subagent reads the diff against the approved spec, then a
separate **judge** subagent checks every finding against the code. Neither sees
the conversation, and the judge never sees the reviewer's reasoning.

Why both: reviewing nxl-shipping-server MR !997 in a separate session, a judge
given only the reviewer's claims and the code overturned two of its proposed fixes
— a Redis lock that is released before the transaction commits, and a savepoint
that cannot survive a deadlock — and found a nightly-repeating failure the
reviewer had understated. It could do that only because it re-derived everything
from the code.

`review-gate` (the `git commit` agent hook) stays: it is the shallow backstop for
every commit. This skill is the deep pass at the end of planned work.

**Status `[unverified]`** until the first real run is checked against the plan's
success criteria (`plan-review-judge.md`): did the judge overturn a wrong finding,
did the user receive the verbatim verdicts, what did it cost.

## Claude Code only

It depends on the Agent tool's `model` parameter to run each subagent one tier
below you. Whether Codex or agy can spawn a subagent on a chosen model is
`[unverified]`. On those CLIs, say so in one line and continue the calling flow
without this step. **Never fall back to reviewing your own change** — that is the
exact thing this skill exists to prevent.

## Step 1 — Pick the model

Your own model is named in your system prompt. Both subagents use the tier below
it:

| Main agent | Reviewer | Judge |
|---|---|---|
| Fable | `opus` | `opus` |
| Opus | `sonnet` | `sonnet` |
| Sonnet | `haiku` | `haiku` |
| Haiku | — | — |

Haiku has no tier below it: say "review-judge cannot run: no model below Haiku"
and stop this step. Do not substitute a model the table does not name.

## Step 2 — Collect the inputs

**The diff.** The work is usually not committed yet (plan approval does not cover
`git commit`), so the diff runs from the merge-base to the working tree, and new
files must be listed separately or they are never reviewed:

```bash
DEFAULT=$(git symbolic-ref --short refs/remotes/origin/HEAD 2>/dev/null)
for ref in "$DEFAULT" origin/main origin/master; do
  [ -n "$ref" ] && BASE=$(git merge-base HEAD "$ref" 2>/dev/null) && break
done
echo "BASE=${BASE:-none}"
git diff "$BASE" --no-color --no-ext-diff --stat
git ls-files --others --exclude-standard
```

Pass `BASE`, the repo path and the untracked-file list to the subagents; they run
the full diff themselves.

**Drop the plan from that list.** A new `plan-*.md` and its `tickets/` directory are
usually untracked themselves, and a reviewer told to read every new file would read
the whole plan, `## Chosen Direction` included. Remove them from the list, and
name them in the brief as files not to open (if the plan is already tracked, its
own diff carries the same text, so name it either way).

**The spec.** From the plan file, copy **only**:
- `## Constraints & Success Criteria`
- `## How It Fails`

In ticket mode (`/next-ticket`) add the ticket's **Goal**, **Acceptance Criteria**
and **Scope**. Earlier tickets may be uncommitted too, so the diff can hold more
than this ticket: name the ticket's `Scope` files as the focus, and ask for the
rest only to be checked for breakage.

**Never include** `## Chosen Direction`, its alternatives, the conversation, or
your own account of what you built. That is the author's case for the change, and
handing it over is how the author ends up grading itself. If the plan lacks one of
the two sections (an older plan, one collapsed `--from-map`), pass what exists and
say in the brief which section is missing.

## Step 3 — Reviewer subagent

Launch with the Agent tool: `subagent_type: general-purpose`, `model:` from Step 1.
Wait for its report before Step 4.

Brief template — fill the `<…>`, add nothing else about the change:

```
You are reviewing a change you did not write. Do not trust any explanation of it:
judge the code. Read only; never edit, stage, commit or run anything that changes
state.

Repository: <absolute path>
Diff: git -C <path> diff <BASE> --no-color --no-ext-diff -- . ':!<plan file>' ':!<tickets dir>'
New untracked files (read each one): <list, or "none">
Do not open: <plan file>, <tickets dir> — the spec you need is quoted below.
<ticket mode: Focus files: <Scope list>. Check other changed files only for breakage.>

The approved spec:
<Constraints & Success Criteria, verbatim>
<How It Fails, verbatim>
<ticket mode: Goal / Acceptance Criteria, verbatim>
<if a section is missing: "The plan has no <section>; do not infer one.">

Review rules: read the reviewer-rules skill (~/.claude/skills/reviewer-rules/SKILL.md)
and discover the project's own rules exactly as it says. Read surrounding code
whenever the diff alone cannot settle a question. Check every failure mode in
"How It Fails": is it handled, and is it tested?

Report two sections:

## Findings
One line each, numbered:
<n>. [must-fix|minor|test-gap] <path>:<line> — <the defect in one sentence> — fix: <one sentence>

## Notes
Your reasoning and evidence per finding, by number.

If you could not check something (a file refused, rules unreadable), say which.
```

## Step 4 — Judge subagent

A second, fresh Agent call: same `subagent_type`, same `model`. Pass the
reviewer's **`## Findings` section only**, verbatim — never its `## Notes`. The
judge must reach each verdict from the code, not from the reviewer's argument.

Brief template:

```
You are judging another reviewer's findings on a change neither of you wrote.
Assume nothing in the findings is correct. Verify each one against the code.
Read only; never edit, stage, commit or run anything that changes state.

Repository: <absolute path>
Diff: git -C <path> diff <BASE> --no-color --no-ext-diff -- . ':!<plan file>' ':!<tickets dir>'
New untracked files: <list, or "none">
Do not open: <plan file>, <tickets dir> — the spec you need is quoted below.
<ticket mode: Focus files: <Scope list>. Check other changed files only for breakage.>

The approved spec:
<the same sections as the reviewer received>
<if a section is missing: "The plan has no <section>; do not infer one.">

The reviewer's findings:
<## Findings, verbatim>

For each finding answer:
<n>. <upheld|partly upheld|rejected|cannot tell> — <path>:<line> evidence — <one or two sentences>
   severity: <right|too high|too low>
   fix: <keep the reviewer's | corrected: <your fix> | none>
Label any step that is inference rather than something you read. If you are not
sure, answer "cannot tell"; never guess.

Then list, with the same evidence standard:
## Missed — important problems the reviewer did not raise
## Fix first — the one or two items that matter most
```

## Step 5 — Relay, then act

**Relay first, verbatim.** Show the user the reviewer's `## Findings` and the
judge's full verdict side by side, one finding at a time, exactly as written. Your
own view goes in a separate block headed **"Main agent's note"**. Do not drop,
merge, soften or reorder anything before the user has seen it.

Then act on each verdict:

| Verdict | Action |
|---|---|
| upheld | fix it |
| partly upheld | fix it the judge's corrected way, not the reviewer's |
| rejected | list it, do not fix |
| cannot tell | ask the user |
| judge's `## Missed` | list it and ask the user — no second party has checked it |

If you disagree with a verdict, you may not skip it on your own: state why under
"Main agent's note" and let the user decide.

**No second review round** after the fixes. `/precommit` runs the tests next, and
`review-gate` reviews the commit.

## When it fails

- **A subagent errors, times out, or the model is unavailable** → stop and tell
  the user what failed. Do not review the change yourself and do not continue to
  `/precommit` silently; the user decides between re-running and skipping.
- **No base: the merge-base fails for `origin/HEAD`, `origin/main` and
  `origin/master`** (`BASE=none`) → stop and ask the user which branch this work
  is based on. Do not guess one: a wrong base hands the reviewer someone else's
  commits as this change.
- **Empty diff and no untracked files** → say there is nothing to review and
  return to the calling flow.
- **No plan file** (invoked by hand) → use the user's stated goal as the spec and
  say that no approved spec was available.
