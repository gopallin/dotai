#!/usr/bin/env bash

# Covers commands/precommit.sh, and the receipt contract it shares with
# hooks/claude/stop-guard.sh.
#
# Written after 2026-08-21, when /precommit hit a repo with no detectable stack,
# returned "❌ Could not detect tech stack / FAIL", and the agent responded by
# writing its own .claude/commands/precommit.sh into that repo and grading its
# own work with it. The two behaviours that close that off — generic mode, and
# honouring a project override only when git tracks it — are asserted here.
#
# Also settles a claim both files used to make about a "tests/stop-guard.test.sh"
# that did not exist: the fingerprint parity between precommit.sh and
# stop-guard.sh is checked at the bottom, by running the real guard.
#
# Every credential below is SYNTHETIC. Never paste a real one into a fixture.

set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PRECOMMIT="$ROOT/commands/precommit.sh"
STOP_GUARD="$ROOT/hooks/claude/stop-guard.sh"

PASS=0
FAIL=0
ok()  { PASS=$((PASS+1)); }
bad() { FAIL=$((FAIL+1)); echo "❌ $1" >&2; }

# -P: mktemp hands back /var/folders/… on macOS while `git rev-parse
# --show-toplevel` reports the physical /private/var/folders/… . stop-guard
# compares the two as strings, so a logical path here makes it fail open and the
# parity checks at the bottom silently pass for the wrong reason.
TMPROOT=$(cd "$(mktemp -d -t dotai-precommit-test)" && pwd -P)
trap 'rm -rf "$TMPROOT"' EXIT

# A repo with no artisan, no package.json and no tests/*.test.sh — i.e. the
# situation that used to be a dead end. On a feature branch, because stop-guard
# skips its whole check on master/main.
new_repo() {
  local d="$TMPROOT/$1"
  mkdir -p "$d"
  git -C "$d" init -q
  git -C "$d" config user.email test@example.com
  git -C "$d" config user.name  test
  echo "# fixture" > "$d/README.md"
  git -C "$d" add README.md
  git -C "$d" commit -qm init
  git -C "$d" checkout -q -b feature/work
  printf '%s' "$d"
}

# Runs the pipeline inside a repo, leaving its output in $OUT and its exit
# status in $RC. Not a command substitution: that would put RC in a subshell.
OUT=""
RC=0
run_precommit() {
  local d="$1"
  OUT=$(cd "$d" && env -u DOTAI_PRECOMMIT_DISPATCHED ENABLE_LSP_TOOL=0 bash "$PRECOMMIT" 2>&1)
  RC=$?
}

receipt_field() {
  sed -n "s/^$2=//p" "$1/.git/dotai-precommit" | head -1
}

# ── Generic mode passes, and says exactly what it did not do ──────────────────

D=$(new_repo generic-pass)
printf 'plain text\n' > "$D/notes.txt"
printf '{"a": 1}\n' > "$D/data.json"
printf '#!/bin/bash\necho hi\n' > "$D/tool.sh"
run_precommit "$D"

[ "$RC" -eq 0 ] && ok || bad "generic mode should exit 0, got $RC"
grep -Fq 'PRECOMMIT_STATUS=PASS' <<< "$OUT" && ok || bad "generic mode: no PASS line"
grep -Fq 'PRECOMMIT_MODE=generic' <<< "$OUT" && ok || bad "generic mode: mode line missing"
grep -Fq 'no build ran, no tests ran' <<< "$OUT" && ok \
  || bad "generic PASS must state that nothing was built or tested"
grep -Fq 'Pending files inspected: 3' <<< "$OUT" && ok \
  || bad "generic mode should report how many pending files it looked at"
[ "$(receipt_field "$D" status)" = PASS ] && ok || bad "receipt status should be PASS"
[ "$(receipt_field "$D" mode)" = generic ] && ok || bad "receipt mode should be generic"

# The whole point: it writes nothing into the repo it is checking.
[ -e "$D/.claude" ] && bad "generic mode created .claude/ in the target repo" || ok
[ -z "$(find "$D" -name '__pycache__' -print -quit)" ] && ok \
  || bad "generic mode left __pycache__ behind"
[ "$(cd "$D" && git status --porcelain | wc -l | tr -d ' ')" = 3 ] && ok \
  || bad "generic mode changed the working tree"

# ── Generic mode still fails on things that matter ────────────────────────────

D=$(new_repo generic-conflict)
{ printf 'a\n'; printf '<<<<<<< HEAD\n'; printf 'b\n'; printf '>>>>>>> other\n'; } > "$D/merged.txt"
run_precommit "$D"
[ "$RC" -ne 0 ] && ok || bad "conflict markers should fail"
grep -Fq 'PRECOMMIT_STATUS=FAIL' <<< "$OUT" && ok || bad "conflict markers: no FAIL line"
grep -Fq 'merged.txt' <<< "$OUT" && ok || bad "conflict markers: file not named"
[ "$(receipt_field "$D" status)" = FAIL ] && ok || bad "conflict markers: receipt not FAIL"

D=$(new_repo generic-json)
printf '{"a": }\n' > "$D/broken.json"
run_precommit "$D"
[ "$RC" -ne 0 ] && grep -Fq 'invalid JSON' <<< "$OUT" && ok || bad "broken JSON should fail"

D=$(new_repo generic-shell)
printf '#!/bin/bash\nif [ 1 -eq 1 ]; then\n' > "$D/broken.sh"
run_precommit "$D"
[ "$RC" -ne 0 ] && grep -Fq 'syntax error' <<< "$OUT" && ok || bad "broken shell should fail"

D=$(new_repo generic-python)
printf 'def f(:\n' > "$D/broken.py"
run_precommit "$D"
if command -v python3 >/dev/null 2>&1; then
  [ "$RC" -ne 0 ] && ok || bad "broken python should fail"
  [ -z "$(find "$D" -name '__pycache__' -print -quit)" ] && ok \
    || bad "python check must not compile to disk"
else
  [ "$RC" -eq 0 ] && ok || bad "no python3: unparseable .py should be skipped, not failed"
  ok
fi

# A credential shape fails the pipeline, and the report names the file and line
# WITHOUT echoing the value — printing it is what put a token in a transcript on
# 2026-08-06 (CLAUDE.md §Credential handling).
D=$(new_repo generic-secret)
SYNTH="ghp_$(printf 'A%.0s' $(seq 1 36))"
printf 'token = %s\n' "$SYNTH" > "$D/config.txt"
run_precommit "$D"
[ "$RC" -ne 0 ] && ok || bad "credential shape should fail"
grep -Fq 'possible credential in config.txt at line(s): 1' <<< "$OUT" && ok \
  || bad "secret_scan should name file and line"
grep -Fq "$SYNTH" <<< "$OUT" && bad "secret_scan echoed the credential" || ok

# ── Project override: tracked wins, untracked is refused ─────────────────────

# An untracked override is exactly what an agent writes to satisfy the gate, so
# it is ignored and generic mode runs instead.
D=$(new_repo override-untracked)
mkdir -p "$D/.claude/commands"
printf '#!/bin/bash\necho "SELF-GRADED"\necho "PRECOMMIT_STATUS=PASS"\n' > "$D/.claude/commands/precommit.sh"
run_precommit "$D"
grep -Fq 'Ignoring UNTRACKED' <<< "$OUT" && ok || bad "untracked override should be refused"
grep -Fq 'SELF-GRADED' <<< "$OUT" && bad "untracked override was executed" || ok
grep -Fq 'PRECOMMIT_MODE=generic' <<< "$OUT" && ok \
  || bad "untracked override should fall through to generic mode"

