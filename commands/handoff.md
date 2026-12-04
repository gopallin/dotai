---
name: handoff
description: Write a compact session handoff before /clear — into the branch's existing plan-{key}.md as a ## Handoff section, or a standalone handoff file when there is no plan — so the next fresh session resumes in seconds instead of re-deriving state. Reports the path written. A standalone handoff file is local-only (.git/info/exclude).
---

# /handoff — Compact Session Handoff

Produce a small resume file capturing where this session left off. The next session reads this one file instead of replaying the conversation via /resume or /compact.

## Step 1: Pick the Target — Plan First

1. Work out the plan key the same way `/plan` Step 0 does (branch name in snake_case;
   `feature/smart-replenishment` → `smart-replenishment`).
2. **Look for an existing plan:** `.claudedocs/plan-{plan-key}.md`, then
   `plan-{plan-key}.md` in the current directory.
   - **Found → update the plan.** The handoff goes into that file as its
     `## Handoff` section (Step 3a). Do not create a separate handoff file — one file
     per branch is the whole point.
   - **Not found → write a handoff file:** `.claudedocs/handoff-{plan-key}.md` if
     `.claudedocs/` exists, otherwise `handoff-{plan-key}.md` in the current
     directory (Steps 2 + 3b).

Never create a plan just to hold a handoff.

## Step 2: Keep a Handoff File Out of Git (handoff file only)

A standalone handoff file is local session state. Append these patterns to
`.git/info/exclude` (local-only ignore, does not touch the project's `.gitignore`) if
not already present:

```
.claudedocs/handoff-*.md
handoff-*.md
```

A plan file is **not** excluded — if git tracks it, the `## Handoff` section is
committed with it. Say so in the Step 4 report when `git ls-files --error-unmatch
{path}` succeeds.

## Step 3: Write the Handoff (Snapshot, Keep It Small)

It is a snapshot, not a journal. Target **≤30 lines**. Point to file paths instead of
pasting code. Do not dump conversation history.

### 3a. Into the plan

Replace the plan's `## Handoff` section (from that heading up to the next `## `
heading or end of file) — append it at the end if absent. Touch nothing else in the
plan: goals, decisions and tickets are the plan's own content, and a handoff that
rewrites them silently changes what was approved. Omit **Goal** (the plan already
states it) and **Key Decisions** that the plan already records.

```markdown
## Handoff
> {date} — session snapshot; overwritten by the next /handoff.

### Done (verified)
### Next Step
### Pointers
### Gotchas
```

### 3b. Standalone file (overwrite)

```markdown
# Handoff: {branch-name} — {date}

## Goal
{One sentence: what this work is trying to achieve.}

## Done (verified)
- {Only things actually verified — tests run, behavior observed. Not "should work".}

## Next Step
- {The single concrete action the next session should start with.}

## Key Decisions
- {Decision + one-line why. Only non-obvious ones.}

## Pointers
- {file:line paths that matter — changed files, the failing test, the relevant plan/ticket}

## Gotchas
- {Anything that would trip up a fresh session: env quirks, half-applied changes, misleading errors.}
```

**Honesty rule (fail loud):** if something was skipped or is unverified, say so in the handoff. A handoff that claims more than was verified poisons the next session.

## Step 4: Report the Path

Both branches end the same way — report the file that was written:

> **Handoff saved → `{path}`** ({updated plan | new handoff file}). Run `/clear`, then start the next session with `@{path}` (or `/next-ticket` if this branch uses tickets — INDEX.md already tracks ticket state).

## Reconstruction Mode (rebuilding from a cleared session's transcript)

When the handoff-reminder hook (or the user) asks you to rebuild a handoff from a previous session's transcript instead of live memory:

1. **Read only the tail** of the transcript (roughly the last 200 lines), skipping large tool-result blobs. Reading the whole transcript re-pays the context the user just cleared — that defeats `/clear`.
2. Pick the target as in Step 1 and write the same format as Step 3, but title it `Handoff (reconstructed)` and add a first line: `> Reconstructed from transcript tail — unverified; mid-session decisions may be missing.`
3. **Done (verified)** may only contain claims with visible evidence in the transcript (e.g. test output). Everything else goes under **Gotchas** as unverified.
4. Ignore rules, overwrite behavior and the Step 4 path report are identical to a normal handoff.

## Notes

- If working inside the `/plan` ticket flow and a ticket was **completed**, INDEX.md is the handoff — this command is for mid-ticket interruptions and non-ticketed work.
- Stale handoff files are harmless: git-ignored, overwritten on next use. A stale `## Handoff` section in a plan is replaced on the next `/handoff`.
- The handoff-reminder hook (SessionStart on `/clear` in Claude Code and Codex) is the safety net for forgotten handoffs: it offers `/resume` + `/handoff` (high fidelity) or reconstruction (cheap). Proactive `/handoff` before `/clear` still beats both.
