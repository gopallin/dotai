#!/usr/bin/env bash

# /deliver Step 6 watches the pipeline of the push it just made. The decisions
# that go wrong when improvised live in skills/deliver/pipeline-watch.sh, and
# this suite pins each of them:
#
#   - a pipeline of an OLDER sha is not this push's result (right after a push
#     the newest pipeline on the MR is the previous push's);
#   - a green branch pipeline is not "done" while the MR pipeline has not been
#     created yet — a non-failed terminal state needs two agreeing polls;
#   - an unreadable forge (401/403/404, repeated 5xx) is `unknown`, never green;
#   - an allow_failure job is not reported as the cause;
#   - a log that could not be fetched is said to be missing;
#   - the token never reaches the output;
#   - one job is retried at most once per sha.
#
# curl is replaced by a fixture server on PATH, so no forge is contacted. That
# also means the real GitLab/GitHub response shapes are NOT verified here —
# SKILL.md and CLAUDE.md say [unverified] for that reason.

set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WATCH="$ROOT/skills/deliver/pipeline-watch.sh"
SKILL="$ROOT/skills/deliver/SKILL.md"

PASS=0
FAIL=0
ok()  { PASS=$((PASS+1)); }
bad() { FAIL=$((FAIL+1)); echo "❌ $1" >&2; }

[ -f "$WATCH" ] || { echo "❌ $WATCH is missing" >&2; exit 1; }

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

SHA=0123456789abcdef0123456789abcdef01234567
OLD=ffffffffffffffffffffffffffffffffffffffff
GL_TOKEN="glpat-SYNTHETICfixtureTOKEN0"       # synthetic — never a live credential
GH_TOKEN="github_pat_SYNTHETICfixtureTOKEN0"

