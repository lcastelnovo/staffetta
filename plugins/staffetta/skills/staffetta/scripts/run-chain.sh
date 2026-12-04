#!/usr/bin/env bash
# Runs the tasks of the plan's queue one after the other with task-cycle.sh, to run IN THE BACKGROUND.
# Stops at the first task that does not end with exit 0 and returns its exit: the coordinator
# resolves it (table in SKILL.md), then relaunches run-chain.sh, which skips the tasks already
# complete (`Task N: complete` line in the ledger). The coordinator gets one event per stop, not one
# per task.
#
# Queue: <workspace>/queue.txt, one line per task in the plan's order (written by the preflight):
#   1L
#   1|1: soft-delete methods of an auth gem to discover
#   2
#   4|local
# `N` goes to the local model (or to Claude if the local model is off or the host is not free),
# `N|<k>: <reason>` to Claude for exception k, `N|local` to the local model without redoing the
# preparer (after an exit 7 decided by the coordinator); `N|review` or `N|review|<k>: <reason>`
# restarts from the review (after an exit 3 resolved with a commit).
# Empty lines and lines starting with # are skipped.
#
# Every task-cycle.sh runs detached from the chain (its own session): if the coordinator's Bash
# times out, the running task goes on; the relaunched chain finds it (cycle-running) and waits.
#
# Usage: run-chain.sh
# Exit: 0 queue done (all tasks complete); otherwise the exit of task-cycle.sh of the stopped task.
# The last output line (also in chain.txt in the workspace) says where it stopped.
set -uo pipefail
. "$(dirname "$0")/common.sh"
load_plan
QUEUE="$WS/queue.txt"
[ -s "$QUEUE" ] || { echo "missing $QUEUE (one line per task: N or N|k: reason)"; exit 2; }
exec > >(tee -a "$WS/chain.txt") 2>&1
echo "=== run-chain.sh — $(now)"

wait_cycle() {  # wait_cycle <task> <pid> → the cycle's exit (from task-N.exit)
  while kill -0 "$2" 2>/dev/null; do sleep 10; done
  local rc; rc="$(cat "$WS/task-$1.exit" 2>/dev/null || echo 2)"
  echo "$(tail -1 "$WS/task-$1-cycle.txt" 2>/dev/null)"
  return "$rc"
}

stop() {  # stop <task> <exit>
  echo "Chain stopped at task $1 (exit $2): $(tail -1 "$WS/task-$1-cycle.txt" 2>/dev/null)"
  exit "$2"
}

# A cycle still running from a previous chain: wait for it.
if [ -s "$WS/cycle-running" ]; then
  read -r T PID < "$WS/cycle-running"
  if kill -0 "$PID" 2>/dev/null; then
    echo "Task $T still running (pid $PID): waiting for it."
    wait_cycle "$T" "$PID"; RC=$?
    [ "$RC" -eq 0 ] || stop "$T" "$RC"
  fi
fi

# The queue is read in full before the loop: close-task.sh updates it (queue_review) while the chain runs.
LINES=()
while IFS= read -r LINE || [ -n "$LINE" ]; do LINES+=("$LINE"); done < "$QUEUE"
DONE=0
for LINE in ${LINES[@]+"${LINES[@]}"}; do
  case "$LINE" in ''|'#'*) continue ;; esac
  T="$(printf '%s' "${LINE%%|*}" | tr -d '[:space:]')"
  ARG=(); REST=""; [ "$LINE" != "${LINE#*|}" ] && REST="${LINE#*|}"
  case "$REST" in
    '') ;; local) ARG=(-s) ;;
    review) ARG=(-r) ;; review\|*) ARG=(-r -e "${REST#review|}") ;;
    *) ARG=(-e "$REST") ;;
  esac
  if grep -qE "^Task $T: complete " "$LEDGER"; then continue; fi
  rm -f "$WS/task-$T.exit"
  python3 -I -c 'import os, sys; os.setsid(); os.execvp(sys.argv[1], sys.argv[1:])' \
    bash "$SCRIPTS/task-cycle.sh" "$T" ${ARG[@]+"${ARG[@]}"} > /dev/null 2>&1 < /dev/null &
  PID=$!
  wait_cycle "$T" "$PID"; RC=$?
  [ "$RC" -eq 0 ] || stop "$T" "$RC"
  DONE=$((DONE + 1))
done
echo "Queue done: $DONE tasks completed in this chain."
