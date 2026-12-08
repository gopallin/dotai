#!/usr/bin/env bash

# /deliver routes step 5 by forge, so the remote-URL parser must be right for every
# URL form git accepts. Two failure modes this pins down:
#   - a naive `sed` capturing only the last two path segments truncates GitLab
#     nested subgroups (group/sub/proj → sub/proj), pointing the API at a project
#     that does not exist;
#   - a `[0-9]*/` glob to drop an ssh :port also eats an org whose name starts
#     with a digit, because in shell that pattern means "one digit then anything".
#
# The snippet under test is extracted from skills/deliver/SKILL.md itself rather than
# copied, so the doc and the test cannot drift apart.

set -uo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SKILL="$ROOT/skills/deliver/SKILL.md"

PASS=0
FAIL=0

# Pull the detection block out of the skill. Rather than relying on "the first
# bash fence in Step 5" (which breaks if a new fence is added before the forge
# parser), locate the fence that actually contains the parser by anchoring on
# the distinctive `t=${REMOTE_URL` line that opens the URL-stripping logic.
SNIPPET=$(awk '
  /^```bash$/         { grab=1; buf=""; next }
  grab && /^```$/     { if (buf ~ /\nt=\$\{REMOTE_URL/) { print buf }; grab=0; buf=""; next }
  grab                { buf = buf "\n" $0 }
' "$SKILL")

[ -n "$SNIPPET" ] || { echo "❌ could not extract the Step 5 detection snippet from $SKILL" >&2; exit 1; }

# Keep only the pure parsing logic: everything from the scheme strip through the
# PROJECT_PATH assignment. Cutting at a boundary beats filtering line-by-line,
# which silently leaves dangling line continuations behind.
SNIPPET=$(printf '%s\n' "$SNIPPET" \
  | sed -n '/^t=\${REMOTE_URL/,/^PROJECT_PATH=/p')

printf '%s' "$SNIPPET" | grep -q '^PROJECT_PATH=' \
  || { echo "❌ extracted snippet does not end at PROJECT_PATH= — Step 5 layout changed" >&2; exit 1; }

detect() {
  REMOTE_URL=$1
  eval "$SNIPPET"
  printf '%s|%s\n' "$FORGE_HOST" "$PROJECT_PATH"
}

route() {
  case "$1" in
    *gitlab*) echo gitlab ;;
    *github*) echo github ;;
    *)        echo unknown ;;
  esac
}

while IFS='|' read -r url want_host want_path want_route; do
  [ -n "$url" ] || continue
  got=$(detect "$url")
  want="$want_host|$want_path"
  if [ "$got" != "$want" ]; then
    FAIL=$((FAIL+1)); echo "❌ $url → got $got, want $want" >&2; continue
  fi
  got_route=$(route "$want_host")
  if [ "$got_route" != "$want_route" ]; then
    FAIL=$((FAIL+1)); echo "❌ $url → route $got_route, want $want_route" >&2; continue
  fi
  PASS=$((PASS+1))
done <<'CASES'
git@github.com:gopallin/dotai.git|github.com|gopallin/dotai|github
https://github.com/gopallin/dotai.git|github.com|gopallin/dotai|github
https://github.com/gopallin/dotai|github.com|gopallin/dotai|github
ssh://git@github.com/gopallin/dotai.git|github.com|gopallin/dotai|github
git@gitlab.com:group/proj.git|gitlab.com|group/proj|gitlab
git@gitlab.com:group/sub/proj.git|gitlab.com|group/sub/proj|gitlab
https://gitlab.example.com/a/b/c/d.git|gitlab.example.com|a/b/c/d|gitlab
ssh://git@gitlab.example.com:2222/group/proj.git|gitlab.example.com|group/proj|gitlab
https://gitlab.com/123org/repo.git|gitlab.com|123org/repo|gitlab
git@github.acme-corp.io:team/repo.git|github.acme-corp.io|team/repo|github
git@git.acme.com:team/repo.git|git.acme.com|team/repo|unknown
CASES

# The skill must not regress to a hardcoded gitlab.com host, which would silently
# POST a self-hosted project's MR to gitlab.com with a real token.
if grep -qE 'https://gitlab\.com/api' "$SKILL"; then
  FAIL=$((FAIL+1)); echo "❌ skill hardcodes https://gitlab.com/api — must use \$FORGE_HOST" >&2
else
  PASS=$((PASS+1))
fi