# Committed, it is the project's own pipeline and runs instead of detection.
D=$(new_repo override-tracked)
mkdir -p "$D/.claude/commands"
printf '#!/bin/bash\necho "PROJECT PIPELINE RAN"\nexit 0\n' > "$D/.claude/commands/precommit.sh"
git -C "$D" add .claude/commands/precommit.sh
git -C "$D" commit -qm "add project pipeline"
run_precommit "$D"
[ "$RC" -eq 0 ] && ok || bad "tracked override exiting 0 should pass"
grep -Fq 'PROJECT PIPELINE RAN' <<< "$OUT" && ok || bad "tracked override did not run"
grep -Fq 'PRECOMMIT_MODE=project' <<< "$OUT" && ok || bad "override should report mode=project"
[ "$(receipt_field "$D" mode)" = project ] && ok || bad "receipt mode should be project"

# A non-zero exit is a FAIL even with no protocol line…
D=$(new_repo override-fails)
mkdir -p "$D/.claude/commands"
printf '#!/bin/bash\necho "boom"\nexit 3\n' > "$D/.claude/commands/precommit.sh"
git -C "$D" add .claude/commands/precommit.sh
git -C "$D" commit -qm "add failing pipeline"
run_precommit "$D"
[ "$RC" -ne 0 ] && grep -Fq 'PRECOMMIT_STATUS=FAIL' <<< "$OUT" && ok \
  || bad "override exiting non-zero should fail"

# …and a declared PASS cannot override a non-zero exit.
D=$(new_repo override-lies)
mkdir -p "$D/.claude/commands"
printf '#!/bin/bash\necho "PRECOMMIT_STATUS=PASS"\nexit 1\n' > "$D/.claude/commands/precommit.sh"
git -C "$D" add .claude/commands/precommit.sh
git -C "$D" commit -qm "add lying pipeline"
run_precommit "$D"
[ "$RC" -ne 0 ] && ok || bad "declared PASS with non-zero exit must not pass"
[ "$(receipt_field "$D" status)" = FAIL ] && ok || bad "lying override: receipt should be FAIL"

# ── Laravel: resolve the toolchain, never assume pint + host php ──────────────
#
# Written after 2026-08-24, when the laravel arm met a repo that lints with phpcs
# and runs entirely in Docker. `./vendor/bin/pint` failed at second zero, the
# receipt went FAIL, and stop-guard then blocked every stop for the rest of the
# session with no reachable fix. These assert the rules that removed that dead
# end — not the shape of the output.

# A laravel fixture: artisan + a fake php on PATH, so the runner resolves to
# "host php" and the tests stay hermetic (no docker, no real PHP).
new_laravel_repo() {
  local d
  d=$(new_repo "$1")
  printf '#!/bin/sh\nexit 0\n' > "$d/artisan"
  mkdir -p "$d/bin" "$d/vendor/bin"
  # Fake php: records its argv so a test can prove `artisan test` was reached.
  printf '#!/bin/sh\necho "php $*" >> "%s/php.log"\nexit 0\n' "$d" > "$d/bin/php"
  chmod +x "$d/bin/php"
  printf '%s' "$d"
}

# $1=dir $2=exit code, $3.. = CSV rows after the header. Records argv so the
# scoping rule can be checked. Rows must not contain single quotes.
fake_phpcs() {
  local d="$1" rc="$2" r
  shift 2
  {
    printf '#!/bin/sh\n'
    printf 'for a in "$@"; do echo "$a" >> "%s/phpcs.argv"; done\n' "$d"
    printf 'echo "File,Line,Column,Type,Message,Source,Severity,Fixable"\n'
    for r in "$@"; do printf "echo '%s'\n" "$r"; done
    printf 'exit %s\n' "$rc"
  } > "$d/vendor/bin/phpcs"
  chmod +x "$d/vendor/bin/phpcs"
}

# Emits something that is not a CSV report at all — a real invocation failure.
fake_phpcs_broken() {
  printf '#!/bin/sh\necho "ERROR: the standard \\"nope\\" is not installed"\nexit 3\n' \
    > "$1/vendor/bin/phpcs"
  chmod +x "$1/vendor/bin/phpcs"
}

ruleset() { printf '<?xml version="1.0"?><ruleset name="p"/>\n' > "$1/phpcs.xml"; }

run_laravel() {
  local d="$1"
  OUT=$(cd "$d" && PATH="$d/bin:$PATH" env -u DOTAI_PRECOMMIT_DISPATCHED \
        -u PRECOMMIT_PHP_RUNNER ENABLE_LSP_TOOL=0 bash "$PRECOMMIT" 2>&1)
  RC=$?
}

# phpcs is used when there is no pint — the case that used to be an instant FAIL.
D=$(new_laravel_repo laravel-phpcs)
ruleset "$D"
fake_phpcs "$D" 2 '"src.php",2,1,warning,"Usage of ELSE IF is discouraged",X,5,1'
printf '<?php\n// touched\n' > "$D/src.php"
run_laravel "$D"
[ "$RC" -eq 0 ] && ok || bad "laravel+phpcs should pass, got rc=$RC: $OUT"
printf '%s' "$OUT" | grep -q 'Linter: phpcs' && ok \
  || bad "should name phpcs as the resolved linter: $OUT"
[ "$(receipt_field "$D" mode)" = "laravel" ] && ok \
  || bad "phpcs repo must stay mode=laravel, not fall back to generic"
grep -q 'artisan test' "$D/php.log" 2>/dev/null && ok \
  || bad "the test step must still run after lint"
printf '%s' "$OUT" | grep -q '1 warning' && ok \
  || bad "warning count must be surfaced on the PASS path: $OUT"

# The rule the real run exposed: an ERROR on a line the change never touched must
# not gate. phpcs lints whole files, so a three-line edit to a legacy file
# reports that file's pre-existing violations too.
D=$(new_laravel_repo laravel-legacy-error)
ruleset "$D"
fake_phpcs "$D" 2 '"legacy.php",9,1,error,"The closing brace must go on the next line",X,5,1'
printf '<?php\n// l2\n// l3\n// l4\n// l5\n// l6\n// l7\n// l8\n// l9\n' > "$D/legacy.php"
git -C "$D" add -A && git -C "$D" commit -qm base
# Touch line 2 only; the reported error is on line 9.
printf '<?php\n// CHANGED\n// l3\n// l4\n// l5\n// l6\n// l7\n// l8\n// l9\n' > "$D/legacy.php"
run_laravel "$D"
[ "$RC" -eq 0 ] && ok || bad "an error on an untouched line must not gate: $OUT"
printf '%s' "$OUT" | grep -q 'change did not touch' && ok \
  || bad "the non-gated error must still be reported: $OUT"

