---
name: ground
description: Forced pre-implementation grounding check — restate the task, read 1-2 existing reference files, verify data/IDs, then emit GROUNDING_STATUS=PASS. The grounding-guard hook blocks the first code edit of a session until this passes.
---

# Ground — Pre-Implementation Grounding Gate

## Purpose

This skill is the **checker** half of a writer/checker split. It runs **before**
any code is written, forcing the grounding that usage data shows is the #1 source
of failure:

- `wrong_approach` (acting before reading existing patterns)
- `misunderstood_request` (building the wrong thing)
- `buggy_code` (writing against unverified data — wrong `factory_id`, `NULL` `design_id`, misread values)
- `excessive_changes` (building more than was asked — Step 5.5's `scope_files:`
  contract is enforced on every edit, not just the first)

It mirrors the `/precommit` + `stop-guard` pair, but at the **front** of the work:
`grounding-guard.sh` blocks the first non-doc code edit of a session until this
skill emits `GROUNDING_STATUS=PASS` (or an explicit `SKIP`).

## When to Use

- The `grounding-guard` hook blocked an `Edit`/`Write` with "run /ground first".
- You are about to start implementing a non-trivial code change.
- You are about to touch data-sensitive logic (SQL, migrations, seeders, factories,
  anything keyed on IDs like `factory_id` / `design_id`).

## Workflow

Work through every step. Do **not** skip a step because the task "looks simple" —
the skip path is the explicit `SKIP` marker below, not silence.

### Step 0 — Verify git readiness & ensure correct branch

Cheapest check first: it costs one command and prevents work that has to be
redone or unpicked.

```bash
git rev-parse --abbrev-ref HEAD   # identify current branch
git status --short                # working tree state
```

#### Case A — On `main`/`master`

1. `git pull origin main` (or `master`) — **always pull latest before branching**.
2. Suggest a branch name and base point based on the task:
   - **Default**: branch from `main`/`master` (most common).
   - If the task is continuing work on an existing feature branch → suggest that
     branch instead.
   - If the task is a hotfix → may suggest branching from a release tag or branch.
3. **Ask the user to confirm**: "建議從 main 開分支 `feature/xxx`，確認嗎？還是要
   從其他 branch 開？" — the AI suggests, the user decides.
4. `git checkout -b <branch>` from the confirmed base.

#### Case B — Already on a feature branch

Do **not** assume the current branch is correct — verify it matches the task.

1. Compare the branch name against the task description and make a judgment:
   does this branch look like it belongs to the current task?
2. **Ask the user to confirm**: "目前在 `feature/xxx`，這是你要開發的 branch 嗎？"
3. If **yes** → check working tree:
   - Clean → ✅ proceed.
   - Dirty → ⚠️ surface uncommitted changes, ask whether to continue.
4. If **no** →
   - Dirty working tree → tell the user to handle uncommitted changes first
     (stash / commit / discard). Do not switch branches with a dirty tree.
   - Clean → `git checkout main` (or `master`) → follow **Case A** above
     (pull latest, suggest branch, ask user, create branch).

#### Case C — On another branch (release, staging, etc.)

Same as Case B: confirm whether it is the intended branch. If not, switch to
`main`/`master` and follow Case A.

#### General rules

- **Dirty working tree** → always surface it. Unrelated uncommitted changes get
  swept into the next commit and make the diff unreviewable. Ask before continuing.
- **Reviewing or continuing someone's branch** → `git fetch origin` and check out
  the latest first, so you ground against the real current state instead of a
  stale local copy.

### Step 1 — Restate the task (guards `misunderstood_request`)

In one or two sentences, restate what you are about to build **in your own words**,
including the success criteria. If the restatement reveals ambiguity, stop and ask
the user instead of grounding against a guess.

### Step 2 — Read 1–2 existing reference files (guards `wrong_approach`)

Find and **actually Read** 1–2 existing files that share the architectural pattern
you are about to follow (a Service class, a composable, a hook, a migration, etc.).
Name their full paths. "I'll use the standard approach" is not acceptable — name the
file you are copying.

### Step 3 — State the pattern you are following

Explicitly: "I am following the pattern from `<path>`: <one line on the convention>."

### Step 4 — Verify data and IDs (guards `buggy_code`)

If the change touches data — SQL, migrations, seeders, factories, or any logic keyed
on IDs — **verify the real values before writing code**, do not assume them:

