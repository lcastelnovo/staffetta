#!/usr/bin/env bash
# Test of prepare-pipeline.sh (STAFFETTA_PREPARER=pipeline) with the bench and fake-ollama.py.
set -u
. "$(dirname "$0")/bench.sh"
FAKES=""; trap 'kill $FAKES 2>/dev/null; rm -rf $BENCHES' EXIT

free_port() { python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])'; }
start_fake() {  # start_fake <case>: exports STAFFETTA_OLLAMA_URL and FAKE_LOG
  local p; p="$(free_port)"
  trap 'kill $FAKES 2>/dev/null; rm -rf $BENCHES' EXIT   # make_bench rewrites the trap
  export FAKE_LOG="$BENCH/fake.log"; : > "$FAKE_LOG"
  FAKE_CASE="$1" python3 -I "$TESTS/fake-ollama.py" "$p" >/dev/null 2>&1 &
  FAKES="$FAKES $!"
  for _ in $(seq 1 50); do curl -s -m 1 -o /dev/null "http://127.0.0.1:$p/api/version" && break; sleep 0.1; done
  export STAFFETTA_OLLAMA_URL="http://127.0.0.1:$p"
}
run_pipeline() {  # run_pipeline [env assignments…]: prepare-pipeline.sh 1 in the bench; exit in RC
  (cd "$STAFFETTA_WT" && env "$@" bash "$SK/scripts/prepare-pipeline.sh" 1 > "$BENCH/out.txt" 2>&1); RC=$?
}
prepare() {  # prepare <case>: new bench, fake, prepare-pipeline.sh 1; exit in RC
  make_bench
  start_fake "$1"
  run_pipeline
}
C() { echo "$WS_TEST/task-1-context.md"; }
last() { tail -1 "$BENCH/out.txt"; }

# --- good
prepare good
check "good: exit 0" [ "$RC" = 0 ]
check "good: 9 headings" [ "$(grep -c '^## ' "$(C)")" = 9 ]
check "good: starts with ## 1." bash -c 'grep -m1 "^## " "$1" | grep -q "^## 1\."' _ "$(C)"
check "good: section 5 with the code" grep -q 'puts "hello"' "$(C)"
check "good: section 2 with the constraints verbatim" grep -q 'no new dependencies' "$(C)"
check "good: commit" [ "$(cat "$WS_TEST/task-1-commit.txt")" = "feat: line in app" ]
R="$WS_TEST/claude-p/task-1-preparer.txt"
check "good: 5 lines" [ "$(wc -l < "$R" | tr -d ' ')" = 5 ]
check "good: Exceptions none" grep -qx 'Exceptions: none' "$R"
check "good: measure in the ledger" grep -q '^Local measure task 1 preparation: duration' "$WS_TEST/progress.md"
check "good: last line ready" grep -q 'ready' <<< "$(last)"
check "good: no launch.env without rails" [ ! -e "$WS_TEST/task-1-launch.env" ]

# --- not configured: no model, no call to Ollama
make_bench; start_fake good
sed -i.bak '/^STAFFETTA_MODEL=/d' "$WS_TEST/plan.env"
run_pipeline
check "no model: exit 2" [ "$RC" = 2 ]
check "no model: reason" grep -q 'STAFFETTA_MODEL is not set' <<< "$(last)"
check "no model: no call" [ ! -s "$FAKE_LOG" ]

# --- host unreachable
make_bench
run_pipeline STAFFETTA_OLLAMA_URL=http://127.0.0.1:9
check "host off: exit 6" [ "$RC" = 6 ]
check "host off: reason" grep -q 'local host unreachable' <<< "$(last)"

# --- one empty section, then retried
prepare empty-section
check "empty-section: exit 0" [ "$RC" = 0 ]
check "empty-section: section-6 asked twice" [ "$(grep -cx section-6 "$FAKE_LOG")" = 2 ]

# --- a section always empty
prepare always-empty
check "always-empty: exit 2" [ "$RC" = 2 ]
check "always-empty: reason" grep -q 'context with 1 empty sections' <<< "$(last)"

# --- dirty choice of files
prepare dirty-choice
check "dirty-choice: exit 0" [ "$RC" = 0 ]
check "dirty-choice: section 5 from the candidates" grep -q 'api/app.rb' "$(C)"
check "dirty-choice: no /etc/passwd" ! grep -q "root:" "$(C)"

# --- exception proposed
prepare exception
check "exception: exit 7" [ "$RC" = 7 ]
check "exception: last line" grep -q "the model proposes exception 3: design not fixed by the plan" <<< "$(last)"

# --- Ollama going down after the choice
prepare ollama-down
check "ollama-down: exit 6" [ "$RC" = 6 ]
check "ollama-down: no context" [ ! -e "$(C)" ]