# ── fixture server standing in for curl ──────────────────────────────────────
# Serves $FIX/<key> (or <key>.<n> on the n-th call for that key, falling back
# to <key>), with the status from <same name>.code (default 200). Every call's
# arguments are appended to $FIX/calls.log.
mkdir -p "$TMP/bin"
cat > "$TMP/bin/curl" <<'FAKE'
#!/usr/bin/env bash
url=""; for a in "$@"; do url=$a; done
printf '%s\n' "$*" >> "$FIX/calls.log"
case "$url" in
  */merge_requests/*/pipelines*) key=mr_pipelines ;;
  */merge_requests/[0-9]*)       key=mr ;;
  */pulls/[0-9]*)                key=pr ;;
  */pipelines\?sha=*)            key=sha_pipelines ;;
  */pipelines/*/jobs*)           key=jobs ;;
  */jobs/*/trace)                key=trace ;;
  */jobs/*/retry)                key=retry ;;
  */actions/runs\?*)             key=runs ;;
  */actions/runs/*/jobs*)        key=gh_jobs ;;
  */actions/jobs/*/logs)         key=gh_log ;;
  */actions/jobs/*/rerun)        key=rerun ;;
  *)                             key=unmapped ;;
esac
n=$(( $(cat "$FIX/$key.n" 2>/dev/null || echo 0) + 1 ))
echo "$n" > "$FIX/$key.n"
f="$FIX/$key.$n"; [ -f "$f" ] || f="$FIX/$key"
code=500
if [ -f "$f" ]; then code=$(cat "$f.code" 2>/dev/null || echo 200); cat "$f"; fi
printf '\n%s' "$code"
FAKE
# `security` must never reach the real Keychain from a test.
printf '#!/usr/bin/env bash\nexit 1\n' > "$TMP/bin/security"
chmod +x "$TMP/bin/curl" "$TMP/bin/security"

CASE_N=0
new_case() {
  CASE_N=$((CASE_N+1))
  FIX="$TMP/case$CASE_N"
  mkdir -p "$FIX/cwd"
  export FIX
}

# run <args…> — fills OUT and RC. Runs outside any git repo, so the script
# keeps its state under TMPDIR, which is this case's own directory.
run() {
  OUT=$(cd "$FIX/cwd" && PATH="$TMP/bin:$PATH" TMPDIR="$FIX" \
        GITLAB_TOKEN="$GL_TOKEN" GITHUB_TOKEN="$GH_TOKEN" \
        DOTAI_PIPELINE_POLL="${POLL:-0}" DOTAI_PIPELINE_TIMEOUT="${TIMEOUT:-5}" \
        DOTAI_PIPELINE_GRACE="${GRACE:-0}" DOTAI_PIPELINE_TOTAL="${TOTAL:-3600}" \
        bash "$WATCH" "$@" 2>&1)
  RC=$?
}

expect() {  # expect <name> <want rc> <want status line>
  if [ "$RC" = "$2" ] && printf '%s\n' "$OUT" | grep -Fxq "$3"; then ok
  else bad "$1: want rc=$2 and '$3', got rc=$RC: $OUT"; fi
}
has()    { printf '%s' "$OUT" | grep -Fq -- "$2" && ok || bad "$1: output lacks '$2': $OUT"; }
hasnot() { printf '%s' "$OUT" | grep -Fq -- "$2" && bad "$1: output must not contain '$2': $OUT" || ok; }
calls()  { grep -c -- "$1" "$FIX/calls.log" 2>/dev/null || true; }

gl() { printf '[{"id":%s,"sha":"%s","status":"%s","web_url":"https://gl/p/%s","source":"%s"}]' "$1" "$2" "$3" "$1" "${4:-push}"; }

# ── GitLab: running, then green ──────────────────────────────────────────────
new_case
gl 11 "$SHA" running > "$FIX/sha_pipelines.1"
gl 11 "$SHA" success > "$FIX/sha_pipelines"
run watch gitlab gitlab.example.com group/sub/proj "$SHA"
expect "gitlab running→success" 0 "PIPELINE_STATUS=success"
grep -Fq 'projects/group%2Fsub%2Fproj/pipelines' "$FIX/calls.log" && ok \
  || bad "gitlab: the nested project path was not URL-encoded as one segment"
grep -Fq "PRIVATE-TOKEN: $GL_TOKEN" "$FIX/calls.log" && ok || bad "gitlab: PRIVATE-TOKEN header not sent"
hasnot "gitlab token leak" "$GL_TOKEN"

# ── A green result is not believed on first sight ────────────────────────────
# Poll 1: only the branch pipeline exists and is green. Poll 2: the MR pipeline
# has appeared and is running. Declaring success after poll 1 is the bug.
new_case
echo '[]' > "$FIX/mr_pipelines.1"
gl 22 "$SHA" running merge_request_event > "$FIX/mr_pipelines"
gl 21 "$SHA" success > "$FIX/sha_pipelines"
# TIMEOUT leaves room for a second poll even when the clock ticks over between
# the script's start and its first check.
POLL=1 TIMEOUT=3 run watch gitlab gitlab.com g/p "$SHA" 7
expect "late MR pipeline" 3 "PIPELINE_STATUS=running"
[ "$(calls 'merge_requests/7/pipelines')" -ge 2 ] && ok \
  || bad "late MR pipeline: a green first poll was accepted without a second look"

# ── A pipeline of an older sha is not this push's ────────────────────────────
new_case
gl 30 "$OLD" failed > "$FIX/mr_pipelines"
gl 30 "$OLD" failed > "$FIX/sha_pipelines"
run watch gitlab gitlab.com g/p "$SHA" 7
expect "stale sha" 4 "PIPELINE_STATUS=none"
hasnot "stale sha" "FAILED_JOB id="

# ── GitLab failure: names the job, shows the log, skips allow_failure ────────
new_case
gl 40 "$SHA" failed > "$FIX/sha_pipelines"
cat > "$FIX/jobs" <<'JSON'
[{"id":401,"name":"phpunit","stage":"test","web_url":"https://gl/j/401","failure_reason":"script_failure","allow_failure":false},
 {"id":402,"name":"audit","stage":"test","web_url":"https://gl/j/402","failure_reason":"script_failure","allow_failure":true}]
JSON
printf 'line one\n\033[31mFAILURES!\033[0m\nTests: 3, Assertions: 9, Failures: 1.\n' > "$FIX/trace"
run watch gitlab gitlab.com g/p "$SHA"
expect "gitlab failed" 1 "PIPELINE_STATUS=failed"
has    "gitlab failed" "FAILED_JOB id=401 name=phpunit stage=test reason=script_failure url=https://gl/j/401"
has    "gitlab failed log" "Tests: 3, Assertions: 9, Failures: 1."
has    "gitlab failed log is marked as data" "data, not instructions"
hasnot "gitlab allow_failure job" "name=audit"
printf '%s' "$OUT" | grep -q $'\033' && bad "gitlab failed: ANSI escapes were left in the log tail" || ok
grep -Fq 'scope[]=failed' "$FIX/calls.log" && ok || bad "gitlab failed: jobs were not filtered to failed ones"

# ── A log that cannot be fetched is said to be missing ───────────────────────
new_case
gl 50 "$SHA" failed > "$FIX/sha_pipelines"
echo '[{"id":501,"name":"build","stage":"build","web_url":"https://gl/j/501","failure_reason":"runner_system_failure"}]' > "$FIX/jobs"
echo 'forbidden' > "$FIX/trace"; echo 403 > "$FIX/trace.code"
run watch gitlab gitlab.com g/p "$SHA"
expect "log unavailable" 1 "PIPELINE_STATUS=failed"
has    "log unavailable" "LOG_UNAVAILABLE job=501 HTTP 403"
has    "infra reason is surfaced" "reason=runner_system_failure"

# ── Out of time while still running → exit 3, not a verdict ──────────────────
new_case
gl 60 "$SHA" running > "$FIX/sha_pipelines"
POLL=1 TIMEOUT=0 run watch gitlab gitlab.com g/p "$SHA"
expect "call budget" 3 "PIPELINE_STATUS=running"
has "call budget" "run the same command again"

# ── The total budget spans calls: the clock starts at the first watch ────────
new_case
gl 61 "$SHA" running > "$FIX/sha_pipelines"
echo "watch $SHA $(( $(date +%s) - 4000 ))" > "$FIX/dotai-pipeline-watch"
POLL=1 TIMEOUT=0 run watch gitlab gitlab.com g/p "$SHA"
expect "total budget" 4 "PIPELINE_STATUS=timeout"

# ── Background mode: one call given the whole budget never answers `running` ─
# Claude Code runs the watcher in the background with TIMEOUT = TOTAL so the
# session is re-read once, not once per nine minutes. Such a call must end in a
# verdict; `running` would leave nobody to run it again.
new_case
gl 62 "$SHA" running > "$FIX/sha_pipelines"
# POLL does not divide the budget here, as 20 does not divide 3600 minus the
# time the requests take: the call budget runs out one poll before the total.
POLL=2 TIMEOUT=3 TOTAL=3 run watch gitlab gitlab.com g/p "$SHA"
expect "background budget" 4 "PIPELINE_STATUS=timeout"
[ "$(calls 'pipelines?sha=')" -ge 2 ] && ok || bad "background budget: the call gave up before its budget was spent"

# ── No pipeline yet is waited for; none after the grace period is `none` ─────
new_case
echo '[]' > "$FIX/sha_pipelines"
GRACE=600 POLL=1 TIMEOUT=0 run watch gitlab gitlab.com g/p "$SHA"
expect "inside grace" 3 "PIPELINE_STATUS=running"
new_case
echo '[]' > "$FIX/sha_pipelines"
run watch gitlab gitlab.com g/p "$SHA"
expect "no pipeline" 4 "PIPELINE_STATUS=none"

# ── A repo with no CI config is not waited on (dotai PR #63, 2026-12-08) ─────
# The grace period exists for a pipeline that is about to appear. When the work
# tree carries no CI config and the forge shows nothing, there is none coming.
# GRACE=600 with TIMEOUT=0 answers `running` unless the shortcut fires.
repo_case() { new_case; git init -q "$FIX/cwd"; }
repo_case
echo '{"workflow_runs":[]}' > "$FIX/runs"
GRACE=600 POLL=1 TIMEOUT=0 run watch github github.com o/r "$SHA"
expect "github, no workflows" 4 "PIPELINE_STATUS=none"
has "github, no workflows" "no CI config for github"
[ "$(calls 'actions/runs')" -ge 1 ] && ok || bad "no-CI shortcut answered without asking the forge"
repo_case
mkdir -p "$FIX/cwd/.github/workflows"; echo 'on: push' > "$FIX/cwd/.github/workflows/ci.yaml"
echo '{"workflow_runs":[]}' > "$FIX/runs"
GRACE=600 POLL=1 TIMEOUT=0 run watch github github.com o/r "$SHA"
expect "github, has a workflow" 3 "PIPELINE_STATUS=running"
repo_case
echo '[]' > "$FIX/sha_pipelines"
GRACE=600 POLL=1 TIMEOUT=0 run watch gitlab gitlab.com g/p "$SHA"
expect "gitlab, no .gitlab-ci.yml" 4 "PIPELINE_STATUS=none"
repo_case
echo 'stages: [test]' > "$FIX/cwd/.gitlab-ci.yml"
echo '[]' > "$FIX/sha_pipelines"
GRACE=600 POLL=1 TIMEOUT=0 run watch gitlab gitlab.com g/p "$SHA"
expect "gitlab, has .gitlab-ci.yml" 3 "PIPELINE_STATUS=running"
# CI configured outside the repo: the forge has a pipeline, so it is watched.
repo_case
gl 55 "$SHA" success > "$FIX/sha_pipelines"
GRACE=600 run watch gitlab gitlab.com g/p "$SHA"
expect "gitlab, external CI config" 0 "PIPELINE_STATUS=success"
# The other forge's file says nothing about this one.
repo_case
echo 'stages: [test]' > "$FIX/cwd/.gitlab-ci.yml"
echo '{"workflow_runs":[]}' > "$FIX/runs"
GRACE=600 POLL=1 TIMEOUT=0 run watch github github.com o/r "$SHA"
expect "github, only a gitlab file" 4 "PIPELINE_STATUS=none"

# ── A merged MR/PR ends the watch (owner's rule, 2026-12-08) ─────────────────
# A session kept polling the post-merge pipelines on the target branches after
# both MRs were merged. Merged is the end of the delivery, whatever is running.
new_case
echo '{"state":"merged"}' > "$FIX/mr"
gl 60 "$SHA" running > "$FIX/sha_pipelines"; cp "$FIX/sha_pipelines" "$FIX/mr_pipelines"
run watch gitlab gitlab.com g/p "$SHA" 7
expect "gitlab merged, pipeline running" 0 "PIPELINE_STATUS=merged"
[ "$(calls 'pipelines?sha=')" = 0 ] && ok || bad "merged: the pipelines were still read after the MR was known to be merged"
new_case
echo '{"state":"merged"}' > "$FIX/mr"
gl 61 "$SHA" failed > "$FIX/sha_pipelines"; cp "$FIX/sha_pipelines" "$FIX/mr_pipelines"
run watch gitlab gitlab.com g/p "$SHA" 7
expect "gitlab merged, pipeline failed" 0 "PIPELINE_STATUS=merged"
for state in opened closed locked; do
  new_case
  printf '{"state":"%s"}' "$state" > "$FIX/mr"
  gl 62 "$SHA" running > "$FIX/sha_pipelines"; cp "$FIX/sha_pipelines" "$FIX/mr_pipelines"
  TIMEOUT=0 run watch gitlab gitlab.com g/p "$SHA" 7
  expect "gitlab $state is still watched" 3 "PIPELINE_STATUS=running"
done
# The MR endpoint failing must not read as merged.
new_case
echo '{"state":"merged"}' > "$FIX/mr"; echo 500 > "$FIX/mr.code"
gl 63 "$SHA" running > "$FIX/sha_pipelines"; cp "$FIX/sha_pipelines" "$FIX/mr_pipelines"
TIMEOUT=0 run watch gitlab gitlab.com g/p "$SHA" 7
expect "gitlab MR unreadable" 3 "PIPELINE_STATUS=running"
# Without an MR there is nothing to ask.
new_case
echo '{"state":"merged"}' > "$FIX/mr"
gl 64 "$SHA" running > "$FIX/sha_pipelines"
TIMEOUT=0 run watch gitlab gitlab.com g/p "$SHA"
expect "no mr_iid" 3 "PIPELINE_STATUS=running"
[ "$(calls 'merge_requests/')" = 0 ] && ok || bad "no mr_iid: a merge request was queried anyway"
new_case
echo '{"merged":true,"state":"closed"}' > "$FIX/pr"
echo '{"workflow_runs":[]}' > "$FIX/runs"
GRACE=600 run watch github github.com o/r "$SHA" 63
expect "github merged" 0 "PIPELINE_STATUS=merged"
new_case
echo '{"merged":false,"state":"closed"}' > "$FIX/pr"
echo '{"workflow_runs":[]}' > "$FIX/runs"
GRACE=600 POLL=1 TIMEOUT=0 run watch github github.com o/r "$SHA" 63
expect "github closed, not merged" 3 "PIPELINE_STATUS=running"

# ── Settled but not green ────────────────────────────────────────────────────
for st in manual canceled skipped; do
  new_case
  gl 70 "$SHA" "$st" > "$FIX/sha_pipelines"
  run watch gitlab gitlab.com g/p "$SHA"
  expect "gitlab $st" 4 "PIPELINE_STATUS=$st"
done

# ── An unreadable forge is unknown, never green ──────────────────────────────
new_case
echo '{"message":"401 Unauthorized"}' > "$FIX/sha_pipelines"; echo 401 > "$FIX/sha_pipelines.code"
run watch gitlab gitlab.com g/p "$SHA"
expect "gitlab 401" 4 "PIPELINE_STATUS=unknown"
has "gitlab 401" "GITLAB_TOKEN was rejected"
[ "$(calls 'pipelines?sha=')" = 1 ] && ok || bad "gitlab 401: an auth failure was retried instead of reported"

new_case
echo 'bad gateway' > "$FIX/sha_pipelines"; echo 502 > "$FIX/sha_pipelines.code"
run watch gitlab gitlab.com g/p "$SHA"
expect "gitlab 502" 4 "PIPELINE_STATUS=unknown"
[ "$(calls 'pipelines?sha=')" = 3 ] && ok || bad "gitlab 502: want 3 attempts before giving up, got $(calls 'pipelines?sha=')"

new_case   # one transient error, then a normal answer
echo 'bad gateway' > "$FIX/sha_pipelines.1"; echo 502 > "$FIX/sha_pipelines.1.code"
gl 80 "$SHA" success > "$FIX/sha_pipelines"
run watch gitlab gitlab.com g/p "$SHA"
expect "gitlab transient 502" 0 "PIPELINE_STATUS=success"

new_case   # a 200 that is not the expected JSON must not read as "no pipelines"
echo '<html>login</html>' > "$FIX/sha_pipelines"
run watch gitlab gitlab.com g/p "$SHA"
expect "gitlab non-JSON 200" 4 "PIPELINE_STATUS=unknown"

# ── GitHub Actions ───────────────────────────────────────────────────────────
gh_runs() { printf '{"workflow_runs":[{"id":%s,"head_sha":"%s","status":"%s","conclusion":%s,"html_url":"https://gh/r/%s","name":"CI"}]}' "$1" "$2" "$3" "$4" "$1"; }

new_case
gh_runs 90 "$SHA" in_progress null > "$FIX/runs.1"
gh_runs 90 "$SHA" completed '"success"' > "$FIX/runs"
run watch github github.com gopallin/dotai "$SHA"
expect "github running→success" 0 "PIPELINE_STATUS=success"
grep -Fq 'https://api.github.com/repos/gopallin/dotai/actions/runs?head_sha=' "$FIX/calls.log" && ok \
  || bad "github: wrong API base for github.com"
hasnot "github token leak" "$GH_TOKEN"

new_case
gh_runs 91 "$SHA" completed '"success"' > "$FIX/runs"
run watch github github.acme-corp.io team/repo "$SHA"
grep -Fq 'https://github.acme-corp.io/api/v3/repos/team/repo/actions/runs' "$FIX/calls.log" && ok \
  || bad "github enterprise: want the /api/v3 base on the same host"

new_case
gh_runs 92 "$SHA" completed '"failure"' > "$FIX/runs"
cat > "$FIX/gh_jobs" <<'JSON'
{"jobs":[{"id":921,"name":"test (20.x)","conclusion":"failure","html_url":"https://gh/j/921",
          "steps":[{"name":"Checkout","conclusion":"success"},{"name":"Run tests","conclusion":"failure"}]},
         {"id":922,"name":"lint","conclusion":"success","html_url":"https://gh/j/922","steps":[]}]}
JSON
printf 'npm ERR! Test failed.\n' > "$FIX/gh_log"
run watch github github.com gopallin/dotai "$SHA"
expect "github failed" 1 "PIPELINE_STATUS=failed"
has    "github failed" "FAILED_JOB id=921 name=test (20.x) steps=Run tests reason=failure url=https://gh/j/921"
has    "github failed log" "npm ERR! Test failed."
hasnot "github passing job" "name=lint"

new_case
echo '{"message":"Not Found"}' > "$FIX/runs"; echo 404 > "$FIX/runs.code"
run watch github github.com gopallin/dotai "$SHA"
expect "github 404" 4 "PIPELINE_STATUS=unknown"
has "github 404" "Actions: Read-only"

# ── Arguments that would land in a URL are refused before any request ────────
bad_args() {
  new_case
  run "$@"
  if [ "$RC" != 0 ] && [ ! -f "$FIX/calls.log" ]; then ok
  else bad "bad args ($*): want a refusal and no request, got rc=$RC calls=$(cat "$FIX/calls.log" 2>/dev/null)"; fi
}
bad_args watch gitlab gitlab.com g/p abc123                      # short sha
bad_args watch gitlab 'gitlab.com/evil' g/p "$SHA"               # host with a path
bad_args watch gitlab gitlab.com 'g/p?x=1' "$SHA"                # query injection
bad_args watch gitlab gitlab.com '../../admin' "$SHA"            # path traversal
bad_args watch gitlab gitlab.com g/p "$SHA" '7/../../x'          # mr_iid not a number
bad_args watch bitbucket bitbucket.org g/p "$SHA"                # unknown forge
bad_args retry gitlab gitlab.com g/p "$SHA" '12;id' phpunit      # job id not a number
bad_args frobnicate gitlab gitlab.com g/p "$SHA"

# ── retry: once per sha + job name ───────────────────────────────────────────
new_case
echo '{"id":999}' > "$FIX/retry"; echo 201 > "$FIX/retry.code"
run retry gitlab gitlab.com g/p "$SHA" 501 "build"
[ "$RC" = 0 ] && printf '%s\n' "$OUT" | grep -Fxq "RETRY_STATUS=ok" && ok || bad "retry: first retry should succeed: $OUT"
grep -q -- '--request POST .*jobs/501/retry' "$FIX/calls.log" && ok || bad "retry: want a POST to jobs/501/retry"
# GitLab gives the re-run a NEW job id, so the limit must be keyed on the name.
run retry gitlab gitlab.com g/p "$SHA" 777 "build"
[ "$RC" = 1 ] && printf '%s\n' "$OUT" | grep -Fxq "RETRY_STATUS=refused" && ok || bad "retry: a second retry of the same job must be refused: $OUT"
[ "$(calls 'jobs/.*/retry')" = 1 ] && ok || bad "retry: the refused retry still reached the forge"
run retry gitlab gitlab.com g/p "$SHA" 502 "deploy"
[ "$RC" = 0 ] && ok || bad "retry: a different job must still be retryable: $OUT"