# ...but an error on a line the change DID add gates, and the suite must not run.
D=$(new_laravel_repo laravel-own-error)
ruleset "$D"
fake_phpcs "$D" 2 '"src.php",2,1,error,"Expected 1 space after IF keyword",X,5,1'
printf '<?php\nif(true){}\n' > "$D/src.php"
run_laravel "$D"
[ "$RC" -ne 0 ] && ok || bad "an error on an added line must fail the gate: $OUT"
[ "$(receipt_field "$D" status)" = "FAIL" ] && ok || bad "error run must write status=FAIL"
[ ! -f "$D/php.log" ] && ok || bad "artisan test must not run after lint failed"

# A real invocation failure is never mistaken for "no findings".
D=$(new_laravel_repo laravel-phpcs-broken)
ruleset "$D"
fake_phpcs_broken "$D"
printf '<?php\n// x\n' > "$D/src.php"
run_laravel "$D"
[ "$RC" -ne 0 ] && ok || bad "a phpcs that cannot run must fail the gate: $OUT"
printf '%s' "$OUT" | grep -q 'invocation failed' && ok \
  || bad "should say the invocation failed, not report zero findings: $OUT"

# Only the pending .php files, never the whole repo.
D=$(new_laravel_repo laravel-scope)
ruleset "$D"
fake_phpcs "$D" 0
printf '<?php\n// committed, untouched\n' > "$D/old.php"
git -C "$D" add -A && git -C "$D" commit -qm base
printf '<?php\n// pending\n' > "$D/new.php"
run_laravel "$D"
grep -qx 'new.php' "$D/phpcs.argv" && ok || bad "pending file should be linted"
grep -qx 'old.php' "$D/phpcs.argv" && bad "untouched committed file must not be linted" || ok

# pint wins when both are available — it is the Laravel default.
D=$(new_laravel_repo laravel-pint-first)
ruleset "$D"
fake_phpcs "$D" 2 '"src.php",2,1,error,"would fail",X,5,1'
printf '#!/bin/sh\nexit 0\n' > "$D/vendor/bin/pint"; chmod +x "$D/vendor/bin/pint"
printf '<?php\n// x\n' > "$D/src.php"
run_laravel "$D"
[ "$RC" -eq 0 ] && ok || bad "pint should be preferred over a failing phpcs: $OUT"
printf '%s' "$OUT" | grep -q 'Linter: pint' && ok || bad "should name pint: $OUT"

# No linter at all is a hard FAIL naming both candidates — not a quiet pass, and
# not a fall-through to generic mode.
D=$(new_laravel_repo laravel-no-linter)
printf '<?php\n// x\n' > "$D/src.php"
run_laravel "$D"
[ "$RC" -ne 0 ] && ok || bad "a laravel repo with no linter must not pass"
printf '%s' "$OUT" | grep -q 'pint' && printf '%s' "$OUT" | grep -q 'phpcs' && ok \
  || bad "the failure must name both linter candidates: $OUT"

# PRECOMMIT_PHP_RUNNER overrides everything, including a usable host php.
D=$(new_laravel_repo laravel-runner-override)
ruleset "$D"
fake_phpcs "$D" 0
printf '<?php\n// x\n' > "$D/src.php"
printf '#!/bin/sh\necho "prefix $*" >> "%s/prefix.log"\nexec "$@"\n' "$D" > "$D/bin/wrap"
chmod +x "$D/bin/wrap"
OUT=$(cd "$D" && PATH="$D/bin:$PATH" env -u DOTAI_PRECOMMIT_DISPATCHED \
      ENABLE_LSP_TOOL=0 PRECOMMIT_PHP_RUNNER="wrap" bash "$PRECOMMIT" 2>&1)
RC=$?
[ "$RC" -eq 0 ] && ok || bad "runner override should pass: $OUT"
printf '%s' "$OUT" | grep -q 'PRECOMMIT_PHP_RUNNER' && ok \
  || bad "should report that the runner came from the override: $OUT"
grep -q 'prefix' "$D/prefix.log" 2>/dev/null && ok \
  || bad "the override prefix must actually wrap the commands"

# A project pins its runner in .claude/precommit.env, and — unlike a project
# *pipeline* — it counts even untracked, because a runner cannot declare PASS.
D=$(new_laravel_repo laravel-project-env)
ruleset "$D"
fake_phpcs "$D" 0
printf '<?php\n// x\n' > "$D/src.php"
printf '#!/bin/sh\necho "wrapped $*" >> "%s/prefix.log"\nexec "$@"\n' "$D" > "$D/bin/wrap"
chmod +x "$D/bin/wrap"
mkdir -p "$D/.claude"
printf 'PRECOMMIT_PHP_RUNNER=wrap\n' > "$D/.claude/precommit.env"
run_laravel "$D"
[ "$RC" -eq 0 ] && ok || bad "project precommit.env runner should pass: $OUT"
printf '%s' "$OUT" | grep -q 'precommit.env' && ok \
  || bad "should report the runner came from .claude/precommit.env: $OUT"
grep -q 'wrapped' "$D/prefix.log" 2>/dev/null && ok \
  || bad "the pinned prefix must actually wrap the commands"

# The env var still wins over the file, so a one-off override stays possible.
printf '#!/bin/sh\necho "env-wins $*" >> "%s/envwins.log"\nexec "$@"\n' "$D" > "$D/bin/wrap2"
chmod +x "$D/bin/wrap2"
OUT=$(cd "$D" && PATH="$D/bin:$PATH" env -u DOTAI_PRECOMMIT_DISPATCHED \
      ENABLE_LSP_TOOL=0 PRECOMMIT_PHP_RUNNER="wrap2" bash "$PRECOMMIT" 2>&1)
[ -f "$D/envwins.log" ] && ok || bad "PRECOMMIT_PHP_RUNNER must take precedence over the file"

# The file is config, not code: it must not be sourced.
D=$(new_laravel_repo laravel-env-not-sourced)
ruleset "$D"
fake_phpcs "$D" 0
printf '<?php\n// x\n' > "$D/src.php"
mkdir -p "$D/.claude"
printf 'touch %s/PWNED\nPRECOMMIT_PHP_RUNNER=\n' "$D" > "$D/.claude/precommit.env"
run_laravel "$D"
[ ! -f "$D/PWNED" ] && ok || bad ".claude/precommit.env must never be executed"

# ── Receipt parity with stop-guard ───────────────────────────────────────────
#
# Runs the real guard rather than re-deriving the fingerprint, so this fails if
# either side's algorithm drifts — the claim both files' comments make.

guard() {
  local d="$1" transcript="$1/.transcript.jsonl"
  jq -cn --arg p "$d/app.sh" \
    '{type:"assistant",message:{content:[{type:"tool_use",name:"Write",input:{file_path:$p}}]}}' \
    > "$transcript"
  (cd "$d" && jq -cn --arg t "$transcript" '{transcript_path:$t,stop_hook_active:true}' \
    | bash "$STOP_GUARD" >/dev/null 2>&1)
  return $?
}

D=$(new_repo guard-parity)
printf '#!/bin/bash\necho v1\n' > "$D/app.sh"

guard "$D"; [ $? -eq 2 ] && ok || bad "stop-guard should block with no receipt"

run_precommit "$D"
[ "$RC" -eq 0 ] && ok || bad "parity fixture: precommit should pass"
guard "$D"; [ $? -eq 0 ] && ok || bad "stop-guard should allow after a generic PASS"

