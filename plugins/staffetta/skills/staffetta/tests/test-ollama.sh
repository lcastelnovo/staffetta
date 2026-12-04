#!/usr/bin/env bash
# Test of ollama_call.py against fake-ollama.py: text, log in the proxy's format, continuation after
# done_reason length, network error, measurement line with measure-local.py.
set -u
. "$(dirname "$0")/bench.sh"
TMP="$(mktemp -d)"; BENCHES="${BENCHES:-} $TMP"
FAKES=""; trap 'kill $FAKES 2>/dev/null; rm -rf $BENCHES' EXIT

free_port() { python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])'; }
start_fake() {  # start_fake <case>: port in P (not in a subshell: FAKES must stay here)
  local p; p="$(free_port)"
  FAKE_CASE="$1" python3 -I "$TESTS/fake-ollama.py" "$p" >/dev/null 2>&1 &
  FAKES="$FAKES $!"
  for _ in $(seq 1 50); do curl -s -m 1 -o /dev/null "http://127.0.0.1:$p/api/version" && break; sleep 0.1; done
  P="$p"
}
call() {  # call <port> <log>: prints the text, exit 3 on CallFailed
  python3 -I - "$SK/scripts" "$1" "$2" <<'PY'
import sys
sys.path.insert(0, sys.argv[1])
import ollama_call as oc
try:
    r = oc.call(f"http://127.0.0.1:{sys.argv[2]}", "m", [{"role": "user", "content": "hi\nKEY: section-1"}], sys.argv[3])
except oc.CallFailed:
    sys.exit(3)
print(r["text"])
print(r["done_reason"], r["prompt_eval_count"], r["eval_count"])
PY
}

start_fake good
OUT="$(call "$P" "$TMP/r1.proxy.jsonl")"
check "good: text" grep -q 'Text written for section-1.' <<< "$OUT"
check "good: one record" [ "$(wc -l < "$TMP/r1.proxy.jsonl" | tr -d ' ')" = 1 ]
check "good: record in the proxy's format" python3 -c '
import json,sys; d=json.loads(open(sys.argv[1]).readline())
sys.exit(0 if d["path"]=="/v1/messages" and d["first_byte_s"]==1.0 and d["total_s"]==2.0 else 1)' "$TMP/r1.proxy.jsonl"

start_fake long
OUT="$(call "$P" "$TMP/r2.proxy.jsonl")"
check "long: text joined" grep -q '^part1 part2$' <<< "$OUT"
check "long: two records" [ "$(wc -l < "$TMP/r2.proxy.jsonl" | tr -d ' ')" = 2 ]
check "long: tokens summed" grep -q '^stop 2000 200$' <<< "$OUT"

call "$(free_port)" "$TMP/r3.proxy.jsonl" >/dev/null 2>&1
check "closed port: CallFailed" [ $? = 3 ]

python3 -I -c 'import sys; sys.path.insert(0, sys.argv[1]); import ollama_call as oc; oc.write_result(sys.argv[2], 3.0, 1000, 100)' "$SK/scripts" "$TMP/r1"
M="$(python3 -I "$SK/scripts/measure-local.py" "$TMP/r1")"
check "measure: expected line" grep -q '^duration 3 s, 1 requests, read 1000 tokens (input 1000 + cache 0), written 100 tokens, prefill 1.0 s, generation 1.0 s, other 1.0 s' <<< "$M"

end_test test-ollama