# GitHub needs BOTH paths: gh when present, REST API when it is not. Having only
# gh is what made step 5 unreachable on a machine without it.
if grep -q 'gh pr create' "$SKILL"; then PASS=$((PASS+1)); else
  FAIL=$((FAIL+1)); echo "❌ skill has no 'gh pr create' path for GitHub" >&2
fi
if grep -q 'repos/\$PROJECT_PATH/pulls' "$SKILL"; then PASS=$((PASS+1)); else
  FAIL=$((FAIL+1)); echo "❌ skill has no REST API fallback for GitHub" >&2
fi

# The API base must be derived: GitHub Enterprise is https://<host>/api/v3, so a
# hardcoded api.github.com silently targets the wrong server — the same class of
# bug as the hardcoded gitlab.com host.
if grep -q 'API_BASE' "$SKILL" && grep -q 'api/v3' "$SKILL"; then PASS=$((PASS+1)); else
  FAIL=$((FAIL+1)); echo "❌ GitHub API base is not derived from \$FORGE_HOST (Enterprise uses /api/v3)" >&2
fi

# The PR body must be built with jq, not interpolated into a JSON string.
if grep -q "jq -n --arg t" "$SKILL"; then PASS=$((PASS+1)); else
  FAIL=$((FAIL+1)); echo "❌ GitHub REST payload is not built with jq -n" >&2
fi

# A fine-grained PAT expires and its 404 means "repo not granted", not "no repo".
# Without that mapping the failure reads as a missing repository.
for code in 401 403 404 422; do
  grep -q "\`$code\`" "$SKILL" && PASS=$((PASS+1)) || {
    FAIL=$((FAIL+1)); echo "❌ skill does not explain HTTP $code for the GitHub API" >&2
  }
done

# The token must never be echoed. Catch an echo/printf that names the token vars.
if grep -nE '(echo|printf)[^|]*\$\{?(GITHUB_TOKEN|GH_TOKEN_VAL)' "$SKILL" >/dev/null; then
  FAIL=$((FAIL+1)); echo "❌ skill echoes the GitHub token" >&2
else
  PASS=$((PASS+1))
fi

# The GitHub path must never SEND a GitLab credential. Match actual use — a
# PRIVATE-TOKEN header or a Bearer of $GITLAB_TOKEN — not a prose warning that
# names the variable, which is worth keeping.
GH_SECTION=$(awk '/^#### 5a\./{f=1} /^#### 5b\./{f=0} f' "$SKILL")
if printf '%s' "$GH_SECTION" | grep -qE 'PRIVATE-TOKEN|Bearer \$\{?GITLAB_TOKEN'; then
  FAIL=$((FAIL+1)); echo "❌ GitHub path sends a GitLab credential" >&2
else
  PASS=$((PASS+1))
fi

# Symmetrically, the GitLab path must not send a GitHub token.
GL_SECTION=$(awk '/^#### 5b\./{f=1} /^#### 5c\./{f=0} f' "$SKILL")
if printf '%s' "$GL_SECTION" | grep -qE 'GITHUB_TOKEN|GH_TOKEN_VAL'; then
  FAIL=$((FAIL+1)); echo "❌ GitLab path references a GitHub token" >&2
else
  PASS=$((PASS+1))
fi

# The MR title must not carry a "draft:" prefix. GitLab parses it and returns
# draft:true, so the MR opens with its merge button blocked until a human clicks
# "Mark as ready" — while 5a never prefixed the GitHub title, making the same
# /deliver produce a ready PR and a blocked MR depending only on the forge.
# [probed: an MR opened by /deliver with the prefix came back {"draft": true}.]
if printf '%s' "$GL_SECTION" | grep -q -- '--arg title "draft:'; then
  FAIL=$((FAIL+1)); echo "❌ GitLab MR title carries a draft: prefix — the MR opens blocked" >&2
else
  PASS=$((PASS+1))
fi

# The MR/PR body must come from the repo's own template when it has one. The
# forge applies .gitlab/merge_request_templates/Default.md and
# .github/pull_request_template.md only in its web UI, so an API-opened MR with
# a hand-rolled "## Summary" body fails any CI gate that checks the template's
# sections (nxl-shipping-server MR !891, 2026-10-05).
for needle in '.gitlab/merge_request_templates/Default.md' '.github/pull_request_template.md' 'BODY_FILE'; do
  grep -Fq "$needle" "$SKILL" && PASS=$((PASS+1)) || {
    FAIL=$((FAIL+1)); echo "❌ skill does not build the body from the repo template ($needle missing)" >&2
  }
