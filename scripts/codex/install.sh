#!/usr/bin/env bash
#
# install-codex.sh — install dotai into Codex CLI (~/.codex/)
#
# What this does:
#   1. Syncs global rules from dotai/GLOBAL_RULES.md to ~/.codex/AGENTS.md
#   2. Copies Codex hook scripts to ~/.codex/hooks/
#   3. Registers lifecycle hooks in ~/.codex/hooks.json

set -euo pipefail

command -v jq >/dev/null 2>&1 || {
  echo "Error: jq is required. Install with: brew install jq"
  exit 1
}

DOTAI_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CODEX_DIR="$HOME/.codex"

echo "Installing dotai → Codex CLI ($CODEX_DIR)"
echo ""

# ── 1. Global Rules Sync ──────────────────────────────────────────────────────

mkdir -p "$CODEX_DIR"
if [ -f "$DOTAI_DIR/GLOBAL_RULES.md" ]; then
  cp "$DOTAI_DIR/GLOBAL_RULES.md" "$CODEX_DIR/AGENTS.md"
  echo "✅ Global Rules       → $CODEX_DIR/AGENTS.md"
fi

# ── 2. TUI status line ───────────────────────────────────────────────────────

CONFIG_FILE="$CODEX_DIR/config.toml"
STATUS_LINE='status_line = ["model-with-reasoning", "context-used", "used-tokens", "total-input-tokens", "total-output-tokens", "five-hour-limit", "weekly-limit", "git-branch"]'
touch "$CONFIG_FILE"
CONFIG_TMP=$(mktemp "$CODEX_DIR/config.toml.XXXXXX")

