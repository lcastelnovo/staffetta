#!/usr/bin/env bash
# Prepares the execution of a plan with staffetta, from the worktree you work in.
# Usage: start-plan.sh <plan.md>
# - SDD workspace (sdd-workspace), staffetta-active pointer, ledger with `Plan start:`;
# - constraints.md: the plan's Global Constraints section, verbatim (if there is one);
# - plan.env: a template to fill in (if missing);
# - the preflight prompt (make-prompt.py preflight).
# If the ledger already exists nothing is rewritten: it prints the workspace and the last ledger
# lines (resuming after a compaction or in a new session).
set -euo pipefail
. "$(dirname "$0")/common.sh"
[ $# -eq 1 ] || { echo "usage: start-plan.sh <plan.md>" >&2; exit 2; }
PLAN_ARG="$1"
WS="$(bash "$SDD/scripts/sdd-workspace" -C "$WT" "$PLAN_ARG")"
mkdir -p "$(dirname "$POINTER")"
printf '%s\n' "$WS" > "$POINTER"
load_plan

if [ -f "$LEDGER" ]; then
  echo "Resuming: workspace $WS"
  echo "Last ledger lines:"
  tail -5 "$LEDGER" | sed 's/^/  /'
  exit 0
fi

{
  echo "# SDD ledger — plan: $(cat "$WS/plan-path")"
  echo "Plan start: $(now)"
  echo "Plan base: $(git -C "$WT" rev-parse HEAD)"
} > "$LEDGER"
git -C "$WT" rev-parse HEAD > "$WS/plan-base"
mkdir -p "$ARCHIVE_DIR"
ARCHIVE="$ARCHIVE_DIR/$(date -u +%Y-%m-%dT%H%M)-$(basename "$WT")-$(basename "$WS").md"
printf '%s\n' "$ARCHIVE" > "$WS/archive"
{ echo "# staffetta measurements: $(basename "$WT"), plan $(cat "$WS/plan-path")"
  echo "Worktree: $WT"
  echo "Workspace: $WS"
  echo "Session started from: $PWD"
  echo "Local model: $STAFFETTA_LOCAL${STAFFETTA_MODEL:+ ($STAFFETTA_MODEL)}, preparer: $STAFFETTA_PREPARER"
  echo; cat "$LEDGER"; } > "$ARCHIVE"
[ -n "${PREPARER_IGNORED:-}" ] && ledger "$PREPARER_IGNORED"

# Global Constraints verbatim: from the heading to the next heading of the same level or higher.
awk '
  /^#+[ \t]+Global Constraints/ { match($0, /^#+/); level = RLENGTH; inside = 1; next }
  inside && /^#+[ \t]/ { match($0, /^#+/); if (RLENGTH <= level) exit }
  inside { print }
' "$PLAN" > "$WS/constraints.md"
if [ -s "$WS/constraints.md" ]; then CONSTRAINTS="constraints.md from the plan ($(wc -l < "$WS/constraints.md" | tr -d ' ') lines)"
else rm -f "$WS/constraints.md"; CONSTRAINTS="no Global Constraints section: the preflight writes constraints.md"; fi

if [ ! -f "$WS/plan.env" ]; then
  cat > "$WS/plan.env" <<'ENV'
# The plan's environment for staffetta: read by the scripts (bash, `set -a`) and by the subagents.
# It overrides ~/.config/staffetta/config.env; the process environment overrides both.
# No secrets: only DB names, variables and permissions.
# Variables for the checks (exported), e.g. a separate test DB:
# DATABASE_URL=postgres://localhost/myproject_test
# Bash commands allowed to the local model for every task (-p of implement-local.sh):
PERMISSIONS=""
# Read-only folders for the local model (-a), comma-separated:
GEM_DIRS=""
# 1 if the repo forbids commits: the scripts snapshot the tasks with snapshot.sh.
NO_COMMIT=0
# Local model for this plan only (see SKILL.md, Configuration):
# STAFFETTA_LOCAL=on
# STAFFETTA_HOST_ALWAYS=1   (use the host even when its status command says busy)
ENV
fi

PROMPT="$(python3 -I "$SCRIPTS/make-prompt.py" preflight)"
echo "Workspace: $WS"
echo "Constraints: $CONSTRAINTS"
echo "Environment: $WS/plan.env (fill it in if the checks need variables, permissions or gems)"
echo "Local model: $STAFFETTA_LOCAL${STAFFETTA_MODEL:+ ($STAFFETTA_MODEL)}"
echo "Preflight prompt: $PROMPT"
echo "Measurement archive (outside the worktree): $ARCHIVE"