- Query/inspect the actual `factory_id`, `design_id`, foreign keys, and relationships.
- Check for `NULL` in columns you will rely on.
- If you read values from a screenshot, echo each `field | value` and confirm against
  the source of truth (DB / logs), not the image.

If the change touches **no** data, state "No data dependency" and move on.

### Step 4.5 — Reviewer Rules Alignment Check (L1 / L2 / L3)

Invoke the **`reviewer-rules`** skill and run its protocol against the change you
are *about to make*, confirming the plan complies before emitting PASS.

That skill is the single source of truth, shared with the `review-gate` hook (and
`/deliver` Step 2.5 on Codex/agy). Do **not**
inline a checklist here — this step and `/deliver`'s previously carried separate copies
and they had already drifted apart.

Project-specific rules (table names, lock keys, base classes) are discovered from
the project itself per that protocol. If none are found, say so and review against
the generic L1/L2/L3 levels only — do not apply another project's rules from
memory.

### Step 5 — State assumptions and confidence

List the assumptions you are making and your confidence. If confidence is below 100%,
name the gaps explicitly (per Confidence-Driven Response Validation).

### Step 5.5 — Declare the blast radius (guards `excessive_changes`)

Name **every file you intend to create or modify**, one `scope_files:` line each.
This is a contract, not a wish: `grounding-guard.sh` checks *every* code edit for
the rest of the session against this list and blocks anything outside it.

Why this step exists: scope creep is the most expensive recurring failure in the
usage data — an override implemented twice in two layers, a redundant admin page
that had to be merged back, and one session abandoned outright because the
proposed scope had quietly grown to include frontend files. Deciding the radius
*before* writing turns those correction rounds into one visible declaration.

**Matching rules** (bash pattern semantics — the guard uses `[[ path == pat ]]`):

| Declaration | Matches |
|---|---|
| `app/Services/LabelService.php` | exactly that file |
| `app/Services/*.php` | any `.php` under `app/Services` — note `*` also crosses `/`, so nested dirs match too |
| `resources/js/` or `resources/js/**` | the whole subtree |
| `../nxl-shipping-server/app/Jobs/X.php` or `/abs/path/to/it` | a file in **another repository**, as reached from this cwd or absolute — see below |

Include the **tests** you will add, and any migration/seed files. Exempt without
declaring: `*.md`, `*/.claudedocs/*`, anything under `.git/`, and paths outside
every repository (scratch files) — none of them can enter any branch's diff.

**Files in another repository are not exempt.** A feature that spans frontend
and backend is normal here, so the guard does not block cross-repo edits — it
gates them the same way, keyed to the repo that **owns the file**, not to cwd.
Declare such a file as reached from this cwd (`../other-repo/app/X.php`) or by
absolute path; a pattern relative to that repo's own root (`app/*.php`) does
**not** cover it, because the same pattern declared for this repo must not
silently reach a sibling. The first edit into another repo this session is
refused once with that repo's `CLAUDE.md` and `.claude/reviewer-rules.md`
attached — read them; nothing else in this session loads them. That repo also
needs its own `/precommit` (run from inside it) and its own `/deliver`.

**Widening it later is allowed, and must be loud.** If the work genuinely needs a
file you did not declare, say why in one line and emit a new `scope_files:` line
for it, then retry the edit. The guard re-reads the transcript on every refusal,
so the amendment takes effect immediately. What it will not let you do is grow
the radius *silently* — which is the actual failure mode.

If the change really is confined to one file, declare that one file. A
declaration of `**` is not a scope; it is an opt-out, and it shows up as one on
review.

### Step 6 — Emit the machine-readable marker

End your grounding output with **exactly one** of these lines, on its own line, so
`grounding-guard.sh` can detect it:

**Pass** (you completed Steps 1–5.5) — include the evidence and scope lines first:

```
reference_file: app/Services/ReplenishmentService.php
reference_file: app/Services/ShippingService.php
verified_data: factory_id=4, design_id=181 (confirmed via DB, design_id NOT NULL)
scope_files: app/Services/ReplenishmentService.php
scope_files: database/migrations/2026_09_07_add_reorder_point.php
scope_files: tests/Feature/ReplenishmentTest.php
GROUNDING_STATUS=PASS
```

**Skip** (genuinely trivial: typo fix, comment, one-line config, rename) — a reason is
**required**:

```
GROUNDING_STATUS=SKIP reason=single-line typo fix in error message, no logic/data change
```

> The `reason=` is logged by the hook. Overusing `SKIP` defeats the gate and shows up
> in the skip log as a quality signal — only use it for genuinely trivial edits.

