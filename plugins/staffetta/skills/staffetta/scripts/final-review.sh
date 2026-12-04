#!/usr/bin/env bash
# Final review of the branch and closing of the plan, to run IN THE BACKGROUND when the queue is done
# and the Cannot verify items are decided. Opus review (claude -p, SDD's code-reviewer.md template);
# if it finds things to fix, a single fix wave (Claude implementer), checks and commit with
# close-task.sh final, re-review. Then close-plan.sh: Plan: line and measurement archive.
#
# Usage: final-review.sh
# Exit: 0 final review clean (with or without fix wave) and plan closed: read
#         cat <workspace>/claude-p/task-final-review-*.txt   (4 lines each)
#         and finish as SDD final-review.md says
#       2 usage error or missing file: last lines of final-output.txt
#       3 stray files or suspicious deletions in the fix wave: like exit 3 of close-task.sh
#       8 findings left after the fix wave (task-final-findings.md): decide with the user
#       9 a claude -p session failed: last line, redo the step with the Agent tool
# Variables: STAFFETTA_MODEL_FINAL_REVIEW (opus), STAFFETTA_MODEL_IMPLEMENTER (sonnet).
set -uo pipefail
. "$(dirname "$0")/common.sh"
load_plan
exec > >(tee -a "$WS/final-output.txt") 2>&1
echo "=== final-review.sh — $(now)"
FINDINGS="$WS/task-final-findings.md"
MODEL="${STAFFETTA_MODEL_FINAL_REVIEW:-opus}"

clean() { [ -s "$FINDINGS" ] && [ "$(tr -d '[:space:]`' < "$FINDINGS" | tr '[:upper:]' '[:lower:]')" = none ]; }
finish() {
  bash "$SCRIPTS/close-plan.sh" | tail -2
  echo "Final review clean ($1). Plan closed."; exit 0
}

P="$(python3 -I "$SCRIPTS/make-prompt.py" review final)" || { echo "make-prompt review final failed"; exit 2; }
claude_p task-final-review-1 "$MODEL" "$P" \
  || { echo "Final review failed: redo it with the Agent tool (Read $P and follow the instructions)."; exit 9; }
clean && finish "no findings"

ledger "Final review: $(field "$WS/claude-p/task-final-review-1.txt" "To fix" | cut -c1-180)"
P="$(python3 -I "$SCRIPTS/make-prompt.py" implementer final)"
claude_p task-final-implementer "${STAFFETTA_MODEL_IMPLEMENTER:-sonnet}" "$P" \
  || { echo "Fix wave failed: redo it with the Agent tool (Read $P and follow the instructions)."; exit 9; }
MSG="$(head -1 "$WS/task-final-commit.txt" 2>/dev/null | cut -c1-120)"
MSG="${MSG:-fix: final review findings}"
bash "$SCRIPTS/close-task.sh" final -m "$MSG" | tail -4; RC="${PIPESTATUS[0]}"
case "$RC" in
  0) ;;
  3) echo "Fix wave: stray files or suspicious deletions, no commit (output above)."; exit 3 ;;
  *) echo "Fix wave: checks failed or no change (exit $RC), findings in $FINDINGS."; exit 8 ;;
esac
P="$WS/task-final-review-prompt.md"   # re-review, written by close-task.sh
claude_p task-final-review-2 "$MODEL" "$P" \
  || { echo "Final re-review failed: redo it with the Agent tool (Read $P and follow the instructions)."; exit 9; }
clean && finish "after a fix wave"
ledger "Final review: findings left after the fix wave"
echo "Findings left after the fix wave: $FINDINGS"; exit 8
