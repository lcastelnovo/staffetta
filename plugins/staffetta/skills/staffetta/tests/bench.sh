# Test bench for the skill, to source (`. bench.sh`) in the tests: a fake git repo with the
# workspace of a one-task plan, no local host and no Claude. Every test builds its own bench.
#   make_bench               repo in $BENCH/repo, workspace in $WS_TEST, STAFFETTA_WT exported
#   check <descr> <cmd…>     ok/FAIL depending on the command's exit
#   end_test <name>          exit 1 if there was a FAIL, else "OK <name>"
TESTS="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SK="$(cd "$TESTS/.." && pwd)"
FAILED=0

make_bench() {
  BENCH="$(mktemp -d)"; BENCH="$(cd "$BENCH" && pwd -P)"
  BENCHES="${BENCHES:-} $BENCH"; trap 'rm -rf $BENCHES' EXIT
  local r="$BENCH/repo"
  mkdir -p "$r/api" "$r/docs"
  git init -q "$r"; git -C "$r" config user.email test@example.invalid; git -C "$r" config user.name test
  printf '# test repo\n' > "$r/README.md"
  printf 'puts "hello"\n' > "$r/api/app.rb"
  printf '# Test plan\n\n### Task 1: add a line to api/app.rb\n\nAdd a line to `api/app.rb`.\n' > "$r/docs/plan.md"
  printf '.superpowers/\n' > "$r/.gitignore"
  git -C "$r" add -A; git -C "$r" commit -q -m "base"
  WS_TEST="$r/.superpowers/sdd/test"
  mkdir -p "$WS_TEST"
  printf '%s\n' "$WS_TEST" > "$r/.superpowers/sdd/staffetta-active"
  printf 'docs/plan.md\n' > "$WS_TEST/plan-path"
  printf 'PERMISSIONS=""\nGEM_DIRS=""\nNO_COMMIT=0\nSTAFFETTA_LOCAL=on\nSTAFFETTA_HOST_ALWAYS=1\nSTAFFETTA_OLLAMA_URL=http://127.0.0.1:9\nSTAFFETTA_MODEL=fake\n' > "$WS_TEST/plan.env"
  : > "$WS_TEST/progress.md"
  printf -- '- no new dependencies\n' > "$WS_TEST/constraints.md"
  : > "$WS_TEST/interfaces.md"
  printf '1\n' > "$WS_TEST/queue.txt"
  printf '# Task 1: add a line to api/app.rb\n\nAdd a line to `api/app.rb`; the file `api/new.rb` is not needed.\n' > "$WS_TEST/task-1-brief.md"
  printf 'true\n' > "$WS_TEST/task-1-checks.sh"
  export STAFFETTA_WT="$r"
  # The developer's own config never reaches the tests.
  export STAFFETTA_CONFIG="$BENCH/none.env"
  unset STAFFETTA_PREPARER STAFFETTA_LOCAL STAFFETTA_MODEL STAFFETTA_OLLAMA_URL STAFFETTA_HOST_ALWAYS \
    STAFFETTA_HOST_STATUS_CMD STAFFETTA_HOST_WAKE_CMD FAKE_CASE
}

check() {  # check <description> [!] <command…>
  local d="$1" neg=0; shift
  [ "$1" = "!" ] && { neg=1; shift; }
  local rc=0; "$@" >/dev/null || rc=1
  if [ "$rc" != "$neg" ]; then FAILED=$((FAILED + 1)); echo "FAIL $d"; else echo "ok $d"; fi
}

end_test() {
  if [ "$FAILED" -gt 0 ]; then echo "$FAILED FAIL in $1"; exit 1; fi
  echo "OK $1"
}

# A fake context with <n> `## ` sections.
fake_context() {  # fake_context <file> <n>
  local i; : > "$1"; for i in $(seq 1 "$2"); do printf '## Section %s\n\ntext\n\n' "$i" >> "$1"; done
}

# Starts fake-ollama.py on a free port, after make_bench; exports FAKE_URL and kills it on exit.
start_fake_ollama() {  # start_fake_ollama [case]
  local p; p="$(python3 -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1",0)); print(s.getsockname()[1])')"
  FAKE_CASE="${1:-good}" python3 -I "$TESTS/fake-ollama.py" "$p" >/dev/null 2>&1 &
  FAKES="${FAKES:-} $!"; trap 'kill $FAKES 2>/dev/null; rm -rf $BENCHES' EXIT   # make_bench rewrites the trap
  local i; for i in $(seq 1 50); do curl -s -m 1 -o /dev/null "http://127.0.0.1:$p/api/version" && break; sleep 0.1; done
  export FAKE_URL="http://127.0.0.1:$p"
}