awk -v status_line="$STATUS_LINE" '
  /^\[tui\][[:space:]]*$/ {
    tui_seen = 1
    in_tui = 1
    print
    next
  }
  in_tui && /^\[/ {
    if (!status_line_written) print status_line
    status_line_written = 1
    in_tui = 0
    print
    next
  }
  in_tui && /^[[:space:]]*status_line[[:space:]]*=/ {
    if (!status_line_written) print status_line
    status_line_written = 1
    next
  }
  { print }
  END {
    if (in_tui && !status_line_written) print status_line
    if (!tui_seen && !in_tui) {
      print ""
      print "[tui]"
      print status_line
    }
  }
' "$CONFIG_FILE" > "$CONFIG_TMP"
mv "$CONFIG_TMP" "$CONFIG_FILE"
echo "✅ TUI status line    → $CONFIG_FILE"

# ── 2b. Response verbosity ───────────────────────────────────────────────────
#
# Codex's native output-length knob, alongside the model_reasoning_effort key it
# already reads. It acts at the API layer, so unlike a line in AGENTS.md it cannot
# be crowded out by a long tool-heavy session.
#
# Seeded ONLY when absent, for the same reason as Claude's outputStyle: this is a
# preference dial, not a dotai-owned key, and a re-install must not overwrite a
# value the user tuned. Status: [binary] — the key is present in the codex 0.153.4
# executable; it has NOT been observed changing output in a live session.
#
# model_verbosity is a TOP-LEVEL key. Appending it at EOF would land it inside
# whatever [table] happens to be last (config.toml ends in [projects.…] /
# [hooks.state.…] blocks), where TOML reads it as a member of that table and Codex
# never sees it. So it is inserted before the FIRST table header instead.
MODEL_VERBOSITY='model_verbosity = "medium"'

if grep -Eq '^[[:space:]]*model_verbosity[[:space:]]*=' "$CONFIG_FILE"; then
  echo "✅ Response verbosity → $CONFIG_FILE (kept existing model_verbosity)"
else
  CONFIG_TMP=$(mktemp "$CODEX_DIR/config.toml.XXXXXX")
  awk -v line="$MODEL_VERBOSITY" '
    !written && /^[[:space:]]*\[/ {
      print line
      written = 1
    }
    { print }
    END { if (!written) print line }
  ' "$CONFIG_FILE" > "$CONFIG_TMP"
  mv "$CONFIG_TMP" "$CONFIG_FILE"
  echo "✅ Response verbosity → $CONFIG_FILE ($MODEL_VERBOSITY)"
fi

# ── 3. Commands (Codex custom prompts: ~/.codex/prompts/*.md → /name) ─────────

mkdir -p "$CODEX_DIR/prompts"
for cmd in precommit plan map next-ticket handoff prompt incident; do
  cp "$DOTAI_DIR/commands/$cmd.md" "$CODEX_DIR/prompts/$cmd.md"
done

# Point the execution line at the Codex copy of the helper script.
# Anchored on $HOME so it rewrites ONLY that line: precommit.md also names the
# project-local override path `.claude/commands/precommit.sh` in prose, and that
# one is CLI-independent — precommit.sh looks for it under .claude/ everywhere.
sed -i '' 's|[$]HOME/\.claude/commands/precommit\.sh|$HOME/.codex/prompts/precommit.sh|g' "$CODEX_DIR/prompts/precommit.md" 2>/dev/null || \
sed -i 's|[$]HOME/\.claude/commands/precommit\.sh|$HOME/.codex/prompts/precommit.sh|g' "$CODEX_DIR/prompts/precommit.md"

# Copy helper scripts
cp "$DOTAI_DIR/commands/precommit.sh" "$CODEX_DIR/prompts/precommit.sh"
chmod +x "$CODEX_DIR/prompts/precommit.sh"
cp "$DOTAI_DIR/commands/prompt-template.sh" "$CODEX_DIR/prompts/prompt-template.sh"
chmod +x "$CODEX_DIR/prompts/prompt-template.sh"

for cmd in precommit plan map next-ticket handoff prompt incident; do
  echo "✅ /$cmd prompt → $CODEX_DIR/prompts/$cmd.md"
done
echo "✅ /precommit script  → $CODEX_DIR/prompts/precommit.sh"
echo "✅ /prompt template   → $CODEX_DIR/prompts/prompt-template.sh"

# ── 3b. Skills (Codex discovers ~/.codex/skills/<name>/SKILL.md) ──────────────

# Codex keeps its own skills under skills/.system/ and reads user skills from the
# same root, so dotai skills install alongside without touching .system.
CODEX_SKILLS="$CODEX_DIR/skills"
mkdir -p "$CODEX_SKILLS"
if [ -d "$DOTAI_DIR/skills" ]; then
  rm -f "$CODEX_SKILLS"/*.md
  for skill_dir in "$DOTAI_DIR/skills"/*/; do
    [ -f "$skill_dir/SKILL.md" ] || continue
    name=$(basename "$skill_dir")
    rm -rf "$CODEX_SKILLS/$name"
    mkdir -p "$CODEX_SKILLS/$name"
    cp -R "$skill_dir." "$CODEX_SKILLS/$name/"
    INSTALLED_SKILLS="${INSTALLED_SKILLS:+$INSTALLED_SKILLS · }$name"
    echo "✅ /$name skill → $CODEX_SKILLS/$name/SKILL.md"
  done
fi

# A renamed skill leaves its old directory behind (this copies, it does not sync).
# Here that matters most: Codex has no built-in of that name, so the stale one would
# keep answering and quietly run an out-of-date workflow.
# shellcheck source=../lib/retired-skills.sh
source "$DOTAI_DIR/scripts/lib/retired-skills.sh"
retire_dotai_skills "$CODEX_SKILLS"

# ── 4. Install hook scripts ───────────────────────────────────────────────────

mkdir -p "$CODEX_DIR/hooks/shared"
cp "$DOTAI_DIR/hooks/codex/stop-guard.sh" "$CODEX_DIR/hooks/stop-guard.sh"
chmod +x "$CODEX_DIR/hooks/stop-guard.sh"
echo "✅ codex/stop-guard.sh     → $CODEX_DIR/hooks/stop-guard.sh"

cp "$DOTAI_DIR/hooks/shared/branch-guard.sh" "$CODEX_DIR/hooks/shared/branch-guard.sh"
chmod +x "$CODEX_DIR/hooks/shared/branch-guard.sh"
echo "✅ shared/branch-guard.sh  → $CODEX_DIR/hooks/shared/branch-guard.sh"

cp "$DOTAI_DIR/hooks/shared/glab-guard.sh" "$CODEX_DIR/hooks/shared/glab-guard.sh"
chmod +x "$CODEX_DIR/hooks/shared/glab-guard.sh"
echo "✅ shared/glab-guard.sh    → $CODEX_DIR/hooks/shared/glab-guard.sh"

cp "$DOTAI_DIR/hooks/shared/secret-guard.sh" "$CODEX_DIR/hooks/shared/secret-guard.sh"
chmod +x "$CODEX_DIR/hooks/shared/secret-guard.sh"
echo "✅ shared/secret-guard.sh  → $CODEX_DIR/hooks/shared/secret-guard.sh"

cp "$DOTAI_DIR/hooks/shared/deployed-guard.sh" "$CODEX_DIR/hooks/shared/deployed-guard.sh"
chmod +x "$CODEX_DIR/hooks/shared/deployed-guard.sh"
echo "✅ shared/deployed-guard.sh → $CODEX_DIR/hooks/shared/deployed-guard.sh"

# grounding-guard (blocks the first code edit until /ground passes)
cp "$DOTAI_DIR/hooks/codex/grounding-guard.sh" "$CODEX_DIR/hooks/grounding-guard.sh"
chmod +x "$CODEX_DIR/hooks/grounding-guard.sh"
echo "✅ grounding-guard.sh      → $CODEX_DIR/hooks/grounding-guard.sh"

# context-budget-guard (advisory: reminds to start fresh when session grows large)
cp "$DOTAI_DIR/hooks/codex/context-budget-guard.sh" "$CODEX_DIR/hooks/context-budget-guard.sh"
chmod +x "$CODEX_DIR/hooks/context-budget-guard.sh"
echo "✅ context-budget-guard.sh → $CODEX_DIR/hooks/context-budget-guard.sh"

# handoff-reminder (SessionStart on /clear)
cp "$DOTAI_DIR/hooks/codex/handoff-reminder.sh" "$CODEX_DIR/hooks/handoff-reminder.sh"
chmod +x "$CODEX_DIR/hooks/handoff-reminder.sh"
echo "✅ handoff-reminder.sh     → $CODEX_DIR/hooks/handoff-reminder.sh"

# ── 5. Register hooks in hooks.json ──────────────────────────────────────────

HOOKS_FILE="$CODEX_DIR/hooks.json"

if [[ -f "$HOOKS_FILE" ]] && [[ -s "$HOOKS_FILE" ]]; then
  EXISTING=$(cat "$HOOKS_FILE")
else
  EXISTING="{}"
fi

# timeout is seconds in Codex CLI
UPDATED=$(echo "$EXISTING" | jq --arg home "$HOME" '
  # Register Stop hook
  .hooks.Stop = ([
    {
      "hooks": [
        {
          "type": "command",
          "command": "bash \($home)/.codex/hooks/stop-guard.sh",
          "timeout": 15
        }
      ]
    }
  ] + (.hooks.Stop // [] | map(select(
    (.hooks[0].command | test("stop-guard\\.sh$")) | not
  )))) |
  # Register PreToolUse hook for branch-guard
  .hooks.PreToolUse = ([
    {
      "matcher": "Bash",
      "hooks": [
        {
          "type": "command",
          "command": "bash \($home)/.codex/hooks/shared/branch-guard.sh",
          "timeout": 5
        }
      ]
    },
    {
      "matcher": "Bash",
      "hooks": [
        {
          "type": "command",
          "command": "bash \($home)/.codex/hooks/context-budget-guard.sh",
          "timeout": 5
        }
      ]
    },
    {
      "matcher": "Bash",
      "hooks": [
        {
          "type": "command",
          "command": "bash \($home)/.codex/hooks/shared/glab-guard.sh",
          "timeout": 5
        }
      ]
    },
    {
      "matcher": "Bash",
      "hooks": [
        {
          "type": "command",
          "command": "bash \($home)/.codex/hooks/shared/secret-guard.sh",
          "timeout": 5
        }
      ]
    },
    {
      "matcher": "apply_patch",
      "hooks": [
        {
          "type": "command",
          "command": "bash \($home)/.codex/hooks/shared/deployed-guard.sh",
          "timeout": 5
        },
        {
          "type": "command",
          "command": "bash \($home)/.codex/hooks/grounding-guard.sh",
          "timeout": 10
        }
      ]
    }
  ] + (.hooks.PreToolUse // [] | map(select(
    (.hooks[0].command | test("branch-guard\\.sh$|context-budget-guard\\.sh$|glab-guard\\.sh$|secret-guard\\.sh$|grounding-guard\\.sh$|deployed-guard\\.sh$")) | not
  )))) |
  # Register SessionStart hook for handoff reminders after /clear
  .hooks.SessionStart = ([
    {
      "matcher": "clear",
      "hooks": [
        {
          "type": "command",
          "command": "bash \($home)/.codex/hooks/handoff-reminder.sh",
          "timeout": 10
        }
      ]
    }
  ] + (.hooks.SessionStart // [] | map(select(
    (.hooks[0].command | test("handoff-reminder\\.sh$")) | not
  ))))
