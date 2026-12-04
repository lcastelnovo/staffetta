#!/usr/bin/env bash
# A complete local round of a task, to run IN THE BACKGROUND: context check, local model on the host
# (implement-local.sh), then close-task.sh. The end notification carries only the exit code, and that
# is all the coordinator needs for the next step.
#
# Usage: run-local.sh <N> -m "<commit message>" [-f <findings>]
#   -f  fix round: the previous work is in the worktree, the model fixes the points in the file
# Permissions and gem folders: the commands of task-N-checks.sh, PERMISSIONS and GEM_DIRS of
# plan.env, plus the task's ones in task-N-launch.env (written by the preparer).
# Full output in task-N-run.txt; the model's report in task-N-report.md.
#
# Exit: 0 DONE, checked and committed: pass task-N-review-prompt.md to the Agent tool
#       1 checks failed: findings in task-N-findings.md (fix loop)
#       2 usage error, context missing or incomplete, local model not configured
#       3 to look at (stray files, suspicious deletions): read task-N-run.txt
#       4 the model declared itself BLOCKED or UNKNOWN: failed attempt, findings ready
#       5 INTERRUPTED (timed out or stall stopped by the sentinel): straight to Claude, no second local round
#       6 local host unreachable: the task goes to Claude
set -uo pipefail
. "$(dirname "$0")/common.sh"
load_plan
N="${1:?usage: run-local.sh N -m message [-f findings]}"; shift
MSG=""; FINDINGS_IN=""
while getopts "m:f:" o; do case "$o" in m) MSG="$OPTARG" ;; f) FINDINGS_IN="$OPTARG" ;; *) exit 2 ;; esac; done
[ -n "$MSG" ] || { echo "needs -m" >&2; exit 2; }
OUT="$WS/task-$N-run.txt"
exec > >(tee "$OUT") 2>&1

CONTEXT="$WS/task-$N-context.md"
if [ ! -s "$CONTEXT" ] || [ "$(grep -c '^## ' "$CONTEXT")" -lt 9 ]; then
  echo "Task $N: context missing or with fewer than 9 sections: $CONTEXT"; exit 2
fi
local_permissions "$N"
echo "Model permissions: ${PERM:-none}"

ARGS=(-C "$WT" -b "$WS/task-$N-brief.md" -c "$CONTEXT" -r "$WS/task-$N-report.md" -t "${STAFFETTA_LOCAL_MINUTES:-30}")
[ -n "$PERM" ] && ARGS+=(-p "$PERM")
[ -n "$ADD" ] && ARGS+=(-a "$ADD")
if [ -n "$FINDINGS_IN" ]; then
  # a copy: close-task rewrites task-N-findings.md, and the model must read this round's
  cp "$FINDINGS_IN" "$WS/task-$N-findings-round.md"; ARGS+=(-f "$WS/task-$N-findings-round.md")
fi
ROUND="$(state_get "$N" ROUND)"
# STAFFETTA_IMPLEMENT: only to test this script without a host.
LAUNCH="$(bash "${STAFFETTA_IMPLEMENT:-$SCRIPTS/implement-local.sh}" "${ARGS[@]}")"; RC=$?
echo "$LAUNCH"
STATUS_LINE="$(printf '%s\n' "$LAUNCH" | grep -m1 '^Declared status:' || true)"
if [ "$RC" -eq 3 ] && [ -z "$STATUS_LINE" ]; then
  ledger "Task $N: local host unreachable at launch (round ${ROUND:-0}), the task goes to Claude"; exit 6
fi
[ "$RC" -eq 2 ] && [ -z "$STATUS_LINE" ] && { echo "implement-local.sh: usage or configuration error (exit 2)"; exit 2; }
[ -n "$STATUS_LINE" ] || { echo "implement-local.sh exited with $RC without a status line"; exit 2; }
LINE="${STATUS_LINE#Declared status: }"
ledger "Task $N: local launch (round ${ROUND:-0}): ${LINE%% | report: *}"
[ -f "$WS/task-$N-report.md.jsonl" ] && \
  ledger "Local measure task $N implementation (round ${ROUND:-0}): $(python3 -I "$SCRIPTS/measure-local.py" "$WS/task-$N-report.md")"

case "$STATUS_LINE" in
  *INTERRUPTED*)
    bash "$SCRIPTS/close-task.sh" "$N" -n >/dev/null || true
    echo "Task $N: launch INTERRUPTED (timed out or stall): goes to Claude"; exit 5 ;;
  *"Declared status: DONE "*|*"Declared status: DONE_WITH_CONCERNS "*) ;;
  *)
    bash "$SCRIPTS/close-task.sh" "$N" -n
    if [ ! -s "$WS/task-$N-findings.md" ] || ! grep -q "round ${ROUND:-0}" "$WS/task-$N-findings.md"; then
      printf '# Failed attempt (task %s)\n\nThe model did not finish: %s\nReport: %s\n' \
        "$N" "${STATUS_LINE#Declared status: }" "$WS/task-$N-report.md" > "$WS/task-$N-findings.md"
    elif printf '%s' "$STATUS_LINE" | grep -q STOPPED; then
      printf '\nThe launch was stopped: %s\n' "${STATUS_LINE#Declared status: }" >> "$WS/task-$N-findings.md"
    fi
    echo "Task $N: the model did not finish (${STATUS_LINE#Declared status: })"; exit 4 ;;
esac

bash "$SCRIPTS/close-task.sh" "$N" -m "$MSG"