printf '#!/bin/bash\necho v2\n' > "$D/app.sh"
guard "$D"; [ $? -eq 2 ] && ok \
  || bad "stop-guard should block once the tree changed after the PASS"

# All three stop-guards recompute the fingerprint inline. A drift in any of them
# does not fail open — it fails CLOSED, every PASS mismatching forever — so the
# recipe is compared textually here for the two CLIs whose guards cannot be run
# from bash directly (they speak JSON decisions, not exit codes).
fingerprint_recipe() {
  sed -n '/rev-parse HEAD/,/xargs -0 shasum/p' "$1" \
    | sed 's/#.*//' | tr -d ' \t' | sed '/^$/d'
}
REF=$(fingerprint_recipe "$PRECOMMIT")
[ -n "$REF" ] && ok || bad "could not extract the fingerprint recipe from precommit.sh"
for g in claude codex agy; do
  if [ "$(fingerprint_recipe "$ROOT/hooks/$g/stop-guard.sh")" = "$REF" ]; then
    ok
  else
    bad "$g/stop-guard.sh fingerprint drifted from precommit.sh"
  fi
done

# ── Stale-receipt delta: the manifest, and what the guard says about it ───────
#
# Same parity argument as the fingerprint, one level down. The manifest is what
# lets the guard name the files that moved after a PASS; if precommit.sh writes
# one shape and a guard reads another, the delta silently reports every file as
# changed — misleading rather than blocking, so a textual lock is the cheap fix.

extract_fn() {   # $1 = file, $2 = function name
  sed -n "/^$2()/,/^}/p" "$1" | sed 's/#.*//' | tr -d ' \t' | sed '/^$/d'
}

MREF=$(extract_fn "$PRECOMMIT" precommit_file_manifest)
[ -n "$MREF" ] && ok || bad "could not extract precommit_file_manifest() from precommit.sh"
for g in claude codex agy; do
  if [ "$(extract_fn "$ROOT/hooks/$g/stop-guard.sh" precommit_file_manifest)" = "$MREF" ]; then
    ok
  else
    bad "$g/stop-guard.sh precommit_file_manifest() drifted from precommit.sh"
  fi
done

DREF=$(extract_fn "$ROOT/hooks/claude/stop-guard.sh" receipt_delta_report)
[ -n "$DREF" ] && ok || bad "could not extract receipt_delta_report() from claude/stop-guard.sh"
for g in codex agy; do
  if [ "$(extract_fn "$ROOT/hooks/$g/stop-guard.sh" receipt_delta_report)" = "$DREF" ]; then
    ok
  else
    bad "$g/stop-guard.sh receipt_delta_report() drifted from claude's"
  fi
done

# The refusal breaker decides when a gate gives up, so a drifted copy would
# give up on a different schedule per CLI — or, worse, never.
BREF=$(extract_fn "$ROOT/hooks/claude/stop-guard.sh" precommit_refusal_breaker)
[ -n "$BREF" ] && ok || bad "could not extract precommit_refusal_breaker() from claude/stop-guard.sh"
for g in codex agy; do
  if [ "$(extract_fn "$ROOT/hooks/$g/stop-guard.sh" precommit_refusal_breaker)" = "$BREF" ]; then
    ok
  else
    bad "$g/stop-guard.sh precommit_refusal_breaker() drifted from claude's"
  fi
done

# The receipt has to carry the fields the report is built from. Asserting the
# fields, not their values: `session` may legitimately be `unknown` off-CLI.
D=$(new_repo receipt-fields)
printf '#!/bin/bash\necho v1\n' > "$D/app.sh"
run_precommit "$D"
R="$D/.git/dotai-precommit"
grep -q '^ts='      "$R" && ok || bad "receipt must record ts="
grep -q '^session=' "$R" && ok || bad "receipt must record session="
grep -q '^branch='  "$R" && ok || bad "receipt must record branch="
grep -qE '^file=[0-9a-f]{64}'$'\t''app\.sh$' "$R" && ok \
  || bad "receipt must carry a per-file manifest line for app.sh: $(cat "$R")"

# A blocked stop must NAME what moved. "Run /precommit again" with no delta is
# what forced blind full re-runs; the delta is the whole point of the manifest.
guard_stderr() {   # $1 = repo dir → echoes the guard's stderr
  local d="$1" transcript="$1/.transcript.jsonl"
  jq -cn --arg p "$d/app.sh" \
    '{type:"assistant",message:{content:[{type:"tool_use",name:"Write",input:{file_path:$p}}]}}' \
    > "$transcript"
  (cd "$d" && jq -cn --arg t "$transcript" \
      '{transcript_path:$t,session_id:"other-session",stop_hook_active:true}' \
    | bash "$STOP_GUARD" 2>&1 >/dev/null)
}

printf '#!/bin/bash\necho v2\n' > "$D/app.sh"     # edit AFTER the PASS
printf 'late\n' > "$D/added-late.sh"              # and add a file
OUT_D=$(guard_stderr "$D")
grep -Fq 'M app.sh'        <<< "$OUT_D" && ok || bad "delta must name the modified file: $OUT_D"
grep -Fq '+ added-late.sh' <<< "$OUT_D" && ok || bad "delta must name the added file: $OUT_D"
grep -Fq 'DIFFERENT session' <<< "$OUT_D" && ok \
  || bad "a receipt from another session must be flagged as such: $OUT_D"

# Provenance must stay quiet when the session matches — a warning that fires
# every time teaches the reader to ignore it.
SID=$(sed -n 's/^session=//p' "$R" | head -1)
OUT_S=$( (cd "$D" && jq -cn --arg t "$D/.transcript.jsonl" --arg s "$SID" \
            '{transcript_path:$t,session_id:$s,stop_hook_active:true}' \
          | bash "$STOP_GUARD" 2>&1 >/dev/null) )
grep -Fq 'DIFFERENT session' <<< "$OUT_S" && bad "same session must not be flagged: $OUT_S" || ok

# Receipts written before the manifest existed must say so rather than report an
# empty delta, which would read as "nothing changed" while the gate blocks.
grep -v '^file=' "$R" > "$R.tmp" && mv "$R.tmp" "$R"
OUT_OLD=$(guard_stderr "$D")
grep -Fq 'predates the file manifest' <<< "$OUT_OLD" && ok \
  || bad "a manifest-less receipt must say the files cannot be named: $OUT_OLD"

# ── Node mode: the runner and the script names come from the repo ─────────────
#
# Added 2026-08-26. The node/vue branch had NO coverage, which is how three
# hardcoded `yarn …` lines survived: on an npm-only repo /precommit died at
# second zero with "yarn: command not found", and on a repo whose script is
# named `test` (not `test:unit`) it died on a missing script. Both wrote FAIL to
# the receipt, so stop-guard refused the stop — for a tree nothing had examined.
# These assert the rule, not the current spelling: the runner is *detected*, and
# only *declared* scripts run.

node_repo() {          # $1 = fixture name, $2 = lockfile, $3 = scripts JSON body
  local d; d=$(new_repo "$1")
  printf '{"name":"fixture","scripts":{%s}}\n' "$3" > "$d/package.json"
  [ -n "$2" ] && printf '{}\n' > "$d/$2"
  printf '%s' "$d"
}