**Claude Code: then repeat the declaration through one Bash call.** Text written
between tool calls is sometimes never recorded in the transcript, and the hook
can only read what was recorded. A Bash command always is. The first line must
be exactly this heredoc opener — any other command carrying the same lines
declares nothing:

```bash
cat <<'DOTAI_GROUND'
scope_files: app/Services/ReplenishmentService.php
GROUNDING_STATUS=PASS
DOTAI_GROUND
```

Widening the scope later works the same way (`scope_files:` lines only). Do not
ask the user to paste a declaration; that was the workaround before this existed.

## Marker Contract (read by `grounding-guard.sh` on all three CLIs)

- `GROUNDING_STATUS=PASS` — first non-doc code edit of the session is allowed,
  and the `scope_files:` lines emitted with it become the session's contract.
- `scope_files: <path-or-glob>` — one per line. Enforced on **every** code edit
  for the rest of the session, including the first. A later line widens the
  contract; nothing narrows it.
- `GROUNDING_STATUS=SKIP reason=<text>` — allowed, and `<text>` is appended to the
  skip log. A SKIP declares no scope, so nothing is enforced afterwards.
- Absent — the hook blocks the first code edit (Claude/Codex `exit 2`; agy
  `{"decision":"deny"}`).
- **Gate 1** (grounding) only checks the **first** non-`.md` code edit per session
  — a deliberate cost/friction tradeoff, see `plan-grounding-guard.md` §4 #1.
  **Gate 2** (scope) checks every edit, because that is where creep happens.
- Bash writes (`echo >`, `sed -i`) bypass both gates: the hook is not registered
  for Bash on any CLI.
- **Only the conversation's own text declares** (Claude Code): the assistant's
  text blocks, the user's messages, and the assistant's own `DOTAI_GROUND`
  Bash call (Step 6). A marker quoted inside a tool result —
  a `cat` of this file, or the hook's own block message fed back — counts for
  nothing. Observed 2026-10-05: the hook's refusal text used to satisfy gate 1
  on the next attempt, and ~40 junk `scope_files:` patterns were lifted from
  tool output. Codex and agy still scan the raw transcript (their JSONL shapes
  are not pinned down). An injected skill body (an `isMeta` record) does not
  count either. This file's own example declaration used to satisfy gate 1 as
  soon as `/ground` was invoked.
- **A declaration is a line of its own** (all three CLIs). Put `scope_files:` and
  the marker at the start of a line, with indentation only. A PASS line ends
  after `PASS`. A mention mid-sentence or in inline code (`` `GROUNDING_STATUS=PASS` ``)
  is talk *about* the contract and counts for nothing. Observed 2026-10-31: an
  answer explaining this guard satisfied gate 1, and its prose ("再印一行
  `scope_files:` 就能擴大") became the session's only scope pattern.
- **Transcript lag** [probed 2026-10-05]: Claude Code writes a response's
  blocks to the JSONL only after its tool call has run. A declaration and an
  edit in the **same** response therefore meet the hook before the declaration
  exists on disk — the edit is refused once, and the retry passes. In the same
  probe, two declaration text blocks were never written at all and the session
  was unblocked by the **user** pasting the declaration. Hence the
  `DOTAI_GROUND` Bash call in Step 6 (2026-12-01): a tool input is recorded
  even when the surrounding text is not. Let that call complete, then edit.
- A file in another repository: gated by **that** repo's branch and declared
  as `../other/…` or absolute (Step 5.5). The first edit into it is refused
  once with its rules attached.

## Honesty Note

Neither gate can be made airtight, and pretending otherwise would be the wrong
claim to make. A fabricated `PASS` is possible (exactly like
`PRECOMMIT_STATUS=PASS`), and so is a self-widened scope — the agent can print
another `scope_files:` line and retry.

That is by design. The point is not to make scope growth impossible; it is to
make it **explicit and reviewable** instead of silent. The evidence lines
(`reference_file:`, `verified_data:`) and the declaration (`scope_files:`) exist
to make an honest pass cheap and a dishonest one obvious on review. Grounding is
for your own correctness, not to satisfy the hook.

## Integration with Other Skills

```
/feature-dev (or /plan)
   → /ground            ← you are here (grounding-guard enforces this gate)
   → implement
   → /precommit         (stop-guard enforces this gate)
   → git commit
```

- `plan.md` — design before implementation; `/ground` verifies before writing.
- `precommit.md` — the mirror gate at the end of the work.
- `grounding-guard.sh` — the hook that enforces this skill (runs automatically).
