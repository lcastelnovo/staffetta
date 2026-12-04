#!/usr/bin/env bash
# Test of make-prompt.py local-preparer and of prepare-local.sh, with the fake launcher.
set -u
. "$(dirname "$0")/bench.sh"
export STAFFETTA_IMPLEMENT="$TESTS/fake-implement.sh"

prepare() {  # prepare <case>: runs prepare-local.sh 1, prints the exit
  (cd "$STAFFETTA_WT" && FAKE_CASE="$1" bash "$SK/scripts/prepare-local.sh" 1 > "$BENCH/out.txt" 2>&1); echo $?
}

# --- the prompt
make_bench
P="$(cd "$STAFFETTA_WT" && python3 -I "$SK/scripts/make-prompt.py" local-preparer 1)"
check "prompt written to task-1-local-preparer-prompt.md" [ "$P" = "$WS_TEST/task-1-local-preparer-prompt.md" ]
check "prompt with the brief's text" grep -q 'the file `api/new.rb` is not needed' "$P"
check "prompt: api/app.rb exists" grep -qx -- '- api/app.rb: exists' "$P"
check "prompt: api/new.rb does not exist" grep -qx -- '- api/new.rb: does not exist' "$P"
check "prompt with the git log" grep -q "$(git -C "$STAFFETTA_WT" rev-parse --short HEAD) base" "$P"
check "prompt with the constraints" grep -q 'no new dependencies' "$P"
check "prompt without placeholders" ! grep -q "{{" "$P"

# --- good
make_bench
check "good: exit 0" [ "$(prepare good)" = 0 ]
R="$WS_TEST/claude-p/task-1-preparer.txt"
check "good: 5 lines extracted" [ "$(wc -l < "$R" | tr -d ' ')" = 5 ]
check "good: Exceptions line normalized from bold" grep -qx 'Exceptions: none' "$R"
check "good: measure of the preparation" grep -q '^Local measure task 1 preparation: duration 60 s' "$WS_TEST/progress.md"
check "good: 40-minute cap" grep -qx 40 "$WS_TEST/task-1-preparation.md.args"
check "good: prompt passed with -P" grep -qx -- -P "$WS_TEST/task-1-preparation.md.args"
check "good: read permissions" grep -q 'git log:\*,git show:\*,grep:\*' "$WS_TEST/task-1-preparation.md.args"
check "good: nothing restored" ! grep -q restored "$WS_TEST/progress.md"

# --- cap from the environment
make_bench
(cd "$STAFFETTA_WT" && STAFFETTA_PREPARER_MINUTES=7 FAKE_CASE=good bash "$SK/scripts/prepare-local.sh" 1 >/dev/null 2>&1)
check "STAFFETTA_PREPARER_MINUTES" grep -qx 7 "$WS_TEST/task-1-preparation.md.args"

# --- incomplete
make_bench
check "incomplete: exit 2" [ "$(prepare incomplete)" = 2 ]
check "incomplete: reason on the last line" bash -c 'tail -1 "$1" | grep -q "^local preparation: "' _ "$BENCH/out.txt"

# --- dirty
make_bench
check "dirty: exit 0" [ "$(prepare dirty)" = 0 ]
check "dirty: README.md restored" git -C "$STAFFETTA_WT" diff --quiet -- README.md
check "dirty: api/tmp_spec.rb deleted" [ ! -e "$STAFFETTA_WT/api/tmp_spec.rb" ]
check "dirty: the workspace is not touched" [ -f "$WS_TEST/tmp-test.txt" ]
check "dirty: ledger line" grep -q 'Task 1: local preparation, restored 2 files' "$WS_TEST/progress.md"

# --- dirty, with a file already changed before
make_bench
printf 'my change\n' >> "$STAFFETTA_WT/api/app.rb"
check "dirty with an earlier change: exit 0" [ "$(prepare dirty)" = 0 ]
check "the earlier change stays" grep -q 'my change' "$STAFFETTA_WT/api/app.rb"

# --- exception, ko, timeout, off
make_bench; check "exception: exit 7" [ "$(prepare exception)" = 7 ]
check "exception: proposal in the reason" bash -c 'tail -1 "$1" | grep -q "1: new gem"' _ "$BENCH/out.txt"
make_bench; check "ko: exit 7" [ "$(prepare ko)" = 7 ]
make_bench; check "timeout: exit 5" [ "$(prepare timeout)" = 5 ]
make_bench; check "off: exit 6" [ "$(prepare off)" = 6 ]
check "off: reason on the last line" bash -c 'tail -1 "$1" | grep -q "^local preparation: local host unreachable"' _ "$BENCH/out.txt"
# --- launch ended with an error, with context and commit of an earlier attempt still there
make_bench
fake_context "$WS_TEST/task-1-context.md" 9; printf 'feat: old\n' > "$WS_TEST/task-1-commit.txt"
check "error with old files: exit 2" [ "$(prepare error)" = 2 ]
check "error: the old commit.txt is gone" [ ! -e "$WS_TEST/task-1-commit.txt" ]

# --- only the 9 headings, no content
make_bench
check "empty skeleton: exit 2" [ "$(prepare skeleton)" = 2 ]
check "empty skeleton: reason" bash -c 'tail -1 "$1" | grep -q "empty sections"' _ "$BENCH/out.txt"

# --- exception written as a list item or in bold before the colon
make_bench; check "exception in a list: exit 7" [ "$(prepare exception-list)" = 7 ]
make_bench; check "exception in bold: exit 7" [ "$(prepare exception-bold)" = 7 ]
check "exception in bold: reason" bash -c 'tail -1 "$1" | grep -q "exception 2: layout"' _ "$BENCH/out.txt"

# --- no find among the permissions (find -delete on files ignored by git cannot be restored)
make_bench; prepare good >/dev/null
check "no find:* among the permissions" ! grep -q "find:" "$WS_TEST/task-1-preparation.md.args"
# --- good context but no commit message: the script derives it from the brief's title
make_bench
check "no commit: exit 0" [ "$(prepare no-commit)" = 0 ]
check "no commit: message from the brief" grep -qx 'feat: add a line to api/app.rb' "$WS_TEST/task-1-commit.txt"
check "no commit: ledger line" grep -q 'Task 1: local preparation without a commit message' "$WS_TEST/progress.md"
end_test test-prepare-local