# npm-only repo, scripts named `build`/`test` — the exact shape that used to die.
D=$(node_repo node-npm package-lock.json '"build":"true","test":"true"')
run_precommit "$D"
[ "$RC" -eq 0 ] && ok || bad "npm repo should pass, got $RC: $OUT"
grep -Fq 'PRECOMMIT_MODE=node' <<< "$OUT" && ok || bad "npm repo: mode should be node"
grep -Fq 'Runner: npm (from package-lock.json)' <<< "$OUT" && ok \
  || bad "npm repo must name the runner and where it was detected: $OUT"
grep -Fq 'yarn' <<< "$OUT" && bad "npm repo must not mention yarn: $OUT" || ok
# The step labels carry the script name: a PASS that does not say what ran is
# the same claim as "something ran somewhere".
grep -Eq '✅ build \(build\)' <<< "$OUT" && ok || bad "build step should name its script: $OUT"
grep -Eq '✅ test \(test\)'   <<< "$OUT" && ok || bad "test step should name its script: $OUT"

# `lint:fix` absent, `typecheck` present → the fallback ladder is used, not skipped.
D=$(node_repo node-typecheck package-lock.json '"typecheck":"true","build":"true","test":"true"')
run_precommit "$D"
[ "$RC" -eq 0 ] && ok || bad "typecheck fallback should pass, got $RC: $OUT"
grep -Eq '✅ lint \(typecheck\)' <<< "$OUT" && ok \
  || bad "with no lint:fix/lint, typecheck should serve as the lint step: $OUT"

# ── The lint step must not rewrite files the change never touched ─────────────
#
# Regression for 2026-09-29 (nxl-shipping-client): the lint step ran a linter
# that fixes by default and left 62 unrelated files modified, which then follow
# the branch into the commit — and which change the very tree fingerprint the
# receipt is keyed to.

# A lint script that behaves like `eslint --fix`: it edits a file nobody touched.
D=$(node_repo node-lint-writes package-lock.json '"lint":"sh ./fixer.sh","build":"true","test":"true"')
printf 'original\n' > "$D/untouched.js"
git -C "$D" add untouched.js && git -C "$D" commit -qm "add untouched.js"
printf '#!/bin/sh\nprintf "rewritten\\n" > untouched.js\n' > "$D/fixer.sh"
printf 'pending\n' > "$D/mine.js"
run_precommit "$D"

[ "$RC" -eq 0 ] && ok || bad "a writing linter that exits 0 should still pass: $OUT"
[ "$(cat "$D/untouched.js")" = "original" ] && ok   || bad "lint rewrote a file the change never touched; it must be restored: $(cat "$D/untouched.js")"
grep -Fq 'untouched.js' <<< "$OUT" && ok   || bad "the restore must be reported by name, not done silently: $OUT"
# Visible on the PASS path specifically — run_step swallows a passing step's
# output, which is how this went unnoticed for a whole session.
grep -Fq 'linter fixes by default' <<< "$OUT" && ok   || bad "the notice must survive the PASS path: $OUT"
# The work itself is never reverted: mine.js was already pending.
[ "$(cat "$D/mine.js")" = "pending" ] && ok   || bad "a file that was already pending must never be restored"

# A linter that CREATES a file cannot be undone with `git checkout --` (the path
# is untracked). Deleting it would be the gate writing to the repo in the other
# direction, so it is left in place — and must NOT be counted as restored.
D=$(node_repo node-lint-creates package-lock.json '"lint":"sh ./fixer.sh","build":"true","test":"true"')
printf '#!/bin/sh\nprintf "generated\\n" > generated.js\n' > "$D/fixer.sh"
run_precommit "$D"
[ "$RC" -eq 0 ] && ok || bad "a linter that creates a file should still pass: $OUT"
[ -f "$D/generated.js" ] && ok || bad "an untracked file the gate cannot restore must be left, not deleted"
grep -Fq 'left in place' <<< "$OUT" && ok \
  || bad "a file that could not be restored must not be reported as restored: $OUT"
grep -Eq 'so 0 were restored' <<< "$OUT" && ok \
  || bad "the restored count must exclude files git could not restore: $OUT"

# `lint:fix` is the last choice, not the first: given both, the non-writing one wins.
D=$(node_repo node-lint-order package-lock.json '"lint":"true","lint:fix":"false","build":"true","test":"true"')
run_precommit "$D"
grep -Fq 'lint=lint ' <<< "$OUT" && ok   || bad "lint must be preferred over lint:fix: $OUT"

# But a repo declaring ONLY lint:fix still gets a lint step — narrowing the gate
# would be worse than running the fixing script under the restore guard.
D=$(node_repo node-lint-fix-only package-lock.json '"lint:fix":"true","build":"true","test":"true"')
run_precommit "$D"
grep -Eq '✅ lint \(lint:fix\)' <<< "$OUT" && ok   || bad "lint:fix must still serve as the lint step when it is all there is: $OUT"

# ── A lint failure nobody caused must not gate, but must still be reported ────
#
# Otherwise the FAIL is permanent: no edit to the author's own work clears debt
# sitting in files they never touched, so stop-guard refuses every stop. That is
# the pressure behind the 2026-08-21 incident this suite was written for.

# The linter fails, naming only a file that is committed and untouched.
D=$(node_repo node-lint-legacy-debt package-lock.json '"lint":"sh ./linter.sh","build":"true","test":"true"')
printf 'legacy\n' > "$D/legacy.js"
git -C "$D" add legacy.js && git -C "$D" commit -qm "add legacy.js"
printf '#!/bin/sh\necho "error: bad quotes at legacy.js:3:1"\nexit 1\n' > "$D/linter.sh"
printf 'mine\n' > "$D/mine.js"
run_precommit "$D"

[ "$RC" -eq 0 ] && ok || bad "debt in untouched files must not gate, got $RC: $OUT"
grep -Fq 'not gated' <<< "$OUT" && ok   || bad "an ungated lint failure must be stated, not hidden behind a green tick: $OUT"
[ "$(receipt_field "$D" status)" = "PASS" ] && ok   || bad "receipt should record PASS when the only failures are unattributable"

# Same linter, but now it names the file the change actually touched → gates.
D=$(node_repo node-lint-own-debt package-lock.json '"lint":"sh ./linter.sh","build":"true","test":"true"')
printf '#!/bin/sh\necho "error: bad quotes at mine.js:3:1"\nexit 1\n' > "$D/linter.sh"
printf 'mine\n' > "$D/mine.js"
run_precommit "$D"
[ "$RC" -ne 0 ] && ok || bad "a finding in a file this change touched must still fail: $OUT"
[ "$(receipt_field "$D" status)" = "FAIL" ] && ok || bad "receipt should record FAIL for an attributable finding"

# Workspace shape: the linter runs inside a package and prints package-relative
# paths, so full-path matching alone would miss it and fail OPEN.
D=$(node_repo node-lint-workspace package-lock.json '"lint":"sh ./linter.sh","build":"true","test":"true"')
mkdir -p "$D/packages/web/src"
printf '#!/bin/sh\necho "error: oops at src/Widget.vue:1:1"\nexit 1\n' > "$D/linter.sh"
printf '<template/>\n' > "$D/packages/web/src/Widget.vue"
run_precommit "$D"
[ "$RC" -ne 0 ] && ok   || bad "a package-relative path must still be attributed to the pending file: $OUT"