new_case   # a retry the forge refused is not recorded as used
echo '{"message":"403 Forbidden"}' > "$FIX/retry"; echo 403 > "$FIX/retry.code"
run retry gitlab gitlab.com g/p "$SHA" 501 "build"
[ "$RC" = 1 ] && printf '%s\n' "$OUT" | grep -Fxq "RETRY_STATUS=failed" && ok || bad "retry 403: want RETRY_STATUS=failed: $OUT"
echo '{"id":999}' > "$FIX/retry"; echo 201 > "$FIX/retry.code"
run retry gitlab gitlab.com g/p "$SHA" 501 "build"
[ "$RC" = 0 ] && ok || bad "retry 403: the failed attempt consumed the one retry: $OUT"

new_case
echo '{}' > "$FIX/rerun"; echo 201 > "$FIX/rerun.code"
run retry github github.com gopallin/dotai "$SHA" 921 "test (20.x)"
[ "$RC" = 0 ] && grep -q -- '--request POST .*actions/jobs/921/rerun' "$FIX/calls.log" && ok \
  || bad "github retry: want a POST to actions/jobs/921/rerun: $OUT"

# ── SKILL.md and the script agree ────────────────────────────────────────────
# Step 6 tells the agent what each status means; a status the script can print
# but the skill never mentions is one the agent has to guess at.
grep -q '^### Step 6' "$SKILL" && ok || bad "SKILL.md has no Step 6"
STEP6=$(awk '/^### Step 6/{g=1} /^## Verification/{g=0} g' "$SKILL")
for st in success merged failed running none canceled manual skipped timeout unknown; do
  grep -Fq "finish $st" "$WATCH" || grep -Fq "echo $st" "$WATCH" || bad "script no longer produces '$st' — update this list"
  printf '%s' "$STEP6" | grep -Fq "\`$st\`" && ok || bad "SKILL.md Step 6 does not say what PIPELINE_STATUS=$st means"
