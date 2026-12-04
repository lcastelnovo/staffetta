#!/usr/bin/env bash
# Test of task-cycle.sh: fake launcher instead of the local host, fake claude (always fails) instead
# of Claude. The test checks who got the task.
set -u
. "$(dirname "$0")/bench.sh"
export STAFFETTA_IMPLEMENT="$TESTS/fake-implement.sh" PATH="$TESTS/fake-claude:$PATH"

cycle() {  # cycle [VAR=value…]: runs task-cycle.sh 1, prints the exit
  (cd "$STAFFETTA_WT" && env "$@" bash "$SK/scripts/task-cycle.sh" 1 > "$BENCH/out.txt" 2>&1); echo $?
}
last() { tail -1 "$BENCH/out.txt"; }
in_ledger() { grep -q -- "$1" "$WS_TEST/progress.md"; }

# (a) local task, Claude preparer (default): stops at the Claude preparer
make_bench
check "(a) claude preparer: exit 9" [ "$(cycle X=1)" = 9 ]
check "(a) claude preparer: stops at the Claude preparer" bash -c 'tail -1 "$1" | grep -q "preparer failed"' _ "$BENCH/out.txt"
check "(a) claude preparer: no local preparation" [ ! -e "$WS_TEST/task-1-preparation.md" ]
check "(a) ledger: local implementer" in_ledger "Task 1: local implementer fake"

end_test test-cycle