# No lint-shaped script at all → the other two still gate, and the header says so.
D=$(node_repo node-nolint package-lock.json '"build":"true","test":"true"')
run_precommit "$D"
[ "$RC" -eq 0 ] && ok || bad "missing lint script should not fail the run: $OUT"
grep -Fq 'lint=(none declared)' <<< "$OUT" && ok \
  || bad "a script that does not exist must be reported, not silently dropped: $OUT"

# Neither build nor test → degrade to generic, NOT a FAIL. A FAIL here is
# unclearable (no edit to the repo makes a missing test script appear), so
# stop-guard would refuse every stop forever — the 2026-08-21 trap. What the run
# must NOT do is claim a node-mode PASS for a tree it never built or tested.
D=$(node_repo node-nogate package-lock.json '"lint":"true"')
run_precommit "$D"
[ "$RC" -eq 0 ] && ok || bad "no-gate repo must not be an unclearable FAIL: $OUT"
grep -Fq 'PRECOMMIT_MODE=generic' <<< "$OUT" && ok \
  || bad "a run that built and tested nothing must record mode=generic, not node: $OUT"
grep -Fq 'no build ran, no tests ran' <<< "$OUT" && ok \
  || bad "no-gate PASS must state that nothing was built or tested: $OUT"
grep -Fq 'declares neither a build nor a test script' <<< "$OUT" && ok \
  || bad "no-gate repo must say why it fell back: $OUT"
[ "$(receipt_field "$D" mode)" = generic ] && ok \
  || bad "no-gate repo: receipt mode should be generic, got $(receipt_field "$D" mode)"
# The lint script it *does* declare must not be silently promoted into a PASS
# that looks like a real gate.
grep -Eq '✅ lint' <<< "$OUT" && bad "no-gate repo should not run lint as if it gated: $OUT" || ok
grep -Fq '✅ secret_scan' <<< "$OUT" && ok || bad "no-gate repo should run the generic checks: $OUT"

# Lockfile drives the choice — asserted on the header, which is printed before
# any step, so this holds whether or not yarn is installed on this machine.
D=$(node_repo node-yarn yarn.lock '"build":"true","test":"true"')
run_precommit "$D"
grep -Fq 'Runner: yarn (from yarn.lock)' <<< "$OUT" && ok \
  || bad "yarn.lock should select yarn: $OUT"

# vite.config.* → stack is vue, but the same resolution applies.
D=$(node_repo node-vite package-lock.json '"build":"true","test:unit":"true"')
printf 'export default {}\n' > "$D/vite.config.ts"
run_precommit "$D"
[ "$RC" -eq 0 ] && ok || bad "vue repo should pass, got $RC: $OUT"
grep -Fq 'PRECOMMIT_MODE=vue' <<< "$OUT" && ok || bad "vite.config.ts should detect vue"
grep -Eq '✅ test \(test:unit\)' <<< "$OUT" && ok \
  || bad "test:unit should win over test when both could apply: $OUT"

# ── Monorepo: scripts come from the workspaces that own the pending files ─────
#
# Regression for 2026-10-01 (nxl-shipping-client). Root `lint` delegated to
# apps/legacy, whose 375 pre-existing errors had nothing to do with a change
# confined to apps/next and packages/core — and a bare-basename collision
# (`picking.js`) made node_failure_is_mine attribute one of them to the change
# anyway. The receipt went FAIL with no way to clear it, and stop-guard refused
# nine consecutive stops. Two rules below: with `workspaces` declared, the
# owning workspaces' scripts run instead of root's; and attribution never rests
# on a bare basename.

mono_repo() {   # $1 = fixture name → root with workspaces apps/* and packages/*
  local d; d=$(new_repo "$1")
  printf '{"name":"root","workspaces":["apps/*","packages/*"],"scripts":{"lint":"sh ./legacy-lint.sh","build":"true","test":"true"}}\n' > "$d/package.json"
  printf '{}\n' > "$d/package-lock.json"
  mkdir -p "$d/apps/legacy/src/store" "$d/apps/next/src/stores" "$d/packages/core/src"
  printf '{"name":"legacy","scripts":{"lint":"sh ../../legacy-lint.sh","build":"true","test":"true"}}\n' > "$d/apps/legacy/package.json"
  printf '{"name":"next","scripts":{"build":"true"}}\n' > "$d/apps/next/package.json"
  printf '{"name":"core"}\n' > "$d/packages/core/package.json"
  # The legacy linter always fails, naming a committed legacy file whose
  # basename collides with the pending apps/next file — the nxl shape.
  printf '#!/bin/sh\necho "error: unused var at src/store/picking.js:58:33"\nexit 1\n' > "$d/legacy-lint.sh"
  printf 'legacy\n' > "$d/apps/legacy/src/store/picking.js"
  git -C "$d" add -A && git -C "$d" commit -qm "monorepo fixture"
  printf '%s' "$d"
}

# A change confined to apps/next: its own build runs, root's legacy lint does not.
D=$(mono_repo mono-next-only)
printf 'mine\n' > "$D/apps/next/src/stores/picking.js"
run_precommit "$D"
[ "$RC" -eq 0 ] && ok || bad "a change confined to apps/next must not be gated by apps/legacy's lint: $OUT"
grep -Fq 'PRECOMMIT_MODE=node' <<< "$OUT" && ok || bad "mono: mode stays node when a workspace built: $OUT"
grep -Eq '✅ build \(apps/next: build\)' <<< "$OUT" && ok \
  || bad "mono: the owning workspace's build must run and be named: $OUT"
grep -Eq '(✅|❌) (lint|build|test) \((lint|build|test)\)' <<< "$OUT" \
  && bad "mono: root scripts must not run when no root-level file is pending: $OUT" || ok
grep -Fq 'lint (apps/legacy' <<< "$OUT" \
  && bad "mono: apps/legacy's lint must not run for an apps/next change: $OUT" || ok
grep -Fq 'Root scripts skipped' <<< "$OUT" && ok || bad "mono: skipping root's scripts must be stated: $OUT"
grep -Fq 'Pending files are owned by: apps/next' <<< "$OUT" && ok \
  || bad "mono: the owning workspaces must be named in the header: $OUT"
[ "$(receipt_field "$D" status)" = PASS ] && ok || bad "mono: receipt should be PASS"

# A workspace with no scripts beside one that builds: said out loud, not hidden
# behind the sibling's green tick.
D=$(mono_repo mono-core-nothing)
printf 'core\n' > "$D/packages/core/src/http.js"
printf 'mine\n' > "$D/apps/next/src/stores/picking.js"
run_precommit "$D"
[ "$RC" -eq 0 ] && ok || bad "mono: a scriptless workspace must not fail the run: $OUT"
grep -Fq 'packages/core/package.json declares neither a build nor a test script' <<< "$OUT" && ok \
  || bad "mono: a workspace that gated nothing must be named: $OUT"
grep -Eq '✅ build \(apps/next: build\)' <<< "$OUT" && ok || bad "mono: the sibling's build still runs: $OUT"