done
# Both forge paths must send that file, not an inline "## Summary" string.
if printf '%s' "$GL_SECTION" | grep -q -- '--rawfile body "$BODY_FILE"'; then PASS=$((PASS+1)); else
  FAIL=$((FAIL+1)); echo "❌ GitLab path does not send \$BODY_FILE via --rawfile" >&2
fi
if printf '%s' "$GH_SECTION" | grep -q -- '--rawfile body "$BODY_FILE"' \
   && printf '%s' "$GH_SECTION" | grep -q -- '--body-file "$BODY_FILE"'; then PASS=$((PASS+1)); else
  FAIL=$((FAIL+1)); echo "❌ GitHub path (REST and gh) does not send \$BODY_FILE" >&2
fi
if grep -qE -- "--arg body \"## Summary|printf '## Summary" "$SKILL"; then
  FAIL=$((FAIL+1)); echo "❌ skill still hard-codes a '## Summary' body on a forge path" >&2
else
  PASS=$((PASS+1))
fi
# One /deliver ships one repo; a cross-repo feature needs a second /deliver there.
grep -Fq 'One `/deliver` ships one repository' "$SKILL" && PASS=$((PASS+1)) || {
  FAIL=$((FAIL+1)); echo "❌ skill does not say that a sibling repo needs its own /deliver" >&2
}

# Frontend screenshot (Step 4.7). The owner's rules: taken before the body is
# built, embedded on GitLab only (GitHub has no REST API for PR images), and it
# must never stop the MR/PR from being opened.
L47=$(grep -n '^### Step 4\.7' "$SKILL" | head -1 | cut -d: -f1)
L5=$(grep -n '^### Step 5:' "$SKILL" | head -1 | cut -d: -f1)
if [ -n "$L47" ] && [ -n "$L5" ] && [ "$L47" -lt "$L5" ]; then PASS=$((PASS+1)); else
  FAIL=$((FAIL+1)); echo "❌ Step 4.7 (screenshot) is missing or comes after Step 5" >&2
fi
SHOT_SECTION=$(awk '/^### Step 4\.7/{f=1} /^### Step 5:/{f=0} f' "$SKILL")
for needle in '--no-screenshot' '--no-mr' 'never blocks the delivery' \
              'the PID you started' 'Never screenshot staging or production' \
              'save_to_disk' '--headless'; do
  printf '%s' "$SHOT_SECTION" | grep -Fq -- "$needle" && PASS=$((PASS+1)) || {
    FAIL=$((FAIL+1)); echo "❌ Step 4.7 lost a rule: $needle" >&2
  }
done
# The UI-file filter is what decides whether the step runs at all: run it.
UI_RE=$(printf '%s' "$SHOT_SECTION" | sed -n "s/.*grep -E '\(.*\)'.*/\1/p" | head -1)
[ -n "$UI_RE" ] || { FAIL=$((FAIL+1)); echo "❌ could not extract the UI-file pattern from Step 4.7" >&2; }
for f in src/views/Order.vue src/App.tsx src/a.jsx src/style.scss index.html; do
  printf '%s\n' "$f" | grep -qE "$UI_RE" && PASS=$((PASS+1)) || {
    FAIL=$((FAIL+1)); echo "❌ $f is not treated as a UI file" >&2; }
done
for f in app/Services/Order.php src/api/client.ts tests/order.spec.js docs/html.md package.json; do
  if printf '%s\n' "$f" | grep -qE "$UI_RE"; then
    FAIL=$((FAIL+1)); echo "❌ $f would trigger a screenshot" >&2
  else PASS=$((PASS+1)); fi
done
# The upload sends $GITLAB_TOKEN, so it must sit behind the gitlab host match
# and must not appear on the GitHub path.
if grep -Fq '/uploads' "$SKILL" && grep -B3 -F -- '--form "file=@$SCREENSHOT_FILE"' "$SKILL" | grep -Fq '*gitlab*)'; then
  PASS=$((PASS+1)); else
  FAIL=$((FAIL+1)); echo "❌ screenshot upload is not guarded by the gitlab host match" >&2
fi
if printf '%s' "$GH_SECTION" | grep -Fq '/uploads'; then
  FAIL=$((FAIL+1)); echo "❌ GitHub path calls an uploads endpoint" >&2
else PASS=$((PASS+1)); fi

echo "PASS=$PASS FAIL=$FAIL"
[ "$FAIL" -eq 0 ]
