#!/usr/bin/env bash
# Test of the default configuration (STAFFETTA_LOCAL off): every task goes to Claude and no script
# contacts a host. And of a wake command that fails: it is not retried for the rest of the plan.
set -u
. "$(dirname "$0")/bench.sh"
export PATH="$TESTS/fake-claude:$PATH"

# "default off": nothing about the local model in plan.env, a fake curl that leaves a marker.
make_bench
printf 'PERMISSIONS=""\nGEM_DIRS=""\nNO_COMMIT=0\n' > "$WS_TEST/plan.env"
mkdir -p "$BENCH/bin"; printf '#!/bin/sh\ntouch "%s/curl-called"\nexit 7\n' "$BENCH" > "$BENCH/bin/curl"; chmod +x "$BENCH/bin/curl"
(cd "$STAFFETTA_WT" && PATH="$BENCH/bin:$PATH" bash "$SK/scripts/task-cycle.sh" 1 > "$BENCH/out.txt" 2>&1); RC=$?
check "default off: exit 9 (fake Claude)" [ "$RC" = 9 ]
check "default off: stops at the Claude implementer" bash -c 'tail -1 "$1" | grep -q "Claude implementer failed"' _ "$BENCH/out.txt"
check "default off: ledger says local model off" grep -q "Task 1: local model off, run with Claude" "$WS_TEST/progress.md"
check "default off: no host contacted" [ ! -e "$BENCH/curl-called" ]

# "wake fails once": local on, URL down, the wake command fails and counts its runs.
make_bench
printf 'STAFFETTA_LOCAL=on\nSTAFFETTA_MODEL=fake\nSTAFFETTA_OLLAMA_URL=http://127.0.0.1:9\n' > "$WS_TEST/plan.env"
printf '# Task 2: another line\n\nAnother line.\n' > "$WS_TEST/task-2-brief.md"
export STAFFETTA_HOST_WAKE_CMD="echo x >> $BENCH/wakes; false"
(cd "$STAFFETTA_WT" && bash "$SK/scripts/open-task.sh" 1 > "$BENCH/o1.txt" 2>&1)
check "wake fails: marker created" [ -e "$WS_TEST/host-wake-failed" ]
check "wake fails: task 1 to Claude" grep -q "Task 1: local host off, run with Claude" "$WS_TEST/progress.md"
(cd "$STAFFETTA_WT" && bash "$SK/scripts/open-task.sh" 2 > "$BENCH/o2.txt" 2>&1)
check "wake fails: not retried for task 2" [ "$(wc -l < "$BENCH/wakes" | tr -d ' ')" = 1 ]
check "wake fails: task 2 to Claude" grep -q "Task 2: local host off, run with Claude" "$WS_TEST/progress.md"
unset STAFFETTA_HOST_WAKE_CMD

# "wake hangs": the wake command never returns; it is cut at STAFFETTA_WAKE_SECONDS and not retried.
make_bench
printf 'STAFFETTA_LOCAL=on\nSTAFFETTA_MODEL=fake\nSTAFFETTA_OLLAMA_URL=http://127.0.0.1:9\nSTAFFETTA_WAKE_SECONDS=2\n' > "$WS_TEST/plan.env"
STARTED=$SECONDS
(cd "$STAFFETTA_WT" && STAFFETTA_HOST_WAKE_CMD="sleep 60" timeout 30 bash "$SK/scripts/open-task.sh" 1 > "$BENCH/o1.txt" 2>&1)
check "wake hangs: open-task ends within 15 s" [ $((SECONDS - STARTED)) -lt 15 ]
check "wake hangs: marker created" [ -e "$WS_TEST/host-wake-failed" ]
check "wake hangs: task 1 to Claude" grep -q "Task 1: local host off, run with Claude" "$WS_TEST/progress.md"

# "leftover preparer": STAFFETTA_PREPARER=pipeline in the config file, local off: a new plan still starts.
make_bench
echo 'STAFFETTA_PREPARER=pipeline' > "$STAFFETTA_CONFIG"
(cd "$STAFFETTA_WT" && bash "$SK/scripts/start-plan.sh" docs/plan.md > "$BENCH/start.txt" 2>&1)
NEW_WS="$(cat "$STAFFETTA_WT/.superpowers/sdd/staffetta-active")"
check "leftover preparer: not a resume" ! grep -q '^Resuming' "$BENCH/start.txt"
check "leftover preparer: Plan start in the ledger" grep -q '^Plan start: ' "$NEW_WS/progress.md"
check "leftover preparer: preflight prompt written" [ -s "$NEW_WS/preflight-prompt.md" ]
check "leftover preparer: ignored-preparer line in the ledger" grep -q 'preparer pipeline ignored' "$NEW_WS/progress.md"

end_test test-local-off
