#!/usr/bin/env bash
# Test of scripts/measure-local.py on fake logs (no host). Usage: bash tests/test-measure.sh
set -u
HERE="$(cd "$(dirname "$0")/.." && pwd)"; M="$HERE/scripts/measure-local.py"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
FAIL=0
expect() {  # expect <description> <got> <expected>
  if [ "$2" = "$3" ]; then echo "ok $1"; else echo "FAIL $1"; echo "  got:      $2"; echo "  expected: $3"; FAIL=1; fi
}
cat > "$T/r.md.jsonl" <<'J'
{"type":"assistant","message":{"content":[]}}
not json
{"type":"result","duration_ms":122093,"usage":{"input_tokens":18810,"cache_creation_input_tokens":0,"cache_read_input_tokens":354652,"output_tokens":4275}}
J
cat > "$T/r.md.proxy.jsonl" <<'J'
{"t": "08:14:58", "path": "/api/version", "first_byte_s": 0.04, "total_s": 0.04}
{"t": "08:14:58", "path": "/v1/messages?beta=true", "first_byte_s": 19.3, "total_s": 19.3}
{"t": "08:15:20", "path": "/v1/messages?beta=true", "first_byte_s": 10.0, "total_s": 40.0}
J
out="$(python3 -I "$M" "$T/r.md")"; rc=$?
expect "full case" "$out" "duration 122 s, 2 requests, read 373462 tokens (input 18810 + cache 354652), written 4275 tokens, prefill 29.3 s, generation 30.0 s, other 62.7 s, 142.5 tok/s output"
expect "full case exit" "$rc" 0

head -1 "$T/r.md.jsonl" > "$T/s.md.jsonl"; cp "$T/r.md.proxy.jsonl" "$T/s.md.proxy.jsonl"
out="$(python3 -I "$M" "$T/s.md")"; rc=$?
expect "no result: start" "${out%%, 2 requests*}, 2 requests" "duration ?, 2 requests"
expect "no result exit" "$rc" 0

cp "$T/r.md.jsonl" "$T/n.md.jsonl"
out="$(python3 -I "$M" "$T/n.md")"; rc=$?
expect "no proxy" "$out" "no measurement (missing $T/n.md.proxy.jsonl)"
expect "no proxy exit" "$rc" 0

[ "$FAIL" = 0 ] && echo "OK test-measure" || exit 1
