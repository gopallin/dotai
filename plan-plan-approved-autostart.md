# Plan: `/plan` saves and starts coding on "approved" for a code plan

## Constraints & Success Criteria
- **Problem:** after `approved` on a code plan, `/plan` asks again whether to save,
  and implementation needs yet another prompt — two wasted round-trips.
- **Success:** for a code plan, `approved` is followed in the same turn by writing
  `plan-{key}.md` and starting the implementation, with no question in between.
- **Hard limits:**
  - `approved` authorizes the file and the code, not `git commit` / `git push`.
  - No new hook, no change to `GLOBAL_RULES.md`; the change lives in `commands/plan.md`.
  - One file ships to all three CLIs, so the behaviour changes on all three.
  - Implementation starts with `/ground`; on `master`/`main`, a feature branch first.

## Chosen Direction
- **Chosen Approach:** Step 6 splits in two. The test is whether carrying out the
  plan means changing files in a repo — not the file extension.
  - **Code plan:** no question. Save → Step 8 glossary → new Step 9 (start
    implementing, `/ground` first with scope taken from the plan).
  - **Any other plan:** ask before saving, as before. No tickets, no implementation.
  - **Ambiguous:** treat as non-code and ask once.
  - **Tickets:** not offered. Step 7 runs only when the user asked
    (`approved, tickets`, or earlier in the session), and then no code is written in
    this session — `/next-ticket` stays the entry point.
  - **Review Mode:** revised then `approved` → write the revision back and start
    implementing. `approved` with no revision → end, do not start.
- **Alternatives considered:**
  - *Auto-save every plan:* one fewer judgement, but a personal plan lands in a work repo.
  - *Stop and offer tickets when the plan looks multi-session:* safer, but puts a
    round-trip back. Rejected by the owner.
  - *Enforce with a hook:* a hook cannot detect "asked one question too many".

## How It Fails
- `approved` read as git authorization → `plan.md` says it does not cover commit/push.
- First edit refused by a guard, session stalls → Step 9 names `/ground` and the branch switch.
- Stale wording left behind, two rules in one file → remove the old Step 5,
  `--from-map` and description sentences.
- A non-code plan auto-saved → the "Do NOT auto-save" branch stays.
- Review Mode redoing a finished plan → an unrevised `approved` does not start work.
- **Test Plan:**
  - `tests/map-command.test.sh`: `want` the code branch, Step 9, the git exclusion,
    the `/ground` line and both Review Mode outcomes; `deny` the old "ask about saving".
  - Run `agy-install`, `codex-install`, `skills-install` — `plan.md` still ships.
  - Text assertions do not prove the model complies: `[unverified]` until `/plan`
    is run for real after `bash install.sh`.

## Files
- `commands/plan.md`
- `tests/map-command.test.sh`
- `ARCHITECTURE.md` §6 `/plan` row; `CLAUDE.md` structure-tree line for `plan.md`

## Out of Scope
- `/map` and `/next-ticket` are unchanged.
