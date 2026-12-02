#!/usr/bin/env bash
#
# skill-probe.sh — after an install, ask Claude Code which skills and slash
# commands it ACTUALLY loaded, and name any of dotai's that are missing.
#
# Why: on 2026-12-02 dotai's `ship` skill was found to be dead on Claude Code.
# It was installed correctly at ~/.claude/skills/ship/SKILL.md, but 2.1.330
# reserves `ship` / `ship-local` / `steward` for bundled skills and does not
# load a user skill with one of those names. /ship ran the built-in. Nothing
# warned: the file was on disk and the installer printed ✅. That is this
# repo's recurring failure — installed, and silently doing nothing.
#
# A hardcoded list of reserved names cannot catch that: `ship` was on no list
# until it was taken. So this reads the loaded set from the CLI itself.
#
# How [probed 2.1.330]: `claude -p … --output-format stream-json --verbose`
# emits a `system`/`init` record carrying `skills` and `slash_commands`, both
# arrays of NAMES. A shadowed skill is simply absent (`ship` was missing while
# `ship-local` was listed).
#
# Known blind spot: names only, no source. A bundled skill that took a name and
# was still listed UNDER that name would pass this check. Not observed.
#
# Reporting only — always exits 0. It never renames, deletes or edits settings:
# which name to give up is the owner's call. And "could not verify" is its own
# outcome: it is neither a pass nor a collision.
#
# Called by the top-level install.sh, not by scripts/claude/install.sh. The
# test suites run that sub-installer directly in a temp HOME many times, and a
# probe inside it would make a real, billed CLI call on every one.
#
# Claude Code only, on purpose. Codex and agy have no verified machine-readable
# skill listing (asking the model to list them is not a check), and `agy -p`
# can exceed 90s. Do not port this as a copy that cannot fire.
#
# Test seam: DOTAI_SKILL_PROBE_JSON=<file> is read instead of calling the CLI.

# No `set -e`: every failure below has to end in a printed outcome and exit 0.
set -uo pipefail

DOTAI_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PROBE_TIMEOUT="${DOTAI_SKILL_PROBE_TIMEOUT:-90}"

unverified() {
  echo ""
  echo "⚠️  Could not verify which skills Claude Code loaded: $1"
  echo "    This is NOT a pass. To check by hand, type / in Claude Code and look"
  echo "    for each dotai skill, or re-run:  bash $DOTAI_DIR/scripts/claude/skill-probe.sh"
  exit 0
}

command -v jq >/dev/null 2>&1 || unverified "jq is not installed"

# What dotai installs, derived from the repo — never a hardcoded list.
EXPECTED_SKILLS=()
for d in "$DOTAI_DIR/skills"/*/; do
  [[ -f "$d/SKILL.md" ]] && EXPECTED_SKILLS+=("$(basename "$d")")
done
EXPECTED_COMMANDS=()
for f in "$DOTAI_DIR/commands"/*.md; do
  [[ -f "$f" ]] && EXPECTED_COMMANDS+=("$(basename "$f" .md)")
done
[[ ${#EXPECTED_SKILLS[@]} -gt 0 || ${#EXPECTED_COMMANDS[@]} -gt 0 ]] \
  || unverified "found no skills or commands under $DOTAI_DIR"

if [[ -n "${DOTAI_SKILL_PROBE_JSON:-}" ]]; then
  [[ -f "$DOTAI_SKILL_PROBE_JSON" ]] || unverified "fixture $DOTAI_SKILL_PROBE_JSON does not exist"
  RAW=$(cat "$DOTAI_SKILL_PROBE_JSON" 2>/dev/null) || RAW=""
else
  command -v claude >/dev/null 2>&1 || unverified "the claude CLI is not on PATH"
  command -v perl   >/dev/null 2>&1 || unverified "perl is not available to bound the probe's run time"
  echo ""
  echo "Checking which skills Claude Code actually loads (one short headless call)…"
  # From $HOME, so a project's own .claude/ cannot add or hide a name. Haiku
  # and one turn keep the cost down. macOS ships no `timeout`, hence perl's alarm.
  RAW=$(cd "$HOME" 2>/dev/null && perl -e 'alarm shift; exec @ARGV' "$PROBE_TIMEOUT" \
    claude -p "Reply with the single word ok." --model haiku --max-turns 1 \
      --output-format stream-json --verbose --no-session-persistence 2>/dev/null) || true
fi

# `fromjson?` so one non-JSON line (a warning, a banner) cannot abort the parse.
INIT=$(printf '%s\n' "$RAW" | jq -R -c '
  fromjson? | select(type == "object" and .type == "system" and .subtype == "init")
' 2>/dev/null | head -n 1) || INIT=""
[[ -n "$INIT" ]] || unverified "the CLI returned no init record (not logged in, offline, timed out, or the output format changed)"

SHAPE=$(printf '%s' "$INIT" | jq -r '
  if ((.skills | type) == "array") and ((.slash_commands | type) == "array") then "ok" else "bad" end
' 2>/dev/null) || SHAPE="bad"
[[ "$SHAPE" == "ok" ]] || unverified "the init record has no skills/slash_commands arrays (the output format changed)"

loaded() {   # loaded <jq array path> <name>
  printf '%s' "$INIT" | jq -e --arg n "$2" "$1 | index(\$n) != null" >/dev/null 2>&1
}

MISSING=()
for s in ${EXPECTED_SKILLS[@]+"${EXPECTED_SKILLS[@]}"}; do
  loaded '.skills' "$s" || MISSING+=("/$s  (skill)")
done
for c in ${EXPECTED_COMMANDS[@]+"${EXPECTED_COMMANDS[@]}"}; do
  loaded '.slash_commands' "$c" || MISSING+=("/$c  (command)")
done

VERSION=$(printf '%s' "$INIT" | jq -r '.claude_code_version // "unknown"' 2>/dev/null) || VERSION="unknown"

if [[ ${#MISSING[@]} -eq 0 ]]; then
  echo "✅ Claude Code $VERSION loaded all $(( ${#EXPECTED_SKILLS[@]} + ${#EXPECTED_COMMANDS[@]} )) dotai skills and commands"
  exit 0
fi

echo ""
echo "⚠️  Installed but NOT LOADED by Claude Code $VERSION:"
for m in "${MISSING[@]}"; do
  echo "      $m"
done
echo "    The file is on disk, but the CLI does not list it — typing the slash"
echo "    command runs something else, or nothing. The usual cause is a built-in"
echo "    that reserved the name (this is how /ship was lost). Rename the dotai"
echo "    one; a reserved name cannot be overridden. See scripts/lib/retired-skills.sh."
exit 0
