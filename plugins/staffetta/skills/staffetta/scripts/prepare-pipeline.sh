#!/usr/bin/env bash
# Pipeline preparation of a local task (STAFFETTA_PREPARER=pipeline): instead of prepare-local.sh's
# Claude Code session, a script builds the package (context-pack.py) and makes about ten direct calls
# to Ollama (prepare-pipeline.py). Same output files, same exits and same ledger lines as
# prepare-local.sh; launched by task-cycle.sh.
#
# Usage: prepare-pipeline.sh <N>
# Variables: STAFFETTA_OLLAMA_URL and STAFFETTA_MODEL (required), STAFFETTA_CONTEXT, STAFFETTA_OUTPUT,
# STAFFETTA_PREPARER_MINUTES (40).
#
# Exit: 0 ready, 2 incomplete or not configured, 5 timed out, 6 local host unreachable, 7 exception proposed.
set -uo pipefail
. "$(dirname "$0")/common.sh"
load_plan
. "$SCRIPTS/host.sh"
N="${1:?usage: prepare-pipeline.sh N}"
REPORT="$WS/task-$N-preparation.md"
leave() { echo "pipeline preparation: $2"; exit "$1"; }

[ -n "${STAFFETTA_MODEL:-}" ] || leave 2 "STAFFETTA_MODEL is not set"
URL="$(ollama_url 2>/dev/null)" || leave 2 "STAFFETTA_OLLAMA_URL is not set"
ollama_answers || leave 6 "local host unreachable"
rm -f "$WS/task-$N-context.md" "$WS/task-$N-commit.txt" "$WS/task-$N-launch.env" "$WS/claude-p/task-$N-preparer.txt"
BEFORE="$WS/task-$N-prep-before.txt"
git -C "$WT" status --porcelain --untracked-files=all > "$BEFORE"

SECONDS_CAP="$(awk -v m="${STAFFETTA_PREPARER_MINUTES:-40}" 'BEGIN { s = int(m * 60); print (s < 1 ? 1 : s) }')"
PY_OUT="$(WS="$WS" WT="$WT" STAFFETTA_OLLAMA_URL="$URL" \
  timeout "$SECONDS_CAP" python3 -I "$SCRIPTS/prepare-pipeline.py" "$N" 2>&1)"; RC=$?
printf '%s\n' "$PY_OUT" | sed '$d'

restore_repo "$N" "$BEFORE"
[ -f "$REPORT.proxy.jsonl" ] && \
  ledger "Local measure task $N preparation: $(python3 -I "$SCRIPTS/measure-local.py" "$REPORT")"
if [ "$RC" -eq 124 ]; then
  rm -f "$WS/task-$N-context.md"
  leave 5 "launch timed out (${STAFFETTA_PREPARER_MINUTES:-40} minutes)"
fi
LAST="$(printf '%s\n' "$PY_OUT" | tail -1)"
case "$RC" in
  0|2|6|7) echo "$LAST"; exit "$RC" ;;
  *) leave 2 "pipeline error (exit $RC): $(printf '%s' "$LAST" | cut -c1-150)" ;;
esac