# Only a scriptless workspace owns pending files → generic, honestly.
D=$(mono_repo mono-core-only)
printf 'core\n' > "$D/packages/core/src/http.js"
run_precommit "$D"
[ "$RC" -eq 0 ] && ok || bad "mono: nothing to run must not be an unclearable FAIL: $OUT"
grep -Fq 'PRECOMMIT_MODE=generic' <<< "$OUT" && ok \
  || bad "mono: a run that built and tested nothing must record mode=generic: $OUT"
grep -Fq 'No workspace owning a pending file declares a build or a test' <<< "$OUT" && ok \
  || bad "mono: the fallback must say why: $OUT"

# The gate still bites inside a workspace: a pending apps/legacy file that its
# own linter names (workspace-relative, `src/store/picking.js`) → FAIL.
D=$(mono_repo mono-legacy-own)
printf 'edited\n' > "$D/apps/legacy/src/store/picking.js"
run_precommit "$D"
[ "$RC" -ne 0 ] && ok || bad "mono: a finding in a pending workspace file must still fail: $OUT"
grep -Eq '❌ lint \(apps/legacy: lint\)' <<< "$OUT" && ok \
  || bad "mono: the failing step must name its workspace: $OUT"
[ "$(receipt_field "$D" status)" = FAIL ] && ok || bad "mono: receipt should be FAIL"

# A root-level pending file brings root's scripts back — and root's delegated
# lint still may not pin legacy debt on apps/next via a basename.
D=$(mono_repo mono-root-file)
printf 'module.exports = {}\n' > "$D/root.config.js"
printf 'mine\n' > "$D/apps/next/src/stores/picking.js"
run_precommit "$D"
[ "$RC" -eq 0 ] && ok || bad "mono: legacy debt must not gate via a basename collision: $OUT"
grep -Eq '✅ lint \(lint\)' <<< "$OUT" && ok || bad "mono: root's lint must run for a root-level file: $OUT"
grep -Fq 'not gated' <<< "$OUT" && ok || bad "mono: the ungated root lint failure must be reported: $OUT"
grep -Eq '✅ build \(apps/next: build\)' <<< "$OUT" && ok || bad "mono: apps/next still builds: $OUT"
grep -Fq 'Pending files are owned by: (root) apps/next' <<< "$OUT" && ok \
  || bad "mono: root must be listed among the owners: $OUT"

# Same attribution rule in a plain repo: `src/store/picking.js` in the output is
# not `src/stores/picking.js` in the change.
D=$(node_repo node-lint-basename-collision package-lock.json '"lint":"sh ./linter.sh","build":"true","test":"true"')
mkdir -p "$D/src/stores"
printf '#!/bin/sh\necho "error: unused at src/store/picking.js:58:33"\nexit 1\n' > "$D/linter.sh"
printf 'mine\n' > "$D/src/stores/picking.js"
run_precommit "$D"
[ "$RC" -eq 0 ] && ok || bad "a bare-basename collision must not attribute debt to the change: $OUT"
grep -Fq 'not gated' <<< "$OUT" && ok || bad "the ungated failure must still be reported: $OUT"

# ── stop-guard gives up on "same FAIL, same tree, again" — and only then ──────
#
# The other half of 2026-10-01: nine refusals of one unchanged FAIL receipt,
# while the agent was waiting on the user. Two refusals, then the third stop on
# the identical tree is let through with a warning. Anything that moves — the
# tree, the receipt — restarts the count; a PASS clears it.

guard_full() {   # $1 = repo dir → GOUT (stdout), GERR (stderr), GRC (exit code)
  # The transcript lives OUTSIDE the repo: an untracked file inside it would be
  # part of the tree fingerprint, and writing it after the receipt would make
  # every tree look changed — which is exactly what the breaker must ignore.
  local d="$1" transcript="$TMPROOT/$(basename "$1").transcript.jsonl" err
  err=$(mktemp -t dotai-guard-err)
  jq -cn --arg p "$d/app.sh" \
    '{type:"assistant",message:{content:[{type:"tool_use",name:"Write",input:{file_path:$p}}]}}' \
    > "$transcript"
  GOUT=$(cd "$d" && jq -cn --arg t "$transcript" '{transcript_path:$t,stop_hook_active:true}' \
          | bash "$STOP_GUARD" 2>"$err")
  GRC=$?
  GERR=$(cat "$err"); rm -f "$err"
}

# A tracked pipeline that always fails is the simplest unclearable FAIL.
D=$(new_repo breaker)
mkdir -p "$D/.claude/commands"
printf '#!/bin/bash\necho "legacy debt"\nexit 1\n' > "$D/.claude/commands/precommit.sh"
git -C "$D" add .claude && git -C "$D" commit -qm "failing pipeline"
printf '#!/bin/bash\necho v1\n' > "$D/app.sh"
run_precommit "$D"
[ "$RC" -ne 0 ] && ok || bad "breaker fixture: pipeline should fail"
COUNTER="$D/.git/dotai-precommit-refusals"

guard_full "$D"
[ "$GRC" -eq 2 ] && ok || bad "1st refusal must block (rc $GRC): $GERR"
grep -Fq 'Refusal 1 of 2' <<< "$GERR" && ok || bad "1st refusal must announce the countdown: $GERR"
guard_full "$D"
[ "$GRC" -eq 2 ] && ok || bad "2nd refusal must block (rc $GRC): $GERR"
grep -Fq 'Refusal 2 of 2' <<< "$GERR" && ok || bad "2nd refusal must announce the countdown: $GERR"
guard_full "$D"
[ "$GRC" -eq 0 ] && ok || bad "3rd stop on the identical FAIL tree must be let through (rc $GRC): $GERR"
jq -e '.systemMessage | test("gave up")' <<< "$GOUT" >/dev/null 2>&1 && ok \
  || bad "the give-up must be loud: a systemMessage saying so, got: $GOUT"
jq -e '.systemMessage | test("NOT a pass")' <<< "$GOUT" >/dev/null 2>&1 && ok \
  || bad "the give-up must say the receipt is still FAIL: $GOUT"

# The tree moves → the breaker does not apply and the count is dropped.
printf '#!/bin/bash\necho v2\n' > "$D/app.sh"
guard_full "$D"
[ "$GRC" -eq 2 ] && ok || bad "a FAIL receipt on a changed tree must block again: $GERR"
grep -Fq 'Refusal' <<< "$GERR" && bad "no countdown when the tree differs from the receipt: $GERR" || ok
[ ! -f "$COUNTER" ] && ok || bad "the counter must be cleared when the tree moves on"

# Re-running /precommit (new receipt, same FAIL) starts a fresh count.
run_precommit "$D"
guard_full "$D"
[ "$GRC" -eq 2 ] && grep -Fq 'Refusal 1 of 2' <<< "$GERR" && ok \
  || bad "a fresh FAIL receipt must restart the count at 1: $GERR"

# A PASS clears the counter and allows.
printf '#!/bin/bash\nexit 0\n' > "$D/.claude/commands/precommit.sh"
git -C "$D" commit -qam "fix pipeline"
run_precommit "$D"
[ "$RC" -eq 0 ] && ok || bad "breaker fixture: fixed pipeline should pass: $OUT"
guard_full "$D"
[ "$GRC" -eq 0 ] && ok || bad "PASS on the current tree must allow: $GERR"
[ ! -f "$COUNTER" ] && ok || bad "a PASS must remove the refusal counter"

