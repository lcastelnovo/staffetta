#!/usr/bin/env bash
# Fake launcher in place of implement-local.sh (STAFFETTA_IMPLEMENT=...), for tests without a host.
# Takes the same options; writes <report>, <report>.jsonl, <report>.proxy.jsonl and
# <report>.args (the options received, one per line).
# With -P it is a preparation (prepare-local.sh): FAKE_CASE chooses what the "model" does:
#   good | incomplete | dirty | exception | ko | timeout | off | error (result with an error,
#   only the headings written) | skeleton (9 empty headings, outcome success) |
#   no-commit (good context, no task-N-commit.txt) |
#   exception-list (`- Exceptions: 1: ...`) | exception-bold (`**Exceptions**: 2: ...`)
# With -c it is an implementation: adds a line to api/app.rb and declares DONE.
set -u
. "$(dirname "$0")/bench.sh"
C=""; R=""; P=""
ARGS=("$@")
while getopts "C:b:c:r:m:t:p:f:ka:P:" o; do
  case "$o" in C) C="$OPTARG" ;; r) R="$OPTARG" ;; P) P="$OPTARG" ;; *) ;; esac
done
[ -n "$C" ] && [ -n "$R" ] || { echo "fake: needs -C and -r" >&2; exit 2; }
WS="$(dirname "$R")"
N="$(basename "$R" | sed -E 's/^task-(.+)-(preparation|report)\.md$/\1/')"
CASE="${FAKE_CASE:-good}"
[ -n "$P" ] || CASE=implementation
printf '%s\n' "${ARGS[@]}" > "$R.args"

case "$CASE" in
  off) exit 3 ;;
  timeout)
    printf '{"type":"assistant","message":{"content":[]}}\n' > "$R.jsonl"
    printf '{"path": "/v1/messages", "first_byte_s": 5.0, "total_s": 9.0}\n' > "$R.proxy.jsonl"
    printf "# Report\n\n## The model's report\n\n(no report)\n" > "$R"
    echo "Declared status: INTERRUPTED | INTERRUPTED (exit 124) | report: $R"; exit 0 ;;
esac

printf '{"type":"result","duration_ms":60000,"usage":{"input_tokens":1000,"cache_creation_input_tokens":0,"cache_read_input_tokens":9000,"output_tokens":500}}\n' > "$R.jsonl"
printf '{"path": "/v1/messages", "first_byte_s": 10.0, "total_s": 20.0}\n' > "$R.proxy.jsonl"

if [ "$CASE" = implementation ]; then
  printf '# fake\n' >> "$C/api/app.rb"
  printf "# Report\n\n## The model's report\n\nStatus: DONE\n" > "$R"
  echo "Declared status: DONE | success, 60 s | failed actions: 0 | compactions: 0 | report: $R"; exit 0
fi

EXC="none"; CHK="paths ok; verifications: baseline 1 tests green"; OUTCOME="success, 60 s, 20 turns"
EXC_LINE=""
case "$CASE" in
  incomplete) fake_context "$WS/task-$N-context.md" 5 ;;
  error|skeleton)
    : > "$WS/task-$N-context.md"
    for i in 1 2 3 4 5 6 7 8 9; do printf '## Section %s\n\n' "$i" >> "$WS/task-$N-context.md"; done ;;
  *) fake_context "$WS/task-$N-context.md" 9 ;;
esac
[ "$CASE" = error ] && OUTCOME="error_during_execution ERROR, 300 s, 12 turns"
printf 'true\n' > "$WS/task-$N-checks.sh"
[ "$CASE" = error ] || [ "$CASE" = no-commit ] || printf 'feat: test of task %s\n' "$N" > "$WS/task-$N-commit.txt"
case "$CASE" in
  exception) EXC="1: new gem" ;;
  ko) CHK="paths ok; verifications ko" ;;
  exception-list) EXC_LINE="- Exceptions: 1: new gem" ;;
  exception-bold) EXC_LINE="**Exceptions**: 2: layout described in words" ;;
  dirty)
    printf 'dirtied\n' >> "$C/README.md"
    printf 'temporary\n' > "$C/api/tmp_spec.rb"
    printf 'temporary\n' > "$WS/tmp-test.txt" ;;
esac
[ -n "$EXC_LINE" ] || EXC_LINE="**Exceptions:** $EXC"
cat > "$R" <<RP
# Local implementer report

- Launch outcome: $OUTCOME

## The model's report

I wrote the context.

Context: $WS/task-$N-context.md
Files: api/app.rb
$EXC_LINE
Checks: $CHK
Risks: none
RP
if [ "$CASE" = error ]; then echo "Declared status: UNKNOWN | $OUTCOME | report: $R"
else echo "Declared status: DONE | $OUTCOME | failed actions: 0 | compactions: 0 | report: $R"; fi
