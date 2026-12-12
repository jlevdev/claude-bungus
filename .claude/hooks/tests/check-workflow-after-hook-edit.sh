#!/bin/bash
# Reruns workflow-test.sh whenever the hooks change, so an edit that blocks
# everyday work (commit, push, merge, ...) is caught the moment it's made,
# not in CI. Registered as a PostToolUse hook on Bash|Edit|Write|MultiEdit
# in this repo's .claude/settings.json only: it guards development of the
# hooks, so the plugin (.claude/hooks/hooks.json) doesn't ship it.
#
# Cheap when nothing changed: it fingerprints .claude/hooks/ and
# .claude/settings.json and runs the test only when the fingerprint differs
# from the last passing run. Hooks edited through Bash (sed, scripts) are
# caught the same way as through Edit/Write. On failure it exits 2, which
# shows the failing steps to the agent, and keeps rerunning until fixed.

ROOT="${CLAUDE_PROJECT_DIR:-}"
[[ -n "$ROOT" && -d "$ROOT/.claude/hooks" ]] || exit 0
cat > /dev/null  # the tool input isn't needed

FP=$( (cd "$ROOT" && find .claude/hooks .claude/settings.json -type f -print0 | sort -z | xargs -0 sha256sum) 2>/dev/null | sha256sum | cut -c1-32)
STATE="${TMPDIR:-/tmp}/claude-bungus-workflow-$(printf '%s' "$ROOT" | sha256sum | cut -c1-12)"
[[ -f "$STATE" && "$(cat "$STATE")" == "$FP" ]] && exit 0

OUT=$("$ROOT/.claude/hooks/tests/workflow-test.sh" -q 2>&1)
if [[ $? -eq 0 ]]; then
  printf '%s' "$FP" > "$STATE"
  exit 0
fi
{
  echo "The hooks changed and the day-to-day workflow test now fails: an everyday command (branch, add, commit, push, merge, resolve a conflict, ...) is blocked or broken. Fix the hook, or if the block is intended, update .claude/hooks/tests/workflow-test.sh and CLAUDE.md's hook guidance with it."
  echo
  printf '%s\n' "$OUT" | grep -E '^  (REGRESSION|BROKEN|POLICY|SETUP)|summary' | cut -c1-400
} >&2
exit 2
