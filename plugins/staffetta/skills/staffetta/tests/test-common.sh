#!/usr/bin/env bash
# Test of common.sh: config precedence (environment > plan.env > config file), STAFFETTA_LOCAL and
# STAFFETTA_PREPARER. No local host, no Claude.
set -u
. "$(dirname "$0")/bench.sh"

# show <VAR>: the variable's value after load_plan, run from the bench repo.
show() {
  (cd "$STAFFETTA_WT" && bash -c '. "$1/scripts/common.sh"; load_plan; eval "echo \"\${$2:-}\""' _ "$SK" "$1")
}
local_on() {
  (cd "$STAFFETTA_WT" && bash -c '. "$1/scripts/common.sh"; load_plan; local_enabled' _ "$SK")
}

make_bench
check "(a) default preparer: claude" [ "$(show STAFFETTA_PREPARER)" = claude ]
echo 'STAFFETTA_PREPARER=local' >> "$WS_TEST/plan.env"
check "(b) plan.env sets local" [ "$(show STAFFETTA_PREPARER)" = local ]
check "(c) the environment beats plan.env" [ "$(STAFFETTA_PREPARER=claude show STAFFETTA_PREPARER)" = claude ]

make_bench
echo 'STAFFETTA_MODEL=x' > "$STAFFETTA_CONFIG"
check "(d0) config file alone" [ "$(sed -i '' '/STAFFETTA_MODEL/d' "$WS_TEST/plan.env"; show STAFFETTA_MODEL)" = x ]
echo 'STAFFETTA_MODEL=y' >> "$WS_TEST/plan.env"
check "(d) plan.env beats the config file" [ "$(show STAFFETTA_MODEL)" = y ]
check "(d2) the environment beats both" [ "$(STAFFETTA_MODEL=z show STAFFETTA_MODEL)" = z ]

make_bench
printf 'PERMISSIONS=""\n' > "$WS_TEST/plan.env"
rm -f "$STAFFETTA_CONFIG"
check "(e) no config file: load_plan works" [ "$(show STAFFETTA_PREPARER)" = claude ]
check "(e) no config file: local is off" ! local_on
echo 'STAFFETTA_LOCAL=on' > "$STAFFETTA_CONFIG"
check "(e2) config file turns local on" local_on

make_bench
printf 'STAFFETTA_LOCAL=off\nSTAFFETTA_PREPARER=pipeline\n' > "$WS_TEST/plan.env"
check "(f) local off: preparer forced to claude" [ "$(show STAFFETTA_PREPARER)" = claude ]
show STAFFETTA_PREPARER >/dev/null
check "(f) ledger line, written once" [ "$(grep -c 'preparer pipeline ignored: local model off' "$WS_TEST/progress.md")" = 1 ]

# run-local.sh with the fake launcher: permissions equal to the ones pinned in tests/expected, measure line.
make_bench
printf 'cd api && bundle exec rspec spec/a_spec.rb\nbundle exec rubocop\n' > "$WS_TEST/task-1-checks.sh"
: > "$STAFFETTA_WT/api/Gemfile"
fake_context "$WS_TEST/task-1-context.md" 9
printf '\n## 9 Verifications\n\n`flutter test test/a_test.dart`\n' >> "$WS_TEST/task-1-context.md"
(cd "$STAFFETTA_WT" && STAFFETTA_IMPLEMENT="$TESTS/fake-implement.sh" bash "$SK/scripts/run-local.sh" 1 -m test >/dev/null 2>&1)
PERM="$(grep -m1 '^Model permissions:' "$WS_TEST/task-1-run.txt")"
ARGS="$(sed "s#$BENCH#BENCH#g" "$WS_TEST/task-1-report.md.args")"
if [ "${FIX_PERMISSIONS:-0}" = 1 ]; then
  mkdir -p "$TESTS/expected"; printf '%s\n' "$PERM" > "$TESTS/expected/permissions.txt"; printf '%s\n' "$ARGS" > "$TESTS/expected/arguments.txt"
fi
check "permissions as pinned" [ "$PERM" = "$(cat "$TESTS/expected/permissions.txt")" ]
check "launch arguments (-p, -a) as pinned" [ "$ARGS" = "$(cat "$TESTS/expected/arguments.txt")" ]
check "measure line of the implementation" grep -q '^Local measure task 1 implementation (round 0): duration 60 s' "$WS_TEST/progress.md"
# db:migrate with RAILS_ENV=test in front: the prefixed variant too.
printf 'cd api && bundle exec rails db:migrate\n' > "$WS_TEST/task-2-checks.sh"
P2="$(cd "$STAFFETTA_WT" && bash -c '. "$1/scripts/common.sh"; load_plan; perm_from_checks 2 /dev/null' _ "$SK")"
check "db:migrate also with RAILS_ENV=test" [ "$P2" = "bundle exec rails db:migrate:*,RAILS_ENV=test bundle exec rails db:migrate:*" ]

end_test test-common