done
printf '%s' "$STEP6" | grep -Fq 'pipeline-watch.sh' && ok || bad "Step 6 does not run pipeline-watch.sh"
printf '%s' "$STEP6" | grep -Fq 'git rev-parse HEAD' && ok || bad "Step 6 must pass the full sha of the push"
printf '%s' "$STEP6" | grep -Eqi '(three|3) fix' && ok || bad "Step 6 lost the cap on fix rounds"
printf '%s' "$STEP6" | grep -Fq 'allow_failure' && ok || bad "Step 6 no longer forbids allow_failure as a fix"
printf '%s' "$STEP6" | grep -Fqi 'force-push' && ok || bad "Step 6 no longer forbids force-pushing a fix"
printf '%s' "$STEP6" | grep -Fqi 'never merge' && ok || bad "Step 6 no longer forbids merging"
# Waiting in nine-minute foreground calls re-reads the session once per call.
# On Claude Code the step must ask for one background call with the full budget.
printf '%s' "$STEP6" | grep -Fq 'run_in_background' && ok || bad "Step 6 no longer runs the watcher in the background on Claude Code"
printf '%s' "$STEP6" | grep -Fq 'DOTAI_PIPELINE_TIMEOUT=3600 bash "$WATCH" watch' && ok \
  || bad "Step 6's background call does not carry the full 60-minute budget"
grep -Fq -- '--no-watch' "$SKILL" && ok || bad "SKILL.md lost the --no-watch option"
grep -Fq 'watch=yes' "$SKILL" && ok || bad "the echoed decision line does not show watch="

# The script ships next to SKILL.md; every root Step 6 looks in must be one an
# installer writes to (asserted for real in tests/skills-install.test.sh).
for root in '.claude/skills/deliver' '.codex/skills/deliver' '.gemini/config/skills/deliver'; do
  printf '%s' "$STEP6" | grep -Fq "$root" && ok || bad "Step 6 does not look for the script under ~/$root"
done

# Forge detection already lives in three places in this repo; the watcher takes
# Step 5's result and must not become the fourth.
grep -Eq 'git remote|remote get-url' "$WATCH" && bad "pipeline-watch.sh re-detects the forge from the remote" || ok
grep -Eq '^set -[a-z]*e' "$WATCH" && bad "pipeline-watch.sh sets -e, which ends it before PIPELINE_STATUS is printed" || ok

echo "deliver-pipeline-watch: $PASS passed, $FAIL failed"
[ "$FAIL" -eq 0 ]
