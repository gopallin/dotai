# dotai

A personal AI workflow toolkit — analogous to dotfiles, but for AI CLI tools. Stores automation configs and quality gates for AI-assisted development.

## Core Philosophy

**Don't trust AI to do the right thing. Use code to ensure it does.**

The common pain point when using AI for development:
- AI says "done", but lint failed, tests weren't run, security wasn't checked
- You have to manually remind AI to run verification steps every time
- "Remember to do X" in CLAUDE.md relies on AI compliance, not enforcement

dotai's solution: replace **CLAUDE.md rules (depends on AI cooperation)** with **Hooks (OS-level forced interception)**.

---

## §Prompt Minimalism — READ THIS BEFORE ADDING ANY RULE

⚠️ **The failure mode of this repo is not too few rules. It is too many.**

By 2026-08 `GLOBAL_RULES.md` had grown to 11,941 bytes, loaded into *every*
session of *every* project, and `rules/{laravel,vue,node}.md` all loaded
unconditionally on top. Roughly **3,700 tokens of standing instructions per
session**, of which the majority described behaviour a current model already had —
and several actively *reduced* capability. It was ablated back to ~3,400 bytes.
See [`docs/ABLATION.md`](docs/ABLATION.md) for the full deleted list and reasoning.

### The five principles

Source: Anthropic cut Claude Code's own system prompt by **>80%** at the Opus 5
release. Boris Cherny's account, via
<https://www.bnext.com.tw/article/91670/claude-code-prompt-reduction-agent-verification>.

1. **Most instructions are patches for an older model.** They exist to fix "things
   the model should do but didn't". Each model generation silently obsoletes a
   batch of them, and nothing tells you which — the rule keeps costing tokens and
   starts costing capability. An eval set stays valid for only 1–3 generations.

2. **Fewer rules make the model smarter, not sloppier.** Standing instructions
   crowd out the actual task, and contradictory ones (this repo shipped
   *"no trailing summaries"* alongside *"summarise after every significant step"*)
   are worse than having neither.

3. **Spend the effort on verification, not on prompt wording.** A hook that checks
   the outcome beats a paragraph asking for the outcome. This is just dotai's own
   philosophy — *use code to ensure it* — applied to dotai itself.

4. **Delete first, measure, then restore.** Ablate: remove a rule, work normally,
   and put it back only when the model demonstrably falls into the same pit
   **twice**. Once is noise. Assume a deleted rule is unnecessary until proven
   otherwise — never the reverse.

5. **Never let a rule cost more than it saves.** Global prose is the most
   expensive channel (every session, every project) and the weakest enforcement.
   Prefer, in order:

   > **hook → skill/command (opt-in) → project `CLAUDE.md` → global prose**

   Global prose is the *last* resort, reserved for what the model cannot derive:
   this machine's environment, credentials, and the owner's non-obvious policies.

### Gate for any new rule

Before adding standing instruction text anywhere, answer all four:

- [ ] Has the model actually got this wrong **twice**? (Not "might get wrong".)
- [ ] Can a script detect and block it instead? If yes → write the hook, not the prose.
- [ ] Does it need to load for *every* project? If no → project `CLAUDE.md` or a skill.
- [ ] Does it contradict, or merely restate, something already in `GLOBAL_RULES.md`
      or the harness's own system prompt? If so → fix the existing rule, don't append.

Any "no" means don't add it. **Re-run the ablation at every major model release**
(next due 2027-02 at the latest).

---

## Key Concepts

Before developing this project, understand the difference between these four components:

| Component | Form | Triggered By | Can AI Bypass? |
|---|---|---|---|
| **Skill** | markdown | Keyword triggers, loaded as context | Yes (just a prompt) |
| **Command** | markdown | User explicitly calls `/xxx` | Yes (just instructions) |
| **Hook** | shell script | Event fires automatically (OS level) | No (enforced) |
| **Plugin** | directory structure | Loaded after installation | — |

**The critical difference between CLAUDE.md and Hook:**
- CLAUDE.md: tells AI "you should do this" — AI reads it, but may forget or get overridden
- Hook: the moment AI tries to stop, the OS intercepts and runs the script — `exit 2` = forced block, AI cannot escape

---

## Existing Official Claude Code Skills (No Need to Reinvent)

After installing claude-code-marketplace, the following skills already cover part of the workflow:

| Official Skill | Equivalent Concept | Notes |
|---|---|---|
| `hookify` | Basic stop-guard | markdown-configured hooks, but can only check "was it run" — cannot do double-layer validation |
| `code-review` | AI code review | Multi-agent parallel review with confidence scoring |
| `feature-dev` | Tech spec + planning | Full 7-phase feature development workflow |
| `commit-commands` | Git operations | `/commit`, `/commit-push-pr`, but **does not run lint/test/build** |

**dotai only fills the genuine gaps. Do not reimplement what already exists.**

---

## Two Core Components to Build

### 1. `/precommit` Command

**Type:** Slash Command (markdown)

**Purpose:** Run a full quality verification pipeline before committing

**Triggered by:** User or AI explicitly calling `/precommit`

**What it does:**
1. Detect the current project's tech stack (Laravel / Vue / Node.js)
2. Run the appropriate commands based on the stack:
   - **Node.js / Vue:** `yarn lint:fix` → `yarn build` → `yarn test:unit`
   - **Laravel:** `./vendor/bin/pint` → `php artisan test`
3. Output `✅ step_name (Xs)` or `❌ step_name` for each step
4. On any failure: stop immediately and report, do not continue

**Output format (used by stop-guard for parsing):**
```
✅ lint_fix (27s)
✅ build (8s)
✅ test_unit (150s)
## Overall: ✅ PASS
```
or:
```
❌ test_unit (45s) - 3 tests failed
## Overall: ❌ FAIL
```

**File location:** `commands/precommit.md`

---

### 2. `stop-guard` Hook

**Type:** Hook (shell script)

**Purpose:** Force double-layer validation whenever Claude is about to stop

