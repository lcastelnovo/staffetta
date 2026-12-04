#!/usr/bin/env bash
# Test of the stall detection in sentinel.py: fake stream-json logs, a `sleep` in place of the model.
# Thresholds from measured replays: launches that finished had at most 6 actions outside the repo,
# 9 failed test runs in a row and 20 test runs; launches that timed out had 93 and 104 actions outside,
# 14 failed in a row and 51 runs.
set -u
. "$(dirname "$0")/bench.sh"
T="$(mktemp -d)"; BENCHES="$T"; trap 'rm -rf $BENCHES' EXIT
WT="$T/repo"; mkdir -p "$WT"
use() {  # use <id> <tool> <input json>
  printf '{"type":"assistant","message":{"content":[{"type":"tool_use","id":"%s","name":"%s","input":%s}]}}\n' "$1" "$2" "$3"
}
result() {  # result <id> <error true|false> <text>
  printf '{"type":"user","message":{"content":[{"type":"tool_result","tool_use_id":"%s","is_error":%s,"content":"%s"}]}}\n' "$1" "$2" "$3"
}
sentinel() {  # sentinel <log>: signal in $T/signal, exit 0 if the process was stopped
  rm -f "$T/signal"; sleep 60 & local p=$!
  SENTINEL_FOLDER="$WT" timeout 20 python3 -I "$SK/scripts/sentinel.py" "$1" "$p" "$T/signal" 8
  if kill -0 "$p" 2>/dev/null; then kill "$p"; return 1; fi
}
# 1. outside the repo: 25 Reads in a gem's sources
L="$T/outside.jsonl"; : > "$L"
for i in $(seq 1 25); do use "f$i" Read "{\"file_path\":\"/home/x/.asdf/gems/ams/lib/a$i.rb\"}" >> "$L"; result "f$i" false ok >> "$L"; done
check "outside: process stopped" sentinel "$L"
check "outside: stall signal" grep -q '^stall: 25 actions outside the repo' "$T/signal"
# 2. 12 failed test runs in a row
L="$T/failed.jsonl"; : > "$L"
for i in $(seq 1 12); do use "t$i" Bash '{"command":"flutter test test/a_test.dart"}' >> "$L"; result "t$i" true '00:08 +3 -1: Some tests failed.' >> "$L"; done
check "failed: process stopped" sentinel "$L"
check "failed: signal" grep -q '^stall: 12 failed test runs in a row' "$T/signal"
# 3. a green run resets the count: 9 failed, 1 green, 9 failed → no stop
L="$T/reset.jsonl"; : > "$L"
for i in $(seq 1 19); do
  use "a$i" Bash '{"command":"bundle exec rspec spec/a_spec.rb"}' >> "$L"
  if [ "$i" = 10 ]; then result "a$i" false '5 examples, 0 failures' >> "$L"; else result "a$i" true '5 examples, 2 failures' >> "$L"; fi
done
rm -f "$T/signal"; sleep 8 & P=$!
SENTINEL_FOLDER="$WT" python3 -I "$SK/scripts/sentinel.py" "$L" "$P" "$T/signal" 8
check "reset: no signal" [ ! -e "$T/signal" ]
# 4. 35 test runs in total, green and red in turn
L="$T/many.jsonl"; : > "$L"
for i in $(seq 1 35); do use "n$i" Bash '{"command":"cd mobile-app && flutter test"}' >> "$L"
  if [ $((i % 2)) = 0 ]; then result "n$i" false 'All tests passed!' >> "$L"; else result "n$i" true 'Some tests failed.' >> "$L"; fi; done
check "many: process stopped" sentinel "$L"
check "many: signal" grep -q '^stall: 35 test runs' "$T/signal"
# 5. repo files and few tests: no stop
L="$T/good.jsonl"; : > "$L"
for i in $(seq 1 30); do use "b$i" Read "{\"file_path\":\"$WT/api/a$i.rb\"}" >> "$L"; result "b$i" false ok >> "$L"; done
rm -f "$T/signal"; sleep 8 & P=$!
SENTINEL_FOLDER="$WT" python3 -I "$SK/scripts/sentinel.py" "$L" "$P" "$T/signal" 8
check "good: no signal" [ ! -e "$T/signal" ]
end_test test-stall
