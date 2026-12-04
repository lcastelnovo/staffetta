#!/usr/bin/env bash
# Closes a task in the ledger: SDD's `complete` line and the task's Claude token line.
# Usage: complete-task.sh <N> "<outcome>"     outcome: "review clean" | "<K> parked"
# Prints the token line. Can be chained with opening the next task:
#   bash <skill>/scripts/complete-task.sh 2 "review clean" && bash <skill>/scripts/open-task.sh 4
set -euo pipefail
. "$(dirname "$0")/common.sh"
load_plan
N="${1:?usage: complete-task.sh N outcome}"; OUTCOME="${2:?missing outcome}"
BASE="$(state_get "$N" BASE)"; START="$(state_get "$N" START)"
[ -n "$BASE" ] || { echo "Task $N not open" >&2; exit 2; }
HEAD_T="$(state_get "$N" HEAD)"; HEAD_T="${HEAD_T:-$(plan_head)}"
ledger "Task $N: complete (commits $(short "$BASE")..$(short "$HEAD_T"), $OUTCOME)"
TOKENS="$(cd "$PROJECT" && python3 -I "$SCRIPTS/count-tokens.py" --from "$START" --headless "$WS/claude-p" 2>&1 | head -1 || true)"
ledger "Task $N: $TOKENS"
echo "Task $N: complete ($OUTCOME) — $TOKENS"
