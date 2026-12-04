#!/usr/bin/env bash
# Test of host.sh: host_status, host_wake and ollama_url with a fake Ollama and fake commands.
set -u
. "$(dirname "$0")/bench.sh"

# run <code>: runs the code after load_plan and host.sh, from the bench repo.
run() {
  (cd "$STAFFETTA_WT" && bash -c '. "$1/scripts/common.sh"; load_plan; . "$1/scripts/host.sh"; eval "$2"' _ "$SK" "$1")
}

make_bench
# A fake curl that leaves a marker: with local off nobody may call it.
mkdir -p "$BENCH/bin"; printf '#!/bin/sh\ntouch "%s/curl-called"\nexit 7\n' "$BENCH" > "$BENCH/bin/curl"; chmod +x "$BENCH/bin/curl"
printf 'STAFFETTA_LOCAL=off\n' > "$WS_TEST/plan.env"
check "off: status off" [ "$(PATH="$BENCH/bin:$PATH" run host_status)" = off ]
check "off: no network call" [ ! -e "$BENCH/curl-called" ]

make_bench
start_fake_ollama
printf 'STAFFETTA_LOCAL=on\nSTAFFETTA_MODEL=fake\nSTAFFETTA_OLLAMA_URL=%s\n' "$FAKE_URL" > "$WS_TEST/plan.env"
check "on, URL up: free" [ "$(run host_status)" = free ]
check "on, URL up: exit 0" run host_status
check "ollama_url prints the URL" [ "$(run ollama_url)" = "$FAKE_URL" ]
printf 'STAFFETTA_LOCAL=on\nSTAFFETTA_MODEL=fake\nSTAFFETTA_OLLAMA_URL=http://127.0.0.1:9\n' > "$WS_TEST/plan.env"
check "on, URL down: off" [ "$(run host_status)" = off ]
check "on, URL down: exit 1" ! run host_status
check "status command: busy" [ "$(STAFFETTA_HOST_STATUS_CMD='echo busy' run host_status)" = busy ]
check "status command: busy + HOST_ALWAYS is free" [ "$(STAFFETTA_HOST_ALWAYS=1 STAFFETTA_HOST_STATUS_CMD='echo busy' run host_status)" = free ]
check "status command garbage: off" [ "$(STAFFETTA_HOST_STATUS_CMD='echo banana' run host_status)" = off ]
check "wake without command: exit 1" ! run host_wake
START=$(date +%s)
wake_false() { STAFFETTA_HOST_WAKE_CMD=false run host_wake; }
check "wake with a failing command: exit 1" ! wake_false
check "wake with a failing command: no polling" [ $(( $(date +%s) - START )) -lt 5 ]

# Wake command that starts the fake Ollama on a fixed port.
P="$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')"
printf 'STAFFETTA_LOCAL=on\nSTAFFETTA_MODEL=fake\nSTAFFETTA_OLLAMA_URL=http://127.0.0.1:%s\nSTAFFETTA_WAKE_SECONDS=20\n' "$P" > "$WS_TEST/plan.env"
W="touch $BENCH/woken; (python3 -I $TESTS/fake-ollama.py $P >/dev/null 2>&1 &)"
check "wake with command: exit 0" env STAFFETTA_HOST_WAKE_CMD="$W" bash -c "$(declare -f run); SK='$SK'; STAFFETTA_WT='$STAFFETTA_WT'; run host_wake"
check "wake with command: command ran" [ -e "$BENCH/woken" ]
pkill -f "fake-ollama.py $P" 2>/dev/null

make_bench
printf 'STAFFETTA_LOCAL=on\nSTAFFETTA_MODEL=fake\n' > "$WS_TEST/plan.env"
check "ollama_url without URL: exit 2" [ "$(run 'ollama_url >/dev/null 2>&1; echo $?')" = 2 ]
check "ollama_url without URL: message" run 'ollama_url 2>&1 | grep -q "STAFFETTA_OLLAMA_URL is not set"'

end_test test-host