')

echo "$UPDATED" > "$HOOKS_FILE"
echo "✅ Hooks registered  → $HOOKS_FILE"

# ── 5b. Report hooks that are registered but NOT trusted ─────────────────────
#
# Codex gates every hook behind a trust prompt that Claude Code and agy do not
# have: "Hooks need review — hooks can run outside the sandbox after you trust
# them", offering "Trust all and continue" / "Review hooks" / "Continue without
# trusting (hooks won't run)". Declining writes `enabled = false` into
# config.toml under [hooks.state], and the hook never fires again. [binary]
#
# Writing hooks.json is therefore NOT evidence that a guard runs, and the line
# above says only that the file was written. Observed 2026-09-15 on this machine:
# branch-guard, stop-guard, glab-guard and context-budget-guard had all been
# sitting at `enabled = false` — registered, on disk, and completely inert. That
# is the exact "looks installed, does nothing" failure this repo exists to catch,
# so the installer now reads the state back and names what cannot run.
#
# Reporting only. It never writes trust state: `enabled = false` is a security
# answer the user gave Codex deliberately, and forging it here would be dotai
# overriding a human decision about which scripts may run outside the sandbox.
#
# Fails OPEN and silent — a missing/unparsable config.toml, an absent
# [hooks.state], or a jq lookup miss must never break an install over a warning.

