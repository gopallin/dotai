#!/usr/bin/env bash
#
# retired-skills.sh — sourced by all three installers; removes a dotai skill
# that was RENAMED, from the skills root the installer was just writing to.
#
# Why this exists: the installers copy skills/<name>/ and never sync, so a
# rename leaves the old directory installed. On Codex and agy that means the
# old slash command keeps working and silently runs a version that is no longer
# updated. (Same class as the flat skills/<name>.md cleanup — an upgrade that
# leaves the previous layout behind looks installed two different ways.)
#
# 2026-12-02: `ship` → `deliver`. Claude Code 2.1.330 reserves the names
# `ship`, `ship-local` and `steward` for its bundled skills and does not load a
# user skill called `ship` at all, so /ship ran the built-in instead.
#
# Removal is CONDITIONAL. This deletes a directory under the user's home, and
# the path is a plain word another tool (or the user) may reuse. A directory is
# removed only when its SKILL.md says `name: <old>` AND matches a signature
# every dotai version of that skill carried; anything else is left alone and
# named. One list, one copy — do not paste this into an installer.

# "<old name>|<new name>|<ERE that every dotai version of the old SKILL.md matches>"
# The signature must not contain a `|`.
DOTAI_RETIRED_SKILLS=(
  'ship|deliver|^description: Run full test suite.*/ship'
)

# retire_dotai_skills <skills root>
# Never fails: the installers run under `set -e`, and a cleanup that cannot
# classify a directory must leave it and carry on.
retire_dotai_skills() {
  local root="$1" entry old new sig file
  [[ -d "$root" ]] || return 0
  for entry in "${DOTAI_RETIRED_SKILLS[@]}"; do
    IFS='|' read -r old new sig <<< "$entry"
    [[ -n "$old" && -n "$sig" ]] || continue
    file="$root/$old/SKILL.md"
    [[ -f "$file" ]] || continue
    if grep -Fqx "name: $old" "$file" 2>/dev/null && grep -Eq "$sig" "$file" 2>/dev/null; then
      rm -rf "${root:?}/$old"
      echo "🧹 removed retired /$old skill → $root/$old (renamed to /$new)"
    else
      echo "ℹ️  kept $root/$old — it is not dotai's retired /$old skill, so it was left alone"
    fi
  done
  return 0
}
