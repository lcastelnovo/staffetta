#!/usr/bin/env bash
# The plan's preflight as a `claude -p` session, to run IN THE BACKGROUND after start-plan.sh (and
# after writing plan.env). Instead of the Agent tool: the answer stays in a file instead of entering
# the coordinator's context with the harness frame, and the script checks that the preflight really
# wrote its files (checks of every task, queue, briefs of the split tasks).
#
# Usage: preflight.sh
# Exit: 0 preflight done: read the answer (15-20 lines) with
#         cat <workspace>/claude-p/preflight.txt
#       2 files are missing: list in the last lines of preflight-output.txt; redo the preflight
#       9 the claude -p session failed: last lines of preflight-output.txt
set -uo pipefail
. "$(dirname "$0")/common.sh"
load_plan
exec > >(tee -a "$WS/preflight-output.txt") 2>&1
echo "=== preflight.sh — $(now)"
P="$WS/preflight-prompt.md"
[ -s "$P" ] || { echo "missing $P: run start-plan.sh first"; exit 2; }

claude_p preflight "${STAFFETTA_MODEL_PREFLIGHT:-sonnet}" "$P" \
  || { echo "Preflight failed: redo it with the Agent tool, Read $P and follow the instructions."; exit 9; }

MISSING=()
for f in preflight.md queue.txt task-final-checks.sh; do [ -s "$WS/$f" ] || MISSING+=("$f"); done
if [ -s "$WS/queue.txt" ]; then
  while IFS= read -r LINE || [ -n "$LINE" ]; do
    case "$LINE" in ''|'#'*) continue ;; esac
    T="$(printf '%s' "${LINE%%|*}" | tr -d '[:space:]')"
    [ -s "$WS/task-$T-checks.sh" ] || MISSING+=("task-$T-checks.sh")
    case "$T" in *L) [ -s "$WS/task-$T-brief.md" ] || MISSING+=("task-$T-brief.md") ;; esac
  done < "$WS/queue.txt"
fi
if [ "${#MISSING[@]}" -gt 0 ]; then
  echo "Preflight incomplete, missing: ${MISSING[*]}"; exit 2
fi
echo "Preflight done: $(grep -cvE '^[[:space:]]*(#|$)' "$WS/queue.txt") tasks in queue.txt. Answer: $WS/claude-p/preflight.txt"