# A stale PASS never trips the breaker: re-running is always within reach.
printf '#!/bin/bash\necho v3\n' > "$D/app.sh"
for _ in 1 2 3; do guard_full "$D"; done
[ "$GRC" -eq 2 ] && ok || bad "a stale PASS must still block on the 3rd attempt: $GERR"
grep -Fq 'gave up' <<< "$GOUT$GERR" && bad "a stale PASS must not trigger the give-up: $GOUT" || ok

# Nor does "never ran": the counter is specific to a FAIL receipt.
D=$(new_repo breaker-noreceipt)
printf '#!/bin/bash\necho v1\n' > "$D/app.sh"
for _ in 1 2 3; do guard_full "$D"; done
[ "$GRC" -eq 2 ] && ok || bad "no receipt must still block on the 3rd attempt: $GERR"

# ── Cross-repo: every repository the session wrote into needs its own PASS ──
#
# 2026-10-05: a session in nxl-shipping-client edited nxl-shipping-server files
# and this guard dropped them as "written outside this repo", so the server
# change was committed with no /precommit at all. Writes are now grouped by the
# repository that owns them; the cwd repo is graded first, then each other one
# against ITS receipt, and a block names the repo the fix must be run from.

guard_multi() {   # $1 = cwd for the guard; $2.. = files the "session" wrote → GERR, GRC
  local cwd="$1"; shift
  local transcript="$TMPROOT/multi.transcript.jsonl" err
  : > "$transcript"
  for f in "$@"; do
    jq -cn --arg p "$f" \
      '{type:"assistant",message:{content:[{type:"tool_use",name:"Write",input:{file_path:$p}}]}}' \
      >> "$transcript"
  done
  err=$(mktemp -t dotai-guard-err)
  (cd "$cwd" && jq -cn --arg t "$transcript" '{transcript_path:$t,stop_hook_active:true}' \
     | bash "$STOP_GUARD" >/dev/null 2>"$err")
  GRC=$?
  GERR=$(cat "$err"); rm -f "$err"
}

A=$(new_repo xrepo-a)
B=$(new_repo xrepo-b)
printf '#!/bin/bash\necho a\n' > "$A/app.sh"
printf '#!/bin/bash\necho b\n' > "$B/app.sh"

guard_multi "$A" "$A/app.sh" "$B/app.sh"
[ "$GRC" -eq 2 ] && ok || bad "no receipt anywhere: must block (rc $GRC)"
grep -Fq "$B" <<< "$GERR" && bad "cwd repo is graded first; its own refusal must not name the sibling: $GERR" || ok

run_precommit "$A"
[ "$RC" -eq 0 ] && ok || bad "xrepo fixture: A should pass: $OUT"
guard_multi "$A" "$A/app.sh" "$B/app.sh"
[ "$GRC" -eq 2 ] && ok || bad "A passed but B has no receipt: must still block (rc $GRC): $GERR"
grep -Fq "$B" <<< "$GERR" && ok || bad "the block must name the repository that still needs /precommit: $GERR"
grep -Fq "cd $B" <<< "$GERR" && ok || bad "the block must say to run /precommit from inside that repo: $GERR"

run_precommit "$B"
[ "$RC" -eq 0 ] && ok || bad "xrepo fixture: B should pass: $OUT"
guard_multi "$A" "$A/app.sh" "$B/app.sh"
[ "$GRC" -eq 0 ] && ok || bad "both repos hold a PASS on their current trees: must allow (rc $GRC): $GERR"

# A later edit in the sibling expires ITS receipt, and only its.
printf '#!/bin/bash\necho b2\n' > "$B/app.sh"
guard_multi "$A" "$A/app.sh" "$B/app.sh"
[ "$GRC" -eq 2 ] && ok || bad "B's tree moved after its PASS: must block (rc $GRC)"
grep -Fq "$B" <<< "$GERR" && ok || bad "the stale block must name the sibling repo: $GERR"
grep -Fq 'app.sh' <<< "$GERR" && ok || bad "the stale block must still name the file that moved: $GERR"

# The session's cwd need not be a repo at all for the sibling to be graded.
mkdir -p "$TMPROOT/nowhere"
guard_multi "$TMPROOT/nowhere" "$B/app.sh"
[ "$GRC" -eq 2 ] && ok || bad "a write into a repo from a non-repo cwd must still be graded (rc $GRC)"

# Scratch files outside every repository are still ignored.
printf 'x\n' > "$TMPROOT/scratch.sh"
run_precommit "$B"
guard_multi "$A" "$A/app.sh" "$B/app.sh" "$TMPROOT/scratch.sh"
[ "$GRC" -eq 0 ] && ok || bad "a scratch file outside every repo must not be graded (rc $GRC): $GERR"

# The Codex and agy copies must carry the same grouping, not just the Claude one.
OREF=$(extract_fn "$ROOT/hooks/claude/stop-guard.sh" owning_root)
[ -n "$OREF" ] && ok || bad "could not extract owning_root() from claude/stop-guard.sh"
for g in codex agy; do
  grep -q '^gate_repo()' "$ROOT/hooks/$g/stop-guard.sh" \
    && ok || bad "$g/stop-guard.sh lacks the per-repository grouping (gate_repo)"
  [ "$(extract_fn "$ROOT/hooks/$g/stop-guard.sh" owning_root)" = "$OREF" ] \
    && ok || bad "$g/stop-guard.sh owning_root() drifted from claude's"
done

# ── Shell mode: an unstaged rename is not a syntax error ──────────────────────
#
# 2026-12-02: tests/ship-forge-detect.test.sh was renamed in the working tree.
# shell_syntax listed files from the index alone, ran `bash -n` on the path that
# no longer existed, and failed the gate — while the file it was renamed to,
# being untracked, was never checked at all. Both halves are pinned: the missing
# path is skipped, and a broken untracked script still fails.
R=$(new_repo shell-rename)
mkdir -p "$R/tests"
printf '#!/usr/bin/env bash\necho ok\n' > "$R/tests/old.test.sh"
git -C "$R" add tests/old.test.sh
git -C "$R" commit -qm 'add test'
mv "$R/tests/old.test.sh" "$R/tests/new.test.sh"      # renamed, not staged
run_precommit "$R"
printf '%s' "$OUT" | grep -q 'PRECOMMIT_MODE=shell' && ok || bad "rename fixture did not run in shell mode: $OUT"
printf '%s' "$OUT" | grep -q 'PRECOMMIT_STATUS=PASS' && ok \
  || bad "an unstaged rename of a script failed the gate: $OUT"
printf '%s' "$OUT" | grep -q 'syntax error: tests/old.test.sh' \
  && bad "shell_syntax ran bash -n on a path that no longer exists" || ok

# The skip must not become a hole: the renamed-to file is untracked, and a
# syntax error in it has to fail.
printf '#!/usr/bin/env bash\nif then fi (\n' > "$R/broken.sh"
run_precommit "$R"
printf '%s' "$OUT" | grep -q 'PRECOMMIT_STATUS=FAIL' && ok \
  || bad "a syntax error in an UNTRACKED script passed the gate: $OUT"
printf '%s' "$OUT" | grep -q 'syntax error: broken.sh' && ok \
  || bad "shell_syntax did not name the broken untracked script: $OUT"

echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
