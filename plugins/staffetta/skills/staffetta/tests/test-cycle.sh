#!/usr/bin/env bash
# Test of task-cycle.sh with each preparer (claude, local, pipeline): fake launcher instead of the local host, fake claude (always fails) instead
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

# (b) local, task with Figma: exception 2, Claude implementer
make_bench
printf '\nThe values come from the Figma frame 12:34.\n' >> "$WS_TEST/task-1-brief.md"
check "(b) Figma: exit 9" [ "$(cycle STAFFETTA_PREPARER=local)" = 9 ]
check "(b) Figma: to the Claude implementer" bash -c 'tail -1 "$1" | grep -q "Claude implementer failed"' _ "$BENCH/out.txt"
check "(b) Figma: exception 2 in the ledger" in_ledger "Task 1: exception 2 (Figma, the local model has no MCP), run with Claude"
check "(b) Figma: no local preparation" [ ! -e "$WS_TEST/task-1-preparation.md" ]

# (c) local, incomplete preparation: Claude implementer, no Claude preparer
make_bench
check "(c) incomplete: exit 9" [ "$(cycle STAFFETTA_PREPARER=local FAKE_CASE=incomplete)" = 9 ]
check "(c) incomplete: to the Claude implementer" bash -c 'tail -1 "$1" | grep -q "Claude implementer failed"' _ "$BENCH/out.txt"
check "(c) incomplete: reason in the ledger" in_ledger "Task 1: local preparation failed (local preparation: context missing"
check "(c) incomplete: KIND=claude" grep -qx KIND=claude "$WS_TEST/task-1.state"
check "(c) incomplete: no Claude preparer" [ ! -e "$WS_TEST/claude-p/task-1-preparer.json" ]

# (d) local, good preparation: local implementation, then the review (fake Claude) stops.
# Without the real close-task.sh all the way the exit can vary: what counts is that it is not 2 and
# that the two measure lines and the local launch are there.
make_bench
RC="$(cycle STAFFETTA_PREPARER=local FAKE_CASE=good)"
check "(d) good: exit other than 2 ($RC)" [ "$RC" != 2 ]
check "(d) good: measure of the preparation" in_ledger "Local measure task 1 preparation: duration"
check "(d) good: local launch" in_ledger "Task 1: local launch (round 0)"
check "(d) good: measure of the implementation" in_ledger "Local measure task 1 implementation (round 0): duration"
check "(d) good: no Claude preparer" [ ! -e "$WS_TEST/claude-p/task-1-preparer.json" ]

# (e) local, the model proposes an exception: Claude implementer, no exit 7
make_bench
check "(e) exception: exit 9" [ "$(cycle STAFFETTA_PREPARER=local FAKE_CASE=exception)" = 9 ]
check "(e) exception: proposal in the ledger" in_ledger "local preparation failed (local preparation: the model proposes exception 1: new gem)"
# (f) local, the model proposes exception 2: to Claude as an exception (design review)
make_bench
check "(f) exception 2: exit 9" [ "$(cycle STAFFETTA_PREPARER=local FAKE_CASE=exception-bold)" = 9 ]
check "(f) exception 2: exception line in the ledger" in_ledger "Task 1: exception 2 (layout described in words, proposed by the local preparer), run with Claude"

# (g) pipeline, good preparation (real prepare-pipeline.sh, fake Ollama): local implementation
make_bench; start_fake_ollama good
RC="$(cycle STAFFETTA_PREPARER=pipeline STAFFETTA_OLLAMA_URL="$FAKE_URL" FAKE_CASE=good)"
check "(g) pipeline: exit other than 2 ($RC)" [ "$RC" != 2 ]
check "(g) pipeline: measure of the preparation" in_ledger "Local measure task 1 preparation: duration"
check "(g) pipeline: local launch" in_ledger "Task 1: local launch (round 0)"
check "(g) pipeline: context with numbered sections" grep -q '^## 9. Verifications' "$WS_TEST/task-1-context.md"
# (h) pipeline, the model proposes exception 3: to Claude as an exception
make_bench; start_fake_ollama exception
check "(h) pipeline exception 3: exit 9" [ "$(cycle STAFFETTA_PREPARER=pipeline STAFFETTA_OLLAMA_URL="$FAKE_URL")" = 9 ]
check "(h) pipeline exception 3: ledger line" in_ledger "Task 1: exception 3 (design not fixed by the plan, proposed by the local preparer), run with Claude"

end_test test-cycle