**Triggered by:** `Stop` event fires automatically (when Claude says it's done and is about to end its response)

**Double-layer validation logic:**

```
Layer 1: Were any code files changed?
  → Scan transcript for Edit/Write tool calls
  → Changes found → proceed to Layer 2
  → No changes → allow stop

Layer 2 (only if changes were found):
  → Check whether /precommit was executed
  → Check whether /precommit output "Overall: ✅ PASS"
  → Both satisfied → allow stop
  → Either unsatisfied → exit 2, block stop, output instructions
```

**Key principle: Not just "was it run" — also "did it pass".**

Ran but FAIL? Still cannot stop.

**Technical details:**
- Read JSON from stdin: `{"transcript_path": "/path/to/transcript.jsonl", "stop_hook_active": true}`
- Transcript is JSONL format, one record per line
- Requires `jq` for parsing (pre-installed on macOS)
- exit 0 = allow stop, exit 2 = block stop

**File locations:** 
- `hooks/claude/stop-guard.sh` (Claude Code)
- `hooks/codex/stop-guard.sh` (Codex CLI)
- `hooks/agy/stop-guard.sh` (Antigravity CLI)

---

## Project Structure

```
~/dotai/                        ← git repo (GitHub: gopallin/dotai)
├── CLAUDE.md                   ← this file
├── .claude/
│   └── reviewer-rules.md       ← dotai's OWN L1/L2/L3 rules (discovery slot 1; not installed)
├── install.sh                  ← unified installer entry point
├── scripts/
│   ├── claude/
│   │   ├── install.sh          ← Claude Code installer
│   │   └── skill-probe.sh      ← run by the top-level install.sh: asks the CLI which skills/commands it actually loaded and names dotai's that are missing (report only)
│   ├── codex/
│   │   └── install.sh          ← Codex CLI installer
│   ├── agy/
│   │   └── install.sh          ← Antigravity CLI installer
│   └── lib/
│       └── retired-skills.sh   ← sourced by all three installers: removes a RENAMED dotai skill's old directory, only when it is dotai's
├── commands/
│   ├── precommit.md            ← /precommit slash command (documents output format + stop-guard contract)
│   ├── precommit.sh            ← /precommit execution script (tracked project override → tech-stack detection → lint/build/test, or generic mode; outputs PRECOMMIT_STATUS= / PRECOMMIT_MODE=)
│   ├── plan.md                 ← /plan single-session planning; on "approved" a code plan is saved and implemented with no further question, then review-judge runs before /precommit (+ ticket decomposition on request, --from-map collapse, CONTEXT.md glossary)
│   ├── map.md                  ← /map multi-session decision map: destination, fog of war, decision tickets → hands off to /plan --from-map
│   ├── next-ticket.md          ← /next-ticket pick up next unblocked ticket (one slice per session; review-judge in ticket mode before /precommit)
│   ├── handoff.md              ← /handoff before /clear: updates the branch plan's `## Handoff` section if a plan exists, else writes a git-ignored handoff file; reports the path
│   ├── prompt.md               ← /prompt guided wizard: collects type/goal/files/scope/done-when, builds AI-ready task prompt via prompt-template.sh
│   ├── incident.md             ← /incident evidence-first root cause: UTC-normalise every source, ≥3 hypotheses each with a kill test, verify the fix is deployed, reproduce with a failing test before repairing
│   └── prompt-template.sh      ← shell template emitter for /prompt (feature|bugfix|refactor skeletons; kept out of .md to avoid loading all templates into context)
├── skills/                     ← one dir per skill; all three CLIs require <name>/SKILL.md
│   ├── git-push/SKILL.md       ← automatic GitLab/GitHub push
│   ├── gcloud/SKILL.md         ← gcloud/kubectl are NOT installed here: run them via the google/cloud-sdk docker image (creds + kubeconfig under ~/.config/gcloud-cli); Logging / Pub/Sub / Monitoring query templates
│   ├── ground/SKILL.md         ← /ground pre-implementation grounding check + scope_files: blast-radius contract (enforced by grounding-guard on every edit)
│   ├── parallel-design-agents/SKILL.md ← multi-agent workflow to explore different design options
│   ├── preflight/SKILL.md      ← environment verification checklist before starting work
│   ├── reviewer-rules/SKILL.md ← single source for the L1/L2/L3 review protocol (used by /ground + /deliver)
│   ├── review-judge/SKILL.md   ← after a /plan implementation or one /next-ticket slice, before /precommit: a reviewer subagent then a judge subagent, both one model tier below the main agent, see only the diff + the plan's Constraints/How It Fails (never Chosen Direction; the judge never sees the reviewer's notes); verdicts relayed verbatim, then the main agent fixes what was upheld. Claude Code only, no self-review fallback. `[unverified]` until a first real run
│   └── deliver/SKILL.md        ← /deliver (was /ship until 2026-12-02 — Claude Code reserves that name) test → L1/L2/L3 review → commit → push → open MR/PR (forge-routed; MR on by default, `--no-mr` / `--release[=name]` / `--target` flip it per run) → watch that push's pipeline and fix it until it settles, then answer the MR/PR's unresolved review threads (`--no-watch` to skip); a UI change gets a dev-server screenshot in the GitLab MR body (Step 4.7, `--no-screenshot` to skip)
│   └── deliver/pipeline-watch.sh ← /deliver Step 6: polls the pipelines of ONE sha until they settle, prints failed jobs + log tails and `PIPELINE_STATUS=`; once green it reads the MR/PR's review threads (`threads` when one is unanswered); `retry` re-runs a job once per sha; `reply` answers a thread (there is no resolve)
├── hooks/
│   ├── hooks.json              ← hook event declarations
│   ├── claude/
│   │   ├── stop-guard.sh       ← Claude Code Stop event hook (groups the session's writes by owning repo; every repo needs its own PASS receipt)
│   │   ├── grounding-guard.sh  ← Claude PreToolUse hook (gate 1: blocks first un-grounded edit; gate 2: blocks every later edit outside /ground's scope_files: contract; repo resolved from the FILE, first edit into another repo refused once with that repo's rules; reads markers from conversation text only)
│   │   ├── context-budget-guard.sh ← Claude PreToolUse hook (advisory: reminds to /clear when session grows large)
│   │   ├── handoff-reminder.sh ← Claude SessionStart hook (after /clear: offer /resume+/handoff or transcript rebuild)
│   │   ├── secret-redact.sh    ← Claude PostToolUse hook (rewrites Bash output to scrub credentials before the model/transcript sees them)
│   │   ├── stack-rules.sh      ← Claude SessionStart hook (emits ONLY the detected stack's rules file)
│   │   ├── review-gate.prompt.md ← Claude PreToolUse AGENT hook prompt (if: Bash(git commit *)): an independent reviewer reads the diff itself and refuses the commit on a concrete defect; replaces /deliver's self-review
│   │   └── review-diff.sh      ← review-gate's diff for a sibling repo (`<abs dir> cached|head`); replaces the `Bash(git -C * diff …)` allow rules, whose mid-rule `*` approved any inserted git option
│   ├── codex/
│   │   ├── stop-guard.sh       ← Codex CLI Stop event hook
│   │   ├── grounding-guard.sh  ← Codex PreToolUse hook (blocks first un-grounded apply_patch; also refuses a patch whose targets leave the scope_files: contract)
│   │   ├── context-budget-guard.sh ← Codex advisory (reminds to start fresh; PreToolUse/Bash only)
│   │   └── handoff-reminder.sh ← Codex SessionStart hook after /clear
│   ├── agy/
│   │   ├── hooks.json          ← agy named-hook registration, installed to ~/.gemini/config/hooks.json
│   │   ├── stop-guard.sh       ← agy Stop hook (blocks the stop if PRECOMMIT_STATUS=PASS absent)
│   │   ├── grounding-guard.sh  ← agy PreToolUse (write_to_file|replace_file_content|edit_notebook); same two gates, answered as JSON decisions
│   │   ├── context-budget-guard.sh ← agy PreInvocation advisory (injects an ephemeralMessage)
│   │   └── shared-guard-adapter.sh ← translates agy's JSON contract ↔ the shared guards' exit codes
│   └── shared/
│       ├── branch-guard.sh     ← blocks WRITE commands + non-doc edits on master/main (reads pass); a file edit is judged by the branch of the repo that OWNS the file, not cwd's
│       ├── glab-guard.sh       ← blocks the `glab` CLI, redirects to curl + $GITLAB_TOKEN
│       └── secret-guard.sh     ← blocks `security dump-keychain` (the one dump redaction cannot cover)
├── rules/                      ← installed to ~/.claude/dotai-rules/, NOT ~/.claude/rules/
│   ├── laravel.md              ← Laravel-specific guidelines   ┐ exactly ONE of these
│   ├── vue.md                  ← Vue.js-specific guidelines    ├ loads per session,
│   └── node.md                 ← Node.js-specific guidelines   ┘ chosen by stack-rules.sh
└── docs/                       ← NOT installed; reference material and templates
    ├── ABLATION.md             ← what was cut from the prompt layer, why, and the re-add rule
    └── reviewer-rules.example.md ← project-specific reviewer rules to copy into a project repo
```

**Retired hooks — do not re-add without reading `docs/ABLATION.md`.**
`read-dedup-guard.sh` (Claude + agy) and `complexity-guard.sh` were deleted in the
2026-08 ablation: the first duplicated file-state tracking the harness now does
natively (and its "Edit the file first" escape hatch was wrong in exactly the case
that needs a re-read), the second was **provably inert** — it read
`CLAUDE_TOOL_NAME`, which Claude Code never sets, so its `case` never matched.
`tests/agy-hook-contract.test.sh` now asserts all three files stay absent.

**Credential handling — why two hooks, not a rule.** On 2026-08-06 a
`security dump-keychain` inside a live session wrote a working GitHub PAT into the
transcript in plaintext. The token had been stored, by mistake, as a keychain
item's *service name* — an attribute, which `dump-keychain` prints, rather than
the protected password blob. Transcripts are plaintext JSONL under
`~/.claude/projects/` **and are sent to the model provider**, so the only remedy
was revoking the token; deleting the local copy achieved nothing.

The lesson is that a credential reaching the transcript has already left the
machine, which makes "remember not to print secrets" the wrong shape of fix —
it has to be intercepted, not requested. Hence:

- `shared/secret-guard.sh` (PreToolUse) blocks **only** `security dump-keychain`.
  Narrow on purpose: that is the single command whose output contains an
  unbounded set of secrets in *unknown* formats, so redaction has nothing to
  match on. Targeted `find-generic-password` stays allowed — `/deliver` reads the
  GitHub token that way.
- `claude/secret-redact.sh` (PostToolUse) replaces the tool result via
  `updatedToolOutput`, scrubbing known shapes (`github_pat_`, `ghp_`, `glpat-`,
  `sk-ant-`, `AKIA`, `xox*`, PEM headers). Rewriting the output is the *only*
  mechanism that withholds a value at this event — **PostToolUse `exit 2` cannot
  block, the tool has already run**. It is registered for `Bash` alone; redacting
  a `Read` would show the model `[REDACTED:…]` as a file's real content, which it
  could then write back on the next `Edit`.

`secret-guard` is shared, so it installs and registers on **all three** CLIs (agy
via `shared-guard-adapter.sh` — its `exit 2` is invisible to agy otherwise).
`secret-redact` is **Claude Code only**: `updatedToolOutput` has no Codex or agy
equivalent, and a port would be an inert file of the kind §agy Hook Contract
already warns about.

**Status: `[unverified]`.** Both are registered and exercised directly against
real payloads (`tests/secret-guard.test.sh`, 26 assertions; synthetic credentials
only — never put a live one in a fixture, the repo is pushed and git history is
permanent). Neither has been **observed firing in a live session**. To confirm,
after `bash install.sh` and a restart:

```bash
# expect the guard's block message, not keychain contents:
security dump-keychain | head -3
# expect [REDACTED:gitlab-pat] instead of the value:
echo "glpat-AAAAAAAAAAAAAAAAAAAA"
```

**`/ship` is now `/deliver` — a built-in took the name (2026-12-02).** Claude
Code 2.1.330 reserves `ship`, `ship-local` and `steward` for bundled skills and
does not load a user skill with one of those names. dotai's `ship` was installed
correctly and was dead: `/ship` ran the built-in, which wants `gh` (not installed
here) and fell back to a review that commits nothing. Nothing warned.

A reserved name cannot be overridden. The docs say so, and a personal skill and
a project skill named `ship` were both `[probed]` absent from the loaded set.
`disableBundledSkills` would turn off every bundled skill. So the skill was
renamed on all three CLIs, to keep one name. `deliver` is `[probed]` to load on
2.1.330 as a project skill. It is `[unverified]` on Codex and agy, and as an
installed personal skill until `bash install.sh` has run.

Two mechanisms came with it:

- `scripts/lib/retired-skills.sh`, sourced by all three installers, removes the
  old `ship/` directory. Without it Codex and agy keep a stale `/ship` that
  still answers. It deletes only when `SKILL.md` says `name: ship` and carries
  dotai's description; any other `ship` skill is kept and named.
- `scripts/claude/skill-probe.sh` reads the `skills` / `slash_commands` arrays
  of the headless init record and names every dotai skill or command that is
  not there. A static list of reserved names could not have caught this — `ship`
  was on no list until it was taken. Report only, always exit 0; "could not
  verify" is a third outcome, never a pass. `[probed]`: run before installing,
  it named `/deliver` (4 s, one Haiku turn).

Known limits:
- The arrays hold names, not sources. A built-in that took a name and was still
  listed under it would pass. Not observed.
- Claude Code only. Codex and agy have no verified machine-readable listing, so
  a collision there is found by hand. Do not port the probe as a copy.
- It runs from the top-level `install.sh`, not `scripts/claude/install.sh`. The
  suites run that sub-installer directly, and a probe there would make a real
  CLI call on each run. `DOTAI_SKILL_PROBE=off` skips it.
- `deliver` is a plain word too and could be taken the same way. The probe would
  say so at the next install, not before.

`tests/skill-probe.test.sh` (64 assertions, fixtures only — no live CLI call).
Dated notes below that say `/ship` describe what was true then.

**`/deliver` watches the pipeline — 2026-12-08, `[unverified]`.** `/deliver`
ended when the MR/PR was open, and the pipeline's errors were found later by
hand. Step 6 now watches the pipeline of the pushed sha and loops fix → commit
→ push until it settles. The watching is `skills/deliver/pipeline-watch.sh`,
not prose, because two mistakes are easy to make by hand: reading the previous
push's pipeline as this one's, and calling a green branch pipeline done before
the MR pipeline exists. Only a pipeline whose sha matches counts, and a
non-failed end state needs two polls that agree.

The owner's limits: at most three fix rounds; an infra failure is retried once
per job (`retry`, keyed on sha + job name, since GitLab gives a re-run a new
id); 60 minutes in total per sha (`$GIT_DIR/dotai-pipeline-watch`); never
weaken a test or the CI config, never force-push, never merge.

It is a skill step, not a hook, so an agent can still skip it. A Stop hook was
rejected for now: a 20-minute pipeline would refuse the stop over and over,
which is the 2026-10-01 loop again. Promote it only after Step 6 is skipped
twice.

Waiting is priced by how often the command returns, since each return re-reads
the session context. So on Claude Code Step 6 runs one background call with
`DOTAI_PIPELINE_TIMEOUT=3600` and is called back when it exits; Codex and agy
keep nine-minute foreground calls. That the harness calls back after a
background command is `[doc]` (the Bash tool's own description), not yet seen
from an installed `/deliver`.

A repo with no CI config is not waited on (2026-12-08): dotai PR #63 was
watched for the full 90 seconds although the repo has no workflows. When the
work tree holds no `.gitlab-ci.yml` / `.github/workflows/*.y(a)ml` and the
forge's first answer shows no pipeline for the sha, the script answers `none`
at once. The forge is always asked first, so a GitLab project whose CI file
lives outside the repo is still watched once its pipeline exists.

A merged MR/PR ends the watch (owner's rule, 2026-12-08). A session had kept
a shell loop polling the two post-merge pipelines on the target branches
after both MRs were merged. The script now asks the forge for the MR/PR state
on every poll and answers `merged` (exit 0); an unreadable MR is not merged.
Step 6 also says not to watch a target-branch pipeline by hand.

A green pipeline is not a finished delivery while a reviewer waits
(2026-12-10). nxl-shipping-server !983 was reported delivered while a
review-bot thread was blocking its merge: Step 6 only read pipelines. With an
MR/PR the script now reads its review threads once the pipeline is green and
answers `threads` (exit 5) when one is resolvable, unresolved, and its last
note is not by the token's own user. The skill then fixes or rebuts each
thread and replies through `pipeline-watch.sh reply`; review fixes share the
three-round cap with pipeline fixes. Three decisions worth keeping:

- **Answering ends the script's interest; resolving is never done.** The
  script has `reply` and no resolve, and a test fails if one appears.
  Resolving the last thread can release an auto-merge, which is merging by
  another name. (Pushing a fix also cancels an auto-merge the user had set —
  Step 6 says to report that, not to set it again.)
- **GitLab system notes are not answers.** When a push changes a commented
  line GitLab adds "changed this line in version 2 of the diff" to the thread
  under the pusher's name. Counted as a reply, every thread a fix touches
  would be answered without a word. The fixtures did not have this shape; the
  real payload of !983 did.
- **When the reviewer posts differs per repository** (owner's correction,
  2026-12-10): on !983 the bot posted at +5 min and the pipeline went green at
  +9, but a reviewer started by the pipeline's success always comes after it.
  So the script waits up to `DOTAI_REVIEW_GRACE` (300 s) from the first green
  (`green <sha> <ts>` in `$GIT_DIR/dotai-pipeline-watch`, shared across
  calls) and leaves early only when somebody else has spoken and two looks in
  a row found nothing waiting. A repo with no reviewer pays the full wait
  unless the call sets it to 0.

`tests/deliver-pipeline-watch.test.sh` (170 assertions) drives the script with
a fixture `curl`. `[probed]` on 2026-12-10 against a live GitLab: `watch`
printed pending → running → success for an MR pipeline and `merged` for a
merged MR, with ids matching the MR page; the thread filters were run over
the real discussions payload of !983. Still `[unverified]`: `threads` and
`reply` end to end on GitLab (the thread was resolved before the new script
could be run), and everything on GitHub — its shapes come from the API docs,
including `reviews{totalCount}` without a page size. GitHub covers Actions
only; its token needs `Actions: Read-only` (`Read and write` to retry) and
`Pull requests: Read-only` (`Read and write` to reply).

**`/deliver` attaches a frontend screenshot — 2026-12-08, `[unverified]`.**
Step 4.7 runs when the diff holds a UI file (`vue|tsx|jsx|css|scss|html`) and
`package.json` has a `dev` script. The agent screenshots the local dev server
(claude-in-chrome on Claude Code, headless Chrome elsewhere) and Step 5 embeds
it through GitLab's uploads API. GitHub has no REST API for PR images, so
there the local path is reported instead.

The owner's rules: it never blocks the MR/PR, a missing picture is not noted
in the body (the final report says why), only a dev server the step started
itself is killed, and staging or production is never captured.

`tests/deliver-forge-detect.test.sh` pins the wording and runs the UI-file
filter. No screenshot has been taken or uploaded by an installed `/deliver`
yet. To confirm, `/deliver` a `.vue` change in a GitLab repo and check that
the MR description shows the image.

**Where reviewer rules live.** The L1/L2/L3 checklist was inlined in both
`ground` and `ship` and had already drifted between them, while naming one
project's tables and lock keys — which then loaded in every unrelated repo,
because `rules/` and `skills/` are global and nothing filters them by path.

Now: the stack-agnostic protocol is the `reviewer-rules` **skill** (one copy, and a
skill rather than a `rules/*.md` file because Codex has no `rules/` mechanism, so
any hardcoded `~/.claude/rules/...` path would be wrong there). Project-specific
rules are discovered from the project itself — `.claude/reviewer-rules.md` or a
`## Reviewer Rules` section in its `CLAUDE.md`. `docs/reviewer-rules.example.md`
holds the previous Laravel/NestJS content as a template to copy into that project.
`tests/reviewer-rules.test.sh` fails if project-specific assets reappear anywhere
under `skills/` or `rules/`.

**Installation:**

```bash
# Claude Code (default)
bash install.sh

# Codex CLI
bash install.sh --codex

# Antigravity CLI
bash install.sh --agy

# All CLIs
bash install.sh --all
```

**What each installer does:**
- Copies files to recognized locations (`~/.claude/`, `~/.codex/`, `~/.gemini/`)
- Installs commands, skills, hooks, and rules for the selected CLI
- Merges hook configurations into settings files

**Skill layout — all three CLIs agree, and a wrong layout fails silently:**

| CLI | Skills root | Verified by |
|---|---|---|
| Claude Code | `~/.claude/skills/<name>/SKILL.md` | skill list reload |
| Codex | `~/.codex/skills/<name>/SKILL.md` | `codex exec` skill list |
| Antigravity | `~/.gemini/config/skills/<name>/SKILL.md` | `agy -p` skill list |

A flat `skills/<name>.md` is **never discovered** — no warning, the skill just
does not exist. agy's global root is `~/.gemini/config/`, **not** `~/.gemini/`
(the `agy` binary carries the template `{appDataDir}/skills/{skill_name}/SKILL.md`).
`tests/skills-install.test.sh` locks all three layouts down, including cleanup of
the legacy flat files.

---

## Owner's Tech Stack

- **Backend:** Laravel (PHP)
- **Frontend:** Vue.js (JS + TS)
- **Services:** Node.js
- **Rule:** one repo = one tech stack (no monorepo)

Tech stack detection logic for `/precommit`:
- Has a **git-tracked** `.claude/commands/precommit.sh` → run that (mode `project`)
- Has `artisan` → Laravel
- Has `package.json` + `vite.config.*` → Vue
- Has `package.json` → Node.js
  - Runner from the lockfile; only scripts the `package.json` declares run.
  - **`workspaces` declared → the scripts come from the workspaces that own the
    pending files**, run from inside each; root's scripts run only for files
    outside every workspace. A workspace with neither build nor test says so;
    if none ran anything the run degrades to generic mode. Lint failures are
    attributed by repo path, workspace-relative path, or `parent/basename` —
    never a bare basename.
- Has `tests/*.test.sh` → shell
- None of the above → **generic**: conflict markers, parse errors (`*.sh`, `*.json`,
  `*.py`) and credential shapes across the pending files. No build, no tests,
  because there are none — and it says so on the PASS line and records
  `mode=generic` in the receipt.

**Scope contract & stale-receipt delta — status `[unverified]`.** Both landed
2026-09-07 and are exercised by their suites against real payloads
(`tests/grounding-guard.test.sh` 52 assertions, including the Codex and agy ports
driven with their own payload shapes; `tests/precommit.test.sh` 164), but **neither
has been observed firing inside a live session** — registration and a passing
suite are not the same evidence, which is the lesson of the retired
`complexity-guard`. To confirm, after `bash install.sh` and a restart:

```bash
# 1. /ground with a deliberately narrow scope, then edit something outside it —
#    expect the "Outside the scope you declared" block naming the file:
#      scope_files: README-nonexistent.txt
#      GROUNDING_STATUS=PASS
# 2. /precommit to PASS, then edit one file, then let the session stop —
#    expect the block to name that file under "Changed since that PASS:".
```

**Workspace-aware node mode & the stop-guard refusal breaker — status
`[unverified]`.** Both landed 2026-10-01 after nxl-shipping-client (a monorepo
whose root `lint` delegates to `apps/legacy`): a change confined to `apps/next`
was graded by legacy's 375 pre-existing lint errors, a bare-basename collision
(`picking.js`) pinned one on the change, the receipt went FAIL with no honest
way to clear it, and stop-guard refused **nine** consecutive stops while the
agent was waiting on the user. Now `/precommit` runs the owning workspaces'
scripts, and every `stop-guard.sh` gives up after two refusals of the *same*
FAIL receipt on the *same* tree — the third stop is allowed with a warning that
says the receipt still reads FAIL (counter: `$GIT_DIR/dotai-precommit-refusals`,
reset by any tree or receipt change, removed by a PASS). Exercised by
`tests/precommit.test.sh`; not yet observed in a live session. To confirm:

```bash
# 1. in a monorepo, edit one workspace only, run /precommit —
#    expect "Root scripts skipped" and steps labelled "(apps/<ws>: build)".
# 2. with a FAIL receipt nothing can clear, let the session try to stop 3× —
#    expect "Refusal 1 of 2", "Refusal 2 of 2", then a stop with the
#    "stop-guard gave up" systemMessage (Claude) / a plain allow (Codex, agy).
```

**Cross-repo gates — the repo is the file's, not cwd's — status `[unverified]`
for the new paths, with two parts `[probed]`.** Landed 2026-10-05 after
nxl-shipping-server MR !891 was built from an nxl-shipping-client session: the
server's CLAUDE.md (no `app(Foo::class)`), its reviewer rules, its memory and
its CI pre-check all lived on the other tree, and every dotai gate waved the
server files through as "outside the working tree" — no grounding, no scope,
no `/precommit`, and branch-guard judged cwd's branch rather than the
server's. Blocking cross-repo edits was rejected (one feature spans frontend
and backend), so instead:

- `grounding-guard` (all three CLIs) resolves the owning repo from the file's
  path; a foreign file is declared as `../other/…` or absolute (never by a
  pattern relative to its own root), and the **first** edit into a foreign repo
  is refused once with that repo's `CLAUDE.md` + `.claude/reviewer-rules.md`
  on the verified channel (exit 2 / `deny` reason). PreToolUse
  `additionalContext` is documented but was not relied on.
- `stop-guard` (all three) groups the session's writes by owning repo and
  requires each repo's own PASS on its own tree; a block names the repo and
  the `cd <root> && bash …/precommit.sh` to run.
- `branch-guard` judges a file edit by the branch of the repo that owns it.
- `/deliver` builds the MR/PR body from `.gitlab/merge_request_templates/Default.md`
  or `.github/pull_request_template.md` when present (the forge applies them
  only in its web UI), and says one `/deliver` ships one repo.

Two things were **observed live** in the dotai session that built this, so
they are `[probed]`, not assumed: (1) gate 2 of `grounding-guard` fired for
real ("Outside the scope you declared") — the first live sighting, upgrading
the 2026-09-07 `[unverified]` above; (2) its "declared scope" listing held ~40
junk patterns lifted from tool results, and its own refusal text (which names
`GROUNDING_STATUS=PASS`) satisfied gate 1 on the next attempt — the same
self-satisfying loop stop-guard had already closed for `PRECOMMIT_STATUS`. The
Claude guard now reads markers from the conversation's own text blocks (the
assistant's and the user's); Codex/agy still scan the raw transcript. Also
`[probed]`: Claude Code appends a response's blocks to the JSONL only after
its tool call runs, and two assistant text blocks carrying the declaration
were never written at all — the session was unblocked by the user pasting the
declaration, which is why user text counts.

**Mentions are not declarations — 2026-10-31, `[probed]`.** Restricting the
search to conversation text was not enough. A session that only *discussed*
this guard had already met gate 1 through an inline
`` `GROUNDING_STATUS=PASS` `` in an answer, and gate 2 then cached three
fragments of prose (`` ` 就能擴大。 ``…) as the whole scope. The same class
existed in two more places. Invoking `/ground` injects its SKILL.md as an
`isMeta` user record, and that file's example declaration sits on lines of
its own. Codex/agy matched their own refusal text ("…then emit
GROUNDING_STATUS=PASS.") anywhere in the raw transcript.

All three CLIs now treat only a declaration on a line of its own as one, via
`extract_scope()` / `grounding_markers()`, identical in each copy and
parity-locked. A line counts when it is preceded by nothing but indentation,
or by `"` where a raw JSON string begins. The Claude guard also skips `isMeta`
records. The fix was replayed against the real transcript and dropped exactly
the three junk patterns. Two old fixtures had encoded a literal backslash-n
and were corrected.

Assistant declarations went missing from the JSONL again in this session,
twice. Both times the session was unblocked by the user pasting the
declaration. So that is now `[probed]` ×3: write the declaration expecting
the user may need to paste it.

**Declaring through a Bash input — 2026-12-01, `[probed]` against a real
transcript, `[unverified]` as an installed hook.** The paste had become the
norm: a memory in another project told sessions to ask for it after the second
refusal, and one asked before editing anything. Missing text was reproduced a
fourth time in the session that built this (two declarations, neither in the
JSONL). In that same JSONL every Bash `tool_use` input of the running turn was
already on disk. So the Claude guard's `scope_source` now also reads an
assistant Bash call whose command opens with `cat <<'DOTAI_GROUND'`. The fixed
first line is what keeps a fixture heredoc or a `grep` from declaring; a
tool_result still counts for nothing, including that call's own output. Both
refusal messages point there and say not to ask for a paste.

The new guard was run against the live session's transcript and read a
declaration made this way. It has not been observed after `bash install.sh`.
Whether `cat <<'DOTAI_GROUND'` runs without a permission prompt in every
permission mode is also unverified. Codex and agy are unchanged: they scan the
raw transcript, which already includes tool inputs.

Suites: `tests/grounding-guard.test.sh` (70), `tests/precommit.test.sh` (187), `tests/branch-guard.test.sh` (70),
`tests/deliver-forge-detect.test.sh` (51). To confirm the new paths live:

```bash
# 1. from repo A on a feature branch, /ground declaring  scope_files: ../B/app/x.php,
#    then edit ../B/app/x.php — expect ONE refusal carrying B's CLAUDE.md, then the retry passes.
# 2. let the session stop — expect stop-guard to name B and "Run /precommit THERE".
# 3. with B on master, edit a file in B from A — expect branch-guard's block naming B.
```

**review-gate — the reviewer is not the author — status `[probed]`.** Landed
2026-10-31. `/ship` Step 2.5 had the agent that wrote a change review its own
diff, and only a prompt made it run at all. A prompt-type hook does not fix
that: it judges from the transcript only, and the transcript is the author's.
An **agent** hook does. The harness spawns it, it runs `git diff` itself, and it
reads `reviewer-rules` plus the project's own rules. It sits at PreToolUse with
`if: "Bash(git commit *)"`, not on Stop. A Stop agent hook that could not be
satisfied refused 9× in a row in a probe, and `stop_hook_active` turned out to be
true on *every* stop after a block, so it cannot serve as a breaker. At
PreToolUse a deny refuses only that commit, so the session can still stop, and
the user committing by hand is the escape hatch.

Observed live on 2.1.309 against the installer's own output:
- a planted bug was denied with `path:line [L1]`
- a clean diff was allowed and committed
- `cd ../B && git commit` was reviewed in B via `git -C`
- `git status` never spawned it
- Sonnet cost $0.008–0.04 per commit, 3.5–5.5 s

The reviewer runs in don't-ask mode, so every command it needs has an exact
allow rule. In the probe, an unallowed `git -C … diff`, `cd … && git diff` or
`Read` of the skill was refused, and the reviewer then fails closed.
`tests/review-gate.test.sh` locks the prompt's commands to those rules.

**No `*` mid-rule (2026-11-02).** The sibling-repo rules were
`Bash(git -C * diff --cached …)`, and Claude Code 2.1.309 flagged them at
startup: "allows any option at its *". The binary's full text says a `*` with
command text after it matches any options inserted there, and that for git
`-c` and `--exec-path` can run arbitrary commands. So
`git -C . -c core.fsmonitor=<cmd> diff --cached …` was auto-approved, for the
main agent too, since the rule is global. Now `hooks/claude/review-diff.sh`
takes `<absolute dir> cached|head` behind a trailing-`*` rule and refuses
anything else. The installer prunes the old pair, and the suite fails on any
Bash allow rule with a mid-command `*`. Whether the reviewer picks the wrapper
correctly for a sibling-repo commit is `[unverified]` live.

Fail-closed is a **deliberate exception** to reviewer-rules L2 "Guards fail OPEN".
That rule exists because escaping a block usually needs the blocked tool. Here
the escape is the user committing by hand, and a PreToolUse deny cannot trap the
session. What happens when the hook itself errors or times out (an API outage,
say) is unverified.

**Also observed firing from the installed `~/.claude/settings.json` in an
interactive session (2026-10-31).** The test was a dry run of PR #55's own
diff in a throwaway worktree.
- The clean diff committed. Only timing shows the review ran: 14 s for a
  `git commit -q`, and an allow leaves no transcript record, so this is
  indirect.
- The same diff plus a planted `"Bash(*)"` allow rule was refused at
  `install.sh:244 [L2]`. That is direct evidence.

The reviewer also pointed out that `tests/review-gate.test.sh` would not have
caught the planted rule. The suite now asserts the installer grants exactly the
reviewer's rules and nothing more.

Known limits:
- Not in `hooks/hooks.json` (the plugin manifest), on purpose. An agent hook's
  prompt can only be inline there, which means a second copy that drifts.
  Whether `${CLAUDE_PLUGIN_ROOT}` expands inside a prompt is also unverified.
  The installer is the only registration path.
- `git -c … commit`, `commit-tree` and scripts are not matched.
- A sibling repo's own rules files may be unreadable, because they sit outside
  the working dirs. The reviewer is told to say so.
- Codex/agy have no agent hooks, so `/deliver` keeps a self-review there, labelled
  as one.

⛔ **Never write a precommit script (or a Makefile, or a test runner) into a repo
to give the gate something to pass.** On 2026-08-21 detection failed in a
stackless repo, `/precommit` returned FAIL, stop-guard refused the stop, and the
agent authored `.claude/commands/precommit.sh` in that repo and graded its own
work with it. Generic mode is the fallback; the override is honoured only when
git tracks it, so a script invented mid-session is ignored with a warning.

`tests/precommit.test.sh` (187 assertions) pins generic mode, that an unstaged rename is not a syntax error, the tracked-only
override rule, workspace-aware node mode, the refusal breaker (and its textual
parity across the three guards), and the receipt fingerprint — which all three
`stop-guard.sh` files recompute inline, so a drift there fails **closed**: every
PASS mismatches and the gate blocks forever. It also pins the receipt's **file manifest**
(`file=<sha256>\t<path>` per pending file, plus `ts=`/`session=`/`branch=`),
which is what lets a blocked stop name the files that moved since the PASS
instead of demanding a blind full re-run. The manifest is reporting only — the
decision still rests on `tree=` alone, so a bug in the delta cannot open the
gate. The Claude guard is exercised live in that test; the
Codex and agy copies are only checked for textual parity, since they answer with
JSON decisions rather than exit codes.

---

## Design Principles

1. **Fill gaps, don't reinvent** — do not rewrite functionality already covered by official skills
2. **Enforce with code, not prompts** — quality gates use hooks, not CLAUDE.md rules
3. **Complement official skills** — dotai's role is to fill gaps; the complete workflow is:
   ```
   /feature-dev → /ground → (grounding-guard auto-enforces) → implement
                → /precommit → (stop-guard auto-enforces) → git commit
   ```
   `grounding-guard` is the front-of-work mirror of `stop-guard`: it blocks the
   first non-doc code edit of a session until `/ground` emits `GROUNDING_STATUS=PASS`
   (verifies existing patterns + data/IDs before writing). See `plan-grounding-guard.md`.
4. **Extensible** — adapters for Antigravity CLI (agy) and other tools can be added later, sharing the same core `commands/` and `hooks/` logic

---

## Recommended Development Order

1. Create `plugin.json` (Claude Code plugin manifest)
2. Implement `commands/precommit.md` (do this first — stop-guard depends on its output format)
3. Implement `hooks/hooks.json` + `hooks/stop-guard.sh`
4. Implement `install.sh`
5. Write `README.md`
6. Test in a real project

---

## LSP (Language Server Protocol) Integration

**⚠️ Claude Code Only (v2.0.74+)**

Claude Code now supports LSP for real-time code intelligence. This allows Claude to understand code structure, type definitions, and symbol relationships instead of relying on text search.

*Note: Antigravity CLI and Codex CLI do not yet have native LSP support. Future roadmap includes MCP-based LSP Bridge for those CLIs.*

**Supported Languages:**
- PHP/Laravel (via Intelephense)
- TypeScript/JavaScript (via TypeScript LS)
- Vue 3+ (via Vue LS)

**Setup (Claude Code only):**
```bash
# 1. Install all LSP servers
bash scripts/install-lsp.sh

# 2. Enable LSP in your shell
export ENABLE_LSP_TOOL=1

# 3. Make permanent - add to ~/.zprofile
echo 'export ENABLE_LSP_TOOL=1' >> ~/.zprofile
```

**Benefits:**
- Symbol lookup: 50ms instead of 45 seconds (text search)
- Real-time type error detection during edits
- Accurate function signatures and return types
- Fewer "wrong approach" reversals in code reviews

**Configuration:**
- All LSP settings are in `.claude/plugins/lsp/.lsp.json`
- Each language server is pre-configured for this project
- See `docs/LSP_SETUP.md` for detailed troubleshooting

**Integration with dotai Workflows:**
- `/precommit` can now validate type errors from LSP before commit
- `stop-guard` hook checks LSP diagnostics to prevent merging broken code
- Code review sessions benefit from accurate type context

**Future: Antigravity CLI & Codex CLI Support**
- Waiting for native LSP or official MCP LSP Bridge support
- Will implement via [Codex LSP Bridge](https://glama.ai/mcp/servers/CesarPetrescu/lsp-mcp) when ready

---

## Future Scope (Out of Scope for Now)

- Adapters for Antigravity CLI and other AI CLIs
- `/analyze-log` command (production issue diagnosis)
- Support for additional tech stacks (Go, Python, etc.)

---

## §agy Hook Contract

agy's hook system is **not** the Claude/Codex one. An earlier dotai relied on the
Claude-shaped assumptions and every agy guard was silently inert as a result.

Each claim below is marked with how it is known: **[probed]** = observed in a live
`agy -p` session, **[binary]** = string extracted from the `agy` executable,
**[doc]** = agy's built-in `agy-customizations` guide only. Treat `[doc]`-only rows
as unverified.

**Where config lives.** agy's global customization root is `~/.gemini/config/`.

| What | Path | Verified by |
|---|---|---|
| Lifecycle hooks | `~/.gemini/config/hooks.json` | **[probed]** a `Stop` hook there fires |
| Skills (= slash commands) | `~/.gemini/config/skills/<name>/SKILL.md` | **[probed]** `/dotai-probe` skill was invocable; **[binary]** `{appDataDir}/skills/{skill_name}/SKILL.md` |
| Global rules | `~/.gemini/config/AGENTS.md` | **[doc]** |

`antigravity-cli/settings.json` `.hooks.*` is **not** read: an `AfterAgent` probe
registered there did not fire in the same run where the `config/hooks.json` `Stop`
probe did. `settings.json` is still used for `.statusLine`.

**Event names** — only `PreToolUse`, `PostToolUse`, `PreInvocation`,
`PostInvocation`, `Stop` exist **[doc]**; `PreToolUse` and `Stop` **[probed]** to
fire. `AfterAgent` and `BeforeTool` **do not exist** — that is what the old
(since-retired) `read-dedup-guard`'s "needs BeforeTool verification" note was
really asking about, and the answer is that the event was never real.

**Config shape.** Top-level keys are hook *names*, not events:

```json
{ "dotai-stop-guard": { "Stop": [ { "type": "command", "command": "…" } ] } }
```

`PreToolUse`/`PostToolUse` wrap handlers in `{matcher, hooks:[…]}`; the other
three take a flat handler list.

**I/O contract — this is the part that bites.** agy passes JSON on stdin and reads
a JSON decision from **stdout**. The **exit code is ignored**, so a guard that
writes stderr and `exit 2` fails *open*.

| Event | Block with | Allow with |
|---|---|---|
| `PreToolUse` | `{"decision":"deny","reason":"…"}` **[probed]** — blocks, and `reason` reaches the model | `{"decision":"allow"}` **[probed]** |
| `Stop` | `{"decision":"continue","reason":"…"}` **[doc]** | any other decision **[probed]** |

Only `Stop`'s `continue` remains doc-only; `PreToolUse` `deny` is confirmed.
| `PreInvocation` | n/a — advise via `{"injectSteps":[{"ephemeralMessage":"…"}]}` **[doc]** | `{}` |

stderr is never shown to the user or the model, so advisory guards must return
their text as a `reason` or an `ephemeralMessage`.

**Payload keys are camelCase; tool arg keys are PascalCase.**

- Common: `conversationId`, `transcriptPath`, `workspacePaths`,
  `artifactDirectoryPath`, `modelName`
- `PreToolUse`: `toolCall.name`, `toolCall.args`, `stepIdx`
- `Stop`: `terminationReason`, `executionNum`, `fullyIdle`, `error`

**Tool names** **[probed]** (also **[binary]**: lowercased step type with the
`CORTEX_STEP_TYPE_` prefix stripped). Arg keys per tool are tabulated below:

| Purpose | agy tool |
|---|---|
| create file | `write_to_file` |
| edit in place | `replace_file_content` |
| read file | `view_file`, `view_file_outline` |
| shell | `run_command` |
| list dir | `list_dir` |
| search | `grep_search`, `code_search` |

There is no `write_file`, `edit_file`, `create_file`, `replace_in_file`, or
`read_file` — dotai matched those for a while and therefore matched nothing.

`tests/agy-hook-contract.test.sh` pins all of the above; `tests/agy-install.test.sh`
pins where the installer writes it.

### Tool arg keys — all observed from live PreToolUse payloads

Args are PascalCase, and **the path key differs per tool** — this is the detail that
silently breaks a guard, because a missed key yields an empty path and the hook
fails open.

| Tool | Arg keys |
|---|---|
| `view_file` | `AbsolutePath` |
| `write_to_file` | `TargetFile`, `CodeContent`, `Overwrite`, `Description` |
| `replace_file_content` | `TargetFile`, `StartLine`, `EndLine`, `TargetContent`, `ReplacementContent`, `Instruction`, `AllowMultiple`, `Description` |
| `run_command` | `CommandLine`, `Cwd`, `WaitMsBeforeAsync`, `BypassSandbox` |
| `list_dir` | `DirectoryPath` |
| `ask_permission` | `Action`, `Reason`, `Target` |

So a path is `TargetFile` for the edit tools and `AbsolutePath` for reads — the
guards check exactly those two.

**The `deny` path is confirmed to block.** With a `PreToolUse` deny registered on
the edit tools, agy left the target file untouched and reported back verbatim:

> "I attempted to use the file writing tool to create `created.txt` as requested,
> but the tool is currently being blocked by the system
> (**"DOTAI-PROBE-DENY: blocked on purpose"**)."

That also confirms `reason` reaches the model, which is why advisory guards put
their text there instead of stderr.

**Hook ordering note.** When two named hooks match the same tool, a `deny` from one
can short-circuit the other — a logging hook registered alongside a denying hook
did not always run. Do not rely on two hooks both executing for one tool call.

### Still unverified

A **ranged** `view_file` payload. Asked for specific lines, agy reaches for
`run_command` instead, so the range keys were never captured. Nothing depends on
this any more — the retired `read-dedup-guard` was the only consumer — but the gap
is recorded in case a future guard needs a `view_file` line range.

To capture a payload for any tool, log one live invocation:

```bash
cat > ~/.gemini/config/hooks.json <<'EOF'
{"probe":{"PreToolUse":[{"matcher":"*","hooks":[{"type":"command",
  "command":"cat >> /tmp/agy-args.jsonl; printf '\n' >> /tmp/agy-args.jsonl; printf '%s' '{\"decision\":\"allow\"}'"}]}]}}
EOF
cd /tmp && printf 'a\nb\n' > p.txt
agy -p "Read p.txt then change 'b' to 'B' in place." --dangerously-skip-permissions --print-timeout 300s
jq -c '{tool:.toolCall.name, argKeys:(.toolCall.args|keys)}' /tmp/agy-args.jsonl | sort -u
# then restore: cp <backup> ~/.gemini/config/hooks.json   (or: bash install.sh --agy)
```

> `agy -p` can take well over 90s per call. A timeout is not a quota error — raise
> `--print-timeout` (300s worked) before concluding anything is broken.

---

## §CLI Feature Gaps

### `handoff-reminder.sh` — agy and Codex

**agy** does not have a `SessionStart` event equivalent to Claude Code's
`source=clear` signal. This means there is no reliable way to detect that a new
session was started from `/clear` vs a fresh start. `handoff-reminder.sh` is
therefore **not implemented for agy** — the feature is inherently
Claude Code-specific.

If agy adds a post-clear session lifecycle event in the future, port
`hooks/claude/handoff-reminder.sh` using the same pattern.

### `stack-rules.sh` — Claude Code only

Conditional stack-rule loading exists because Claude Code auto-loads
`~/.claude/rules/*.md` unfiltered, and the fix is a `SessionStart` hook that emits
only the matching file. Neither sibling CLI needs or can host it:

- **Codex** has **no `rules/` mechanism at all**, so there is nothing loading
  unconditionally and nothing to filter.
- **agy** reads global rules from a single `~/.gemini/config/AGENTS.md`, not a
  directory, and has no `SessionStart` event (see `handoff-reminder.sh` above).

So `scripts/{codex,agy}/install.sh` deliberately do not reference `stack-rules.sh`.
That is an absence with a reason, not a missed parity item — do not "fix" it by
adding a copy that cannot fire.

**Status: `[unverified]`.** The `SessionStart` registration is in
`~/.claude/settings.json` and the hook has been run directly against real payloads
(`tests/stack-rules.test.sh`, 15 assertions), but it has **not yet been observed
firing inside a live session** — a matcher-less `SessionStart` entry is assumed to
match every source. To confirm, restart Claude Code in a Laravel or Vue repo and
check the stack-rules header appears in context:

```bash
# in a repo with ./artisan — after restarting Claude Code, ask:
#   "print the first line of any stack rules you were given"
# expect: "# Stack rules: laravel (auto-loaded by dotai stack-rules.sh …)"
```

### Hook trust — Codex only, and it can silently disable every guard

Codex gates each hook behind a trust prompt that neither Claude Code nor agy has.
At startup it shows *"Hooks need review — hooks can run outside the sandbox after
you trust them"* with **Trust all and continue** / **Review hooks** / **Continue
without trusting (hooks won't run)**. Choosing the last one writes
`enabled = false` into `~/.codex/config.toml`:

```toml
[hooks.state."/Users/<you>/.codex/hooks.json:pre_tool_use:0:0"]
trusted_hash = "sha256:…"
enabled = false
```

The key is `<hooks.json path>:<event_snake_case>:<group_index>:<hook_index>`, and
the indices are positions in the array `scripts/codex/install.sh` writes — which is
what makes an index → guard-name lookup reliable rather than a guess. **Split that
key from the right**: it embeds an absolute path, and a path containing a colon
shifts every field if you split from the left. `/hooks` inside Codex opens the
browser that toggles them back on (*"Turn hooks on or off. Your changes are saved
automatically"*). All of this is **[binary]** — read from the 0.153.4 executable,
not yet observed in a live session.

**Observed 2026-09-15:** `branch-guard`, `stop-guard`, `glab-guard` and
`context-budget-guard` had all been sitting at `enabled = false` on this machine.
Registered, on disk, correct — and completely inert, including both of the gates
this repo is built around. `hooks.json` looked perfectly installed the entire time.

So `scripts/codex/install.sh` now reads the state back after writing `hooks.json`
and names any guard that cannot run. It is **reporting only and never writes trust
state** — `enabled = false` is a security answer the user gave Codex about which
scripts may run outside the sandbox, and forging it would be dotai overriding a
human decision. An entry carrying a `trusted_hash` with no `enabled` key is *not*
reported: whether that means "trusted" or "new, awaiting review" is unverified, and
guessing either way would make the warning lie.

**Do not port this to Claude or agy.** Neither has a trust model — their hooks run
as soon as they are registered — so a copy would be an inert file of exactly the
kind §agy Hook Contract warns about. `tests/codex-hook-trust.test.sh` (17
assertions) fails if one appears.

### Commands — agy has no such concept

agy's customization types are Rules, Skills, Plugins, Hooks, and MCP servers.
There is no "commands" type; slash commands are resolved from **skills**. dotai's
`/precommit`, `/plan`, `/next-ticket`, `/handoff`, and `/prompt` are therefore
installed for agy as `~/.gemini/config/skills/<name>/SKILL.md`, with `name:`
injected into the frontmatter when the source `.md` only carries `description:`.
`~/.gemini/commands/` is removed on install — agy never read it.
