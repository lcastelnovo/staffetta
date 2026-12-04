#!/usr/bin/env bash
# Opens a task: brief, BASE, start, who implements, prompt of the first subagent, ledger lines.
# Usage: open-task.sh <N> [-e "<1|2|3>: <reason>"]
#   -e  the task goes to Claude for an exception (see SKILL.md); without it, the local model's
#       configuration and the host's status decide.
# The brief is extracted from the plan with SDD's task-brief, unless it already exists (the briefs
# of split tasks, like 1L, are written by the preflight).
# Prints two lines: who implements and the prompt to pass to the Agent tool. Exits 0.
set -euo pipefail
. "$(dirname "$0")/common.sh"
load_plan
. "$SCRIPTS/host.sh"
N="${1:?usage: open-task.sh N [-e k: reason]}"; shift
EXCEPTION=""
while getopts "e:" o; do case "$o" in e) EXCEPTION="$OPTARG" ;; *) exit 2 ;; esac; done

BRIEF="$WS/task-$N-brief.md"
[ -s "$BRIEF" ] || bash "$SDD/scripts/task-brief" -C "$WT" "$PLAN" "$N" "$BRIEF" >/dev/null

BASE="$(plan_head)"; START="$(now)"
# Reopened with the same base (e.g. open-task.sh and then task-cycle.sh, or a restarted cycle): keep
# the start, so the token line also counts the first attempt.
REOPENED=0
if [ "$(state_get "$N" BASE)" = "$BASE" ] && [ -n "$(state_get "$N" START)" ]; then
  START="$(state_get "$N" START)"; REOPENED=1
fi
rm -f "$(state_file "$N")"
state_set "$N" BASE "$BASE"; state_set "$N" START "$START"; state_set "$N" ROUND 0

MODEL="${STAFFETTA_MODEL:-?}"
if [ -n "$EXCEPTION" ]; then
  ROLE=implementer; LINE="Task $N: exception ${EXCEPTION%%:*} (${EXCEPTION#*: }), run with Claude"
elif ! local_enabled; then
  ROLE=implementer; LINE="Task $N: local model off, run with Claude"
elif [ "${STAFFETTA_HOST_ALWAYS:-0}" = 1 ]; then
  ROLE=preparer; LINE="Task $N: local implementer $MODEL (host used anyway, user's choice)"
else
  HOST="$(host_status || true)"
  if [ "$HOST" = off ] && [ ! -f "$WS/host-wake-failed" ]; then
    if host_wake; then HOST="$(host_status || true)"
    else touch "$WS/host-wake-failed"; fi   # do not retry for the rest of the plan
  fi
  case "$HOST" in
    free) ROLE=preparer; LINE="Task $N: local implementer $MODEL" ;;
    busy) ROLE=implementer; LINE="Task $N: local host busy, run with Claude" ;;
    *)    ROLE=implementer; LINE="Task $N: local host off, run with Claude" ;;
  esac
fi
state_set "$N" ROLE "$ROLE"
if [ "$REOPENED" = 1 ]; then ledger "Task $N: reopened (${LINE#Task $N: })"
else ledger "Task $N: BASE $(short "$BASE") start $START"; ledger "$LINE"; fi

PROMPT="$(python3 -I "$SCRIPTS/make-prompt.py" "$ROLE" "$N")"
if [ "$ROLE" = preparer ]; then echo "Task $N: local (host free), BASE $(short "$BASE")"
else echo "${LINE#Task $N: }, BASE $(short "$BASE")" | sed "s/^/Task $N: /"; fi
echo "Prompt ($ROLE): $PROMPT"
