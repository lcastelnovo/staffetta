#!/usr/bin/env bash
# Test of queue_review (common.sh): after a commit of `close-task.sh N` the task's line in queue.txt becomes
# `N|review` (or `N|review|k: reason`), so a relaunched chain does not redo the task from scratch.
set -u
. "$(dirname "$0")/bench.sh"
. "$SK/scripts/common.sh"
WS="$(mktemp -d)"; BENCHES="$WS"; trap 'rm -rf $BENCHES' EXIT
LEDGER="$WS/progress.md"; : > "$LEDGER"
printf '1L\n1|1: gem to discover\n11L\n11\n12|local\n# 13\n2|review\n' > "$WS/queue.txt"
queue_review 11L; queue_review 1; queue_review 12; queue_review 2; queue_review 99
check "11L local → 11L|review" grep -qx '11L|review' "$WS/queue.txt"
check "11 stays 11" grep -qx '11' "$WS/queue.txt"
check "1 for Claude → 1|review|1: reason" grep -qx '1|review|1: gem to discover' "$WS/queue.txt"
check "12|local → 12|review" grep -qx '12|review' "$WS/queue.txt"
check "2|review unchanged" grep -qx '2|review' "$WS/queue.txt"
check "comment unchanged" grep -qx '# 13' "$WS/queue.txt"
check "1L unchanged" grep -qx '1L' "$WS/queue.txt"
check "7 lines" [ "$(wc -l < "$WS/queue.txt" | tr -d ' ')" = 7 ]
check "ledger line" grep -q '^Task 11L: queue set to 11L|review' "$LEDGER"
check "missing task: no line" ! grep -q "Task 99" "$LEDGER"
# A reader that already opened queue.txt must see whole lines: queue_review replaces the file (mv)
# instead of truncating it.
printf '1L\n1|1: gem to discover\n2\n3|local\n4\n' > "$WS/queue.txt"
READ=""
while IFS= read -r R || [ -n "$R" ]; do
  READ="$READ[$R]"
  [ "$R" = 1L ] && queue_review 1L
done < "$WS/queue.txt"
check "open reader: whole lines" [ "$READ" = '[1L][1|1: gem to discover][2][3|local][4]' ]
check "queue updated after the read" grep -qx '1L|review' "$WS/queue.txt"
end_test test-queue