report_untrusted_codex_hooks() {
  local config="$1" hooks_file="$2"
  [[ -f "$config" && -f "$hooks_file" ]] || return 0

  local disabled
  # Collect the [hooks.state."…"] keys whose block carries `enabled = false`.
  # A block ends at the next line starting with '[' — TOML tables are flat here.
  disabled=$(awk '
    /^\[hooks\.state\."/ {
      key = $0
      sub(/^\[hooks\.state\."/, "", key)
      sub(/"\][[:space:]]*$/, "", key)
      current = key
      next
    }
    /^\[/ { current = "" }
    current != "" && /^[[:space:]]*enabled[[:space:]]*=[[:space:]]*false/ {
      print current
      current = ""
    }
  ' "$config" 2>/dev/null) || return 0

  [[ -n "$disabled" ]] || return 0

  local reported=0 key event group idx pascal cmd part
  while IFS= read -r key; do
    [[ -n "$key" ]] || continue
    # The key is "<abs path to hooks.json>:<event>:<group>:<hook>". Take the LAST
    # three fields, never `cut -f2-4` — the path itself can contain a colon and
    # that would silently shift every field by one.
    idx=${key##*:};        key=${key%:*}
    group=${key##*:};      key=${key%:*}
    event=${key##*:}
    case "$group$idx" in ''|*[!0-9]*) continue ;; esac

    # config.toml spells events snake_case; hooks.json spells them PascalCase.
    pascal=""
    local IFS=_
    for part in $event; do
      pascal="$pascal$(printf '%s' "${part:0:1}" | tr '[:lower:]' '[:upper:]')${part:1}"
    done
    unset IFS

    cmd=$(jq -r --arg e "$pascal" --argjson g "$group" --argjson h "$idx" \
      '(.hooks[$e][$g].hooks[$h].command // "") | split("/") | last' \
      "$hooks_file" 2>/dev/null) || cmd=""
    [[ -n "$cmd" && "$cmd" != "null" ]] || continue

    if [[ $reported -eq 0 ]]; then
      echo ""
      echo "⚠️  Registered but NOT RUNNING — Codex has these hooks disabled:"
      reported=1
    fi
    printf '      %-26s (%s)\n' "$cmd" "$pascal"
  done <<< "$disabled"

  if [[ $reported -eq 1 ]]; then
    echo "    Codex requires you to trust a hook before it runs, and these were"
    echo "    declined (enabled = false in $config)."
    echo "    Fix inside Codex:  /hooks  → trust, then toggle each one on."
    echo "    Until then the ✅ above means the file was written, not that the guard fires."
  fi
}

report_untrusted_codex_hooks "$CONFIG_FILE" "$HOOKS_FILE" || true

# ── Done ──────────────────────────────────────────────────────────────────────

echo ""
echo "dotai → Codex CLI installed."
echo ""
echo "Available after restart:"
echo "  /plan            single-session design planning (save to plan.md, optionally decompose into tickets)"
echo "  /map             chart a multi-session effort as decision tickets, one per session"
echo "  /next-ticket     pick up the next unblocked ticket (one context-sized slice per session)"
echo "  /handoff         save a compact resume file before starting fresh (local-only, never committed)"
echo "  /precommit       run lint + build + test"
echo "  /prompt          turn a rough idea into a structured, AI-ready task prompt"
# Derived from what was actually installed — a hardcoded list silently goes
# stale the moment a skill is added (it already had, omitting reviewer-rules).
echo "  skills/          ${INSTALLED_SKILLS:-(none)}"
echo "  statusline       model · context · token usage · rate limits · git branch"
echo "  stop-guard       auto-blocks stopping if verifications incomplete"
echo "  branch-guard     prevents accidental pushes to master/main"
echo "  glab-guard       blocks glab CLI, directs to curl + \$GITLAB_TOKEN + jq"
echo "  secret-guard     blocks 'security dump-keychain' (unbounded secret dump)"
echo "  grounding-guard  auto-blocks the first code edit until /ground passes"
echo "  context-budget-guard advisory: reminds to start fresh when the session grows large"
echo "  handoff-reminder after /clear: offers /resume + /handoff or transcript reconstruction"

