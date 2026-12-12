#!/bin/bash
# Polls a PR until there is something to decide, or until it goes quiet.
# Run by pr-watch as the Monitor tool's command.
#
# Usage: watch-loop.sh <pr-number> <owner> <repo> <state-file> <details-file> [quiet-seconds] [max-seconds]
#
# Emits exactly one line and exits:
#   NEW: <n> item(s) -- see <details-file>   something to decide; full detail written there
#   SETTLED: ...                             checks finished and no feedback for quiet-seconds
#   TIMEOUT: ...                             checks still running at max-seconds
#   ERROR: ...                               the PR couldn't be read 5 polls in a row
#
# The quiet window (default 600s) runs from when this script starts, so
# each relaunch after a push gives reviewers a fresh window to respond.
# Reviewer bots often take several minutes to post, which is why an empty
# first poll is not "done".
#
# No `set -e`: a transient gh failure (rate limit, network) is retried on
# the next poll rather than ending the watch.

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
USAGE="usage: watch-loop.sh <pr-number> <owner> <repo> <state-file> <details-file> [quiet-seconds] [max-seconds]"
PR_NUM="${1:?$USAGE}"
OWNER="${2:?$USAGE}"
REPO="${3:?$USAGE}"
STATE_FILE="${4:?$USAGE}"
DETAILS_FILE="${5:?$USAGE}"
QUIET="${6:-600}"
MAX="${7:-1500}"

start=$(date +%s)
failures=0
while true; do
  elapsed=$(( $(date +%s) - start ))

  result=$("$SCRIPT_DIR/find-open-issues.sh" "$PR_NUM" "$OWNER" "$REPO" "$STATE_FILE" 2>/dev/null)
  if [[ $? -ne 0 ]] || ! echo "$result" | jq -e 'has("open_thread_count")' >/dev/null 2>&1; then
    failures=$((failures + 1))
    if [[ "$failures" -ge 5 ]]; then
      echo "ERROR: couldn't read PR #$PR_NUM for 5 polls in a row"
      exit 0
    fi
    sleep 30
    continue
  fi
  failures=0

  total=$(echo "$result" | jq '.open_thread_count + .new_comment_count + .blocking_count')
  if [[ "$total" -gt 0 ]]; then
    echo "$result" > "$DETAILS_FILE"
    echo "NEW: $total item(s) -- see $DETAILS_FILE"
    exit 0
  fi

  pending=$(echo "$result" | jq '[.checks[] | select(.result as $r | ["QUEUED","IN_PROGRESS","PENDING","WAITING","REQUESTED","EXPECTED", null] | index($r))] | length')
  if [[ "$pending" -eq 0 && "$elapsed" -ge "$QUIET" ]]; then
    echo "$result" > "$DETAILS_FILE"
    echo "SETTLED: checks finished and no new feedback for $((QUIET / 60)) min -- see $DETAILS_FILE"
    exit 0
  fi
  if [[ "$elapsed" -ge "$MAX" ]]; then
    echo "$result" > "$DETAILS_FILE"
    echo "TIMEOUT: $pending check(s) still running after $((MAX / 60)) min -- see $DETAILS_FILE"
    exit 0
  fi

  sleep 30
done