# --- brief without terms
make_bench; start_fake good
printf '# Task 1: something\n\nDo something.\n' > "$WS_TEST/task-1-brief.md"
run_pipeline
check "no terms: exit 0" [ "$RC" = 0 ]

# --- the checks dirty the repo
make_bench; start_fake good
printf 'echo dirty >> api/app.rb\n' > "$WS_TEST/task-1-checks.sh"
run_pipeline
check "dirty: exit 0" [ "$RC" = 0 ]
check "dirty: clean repo" [ -z "$(git -C "$STAFFETTA_WT" status --porcelain)" ]
check "dirty: restored line" grep -q 'Task 1: local preparation, restored 1 files: api/app.rb' "$WS_TEST/progress.md"

# --- timed out
make_bench; start_fake slow
run_pipeline STAFFETTA_PREPARER_MINUTES=0.05
check "timeout: exit 5" [ "$RC" = 5 ]

# --- rails: launch.env
make_bench; start_fake good
printf 'gem "rails"\n' > "$STAFFETTA_WT/Gemfile"; git -C "$STAFFETTA_WT" add Gemfile; git -C "$STAFFETTA_WT" commit -qm gemfile
run_pipeline
check "rails: launch.env with the ruby permissions" grep -q 'TASK_PERMISSIONS="ruby:\*,bundle exec ruby:\*,bundle show:\*"' "$WS_TEST/task-1-launch.env"

# --- bold fields: exception and commit read all the same
prepare bold
check "bold: exit 7" [ "$RC" = 7 ]
check "bold: commit without asterisks" [ "$(cat "$WS_TEST/task-1-commit.txt")" = "feat: line in app" ]
# --- exception with a dash
prepare dash
check "dash: exit 7" [ "$RC" = 7 ]
check "dash: last line" grep -q "the model proposes exception 2: layout described in words" <<< "$(last)"
# --- a file ignored by git chosen by the model: never in the excerpts
make_bench; start_fake secret-choice
printf 'secret.key\n' >> "$STAFFETTA_WT/.gitignore"; printf 'SECRET-KEY-123\n' > "$STAFFETTA_WT/secret.key"
git -C "$STAFFETTA_WT" add .gitignore; git -C "$STAFFETTA_WT" commit -qm ignore
run_pipeline
check "secret: exit 0" [ "$RC" = 0 ]
check "secret: no key in the context" ! grep -q SECRET-KEY "$(C)"
check "secret: api/app.rb in the excerpts" grep -q 'puts "hello"' "$(C)"
# --- a file too big does not drop the ones after it
make_bench; start_fake big-choice
python3 -c 'import sys; open(sys.argv[1],"w").write("x = \"" + "a" * 120000 + "\"\n")' "$STAFFETTA_WT/api/big.rb"
git -C "$STAFFETTA_WT" add api/big.rb; git -C "$STAFFETTA_WT" commit -qm big
run_pipeline
check "big: exit 0" [ "$RC" = 0 ]
check "big: api/app.rb in the excerpts" grep -q 'puts "hello"' "$(C)"

# --- section 4: new files cited also without (new), lines and dotted identifiers: no retry
prepare section4-new
check "section4-new: exit 0" [ "$RC" = 0 ]
check "section4-new: section-4 asked once" [ "$(grep -cx section-4 "$FAKE_LOG")" = 1 ]
# --- section 4: a much shorter retry does not replace the first version
prepare section4-short
check "section4-short: section-4 asked twice" [ "$(grep -cx section-4 "$FAKE_LOG")" = 2 ]
check "section4-short: the long version stays" grep -q 'a long and useful description' "$(C)"
# --- section 8 stopped for length: low cap, no continuation, cut line removed
make_bench; export FAKE_LOG_OPTS="$BENCH/opts.log"; start_fake eight-long
run_pipeline
check "eight-long: exit 0" [ "$RC" = 0 ]
check "eight-long: no continuation" [ "$(grep -c '^?' "$FAKE_LOG")" = 0 ]
check "eight-long: cap 2000 on section 8" grep -qx "section-8 2000" "$FAKE_LOG_OPTS"
check "eight-long: cap 1500 on section 3" bash -c '! grep "^section-3 " "$1" | grep -vqx "section-3 1500"' _ "$FAKE_LOG_OPTS"
check "eight-long: cut line removed" ! grep -q "value thr" "$(C)"
check "eight-long: whole lines kept" grep -q 'value two' "$(C)"
unset FAKE_LOG_OPTS
# --- section title repeated in the body and KEY: line removed
prepare titles
check "titles: no Files to touch in the body" [ "$(grep -c 'Files to touch' "$(C)")" = 1 ]
check "titles: no repeated ## 6." [ "$(grep -c '^## 6\.' "$(C)")" = 1 ]
check "titles: no KEY:" ! grep -q "^KEY:" "$(C)"

end_test test-pipeline
