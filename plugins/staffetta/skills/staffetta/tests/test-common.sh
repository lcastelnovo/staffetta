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

end_test test-common
