#!/usr/bin/env bash
# Closes the plan from the measurements' point of view, BEFORE SDD deletes the workspace:
# - `Plan:` line (count-tokens.py from the plan's start) in the ledger and in the archive;
# - copy into the archive of the full ledger (with the rulings written by hand), minor.md and
#   preflight.md, so the numbers can be redone later.
# Usage: close-plan.sh      (from the plan's worktree, after the final review)
# Prints the Plan line and the archive's path.
set -euo pipefail
. "$(dirname "$0")/common.sh"
load_plan
START="$(sed -n 's/^Plan start: //p' "$LEDGER" | head -1)"
[ -n "$START" ] || { echo "missing 'Plan start:' in the ledger" >&2; exit 2; }
COUNT="$(cd "$PROJECT" && python3 -I "$SCRIPTS/count-tokens.py" --from "$START" --headless "$WS/claude-p" 2>&1 || true)"
LINE="$(printf '%s\n' "$COUNT" | head -1)"
ledger "Plan: $LINE"
ARCHIVE="$(cat "$WS/archive" 2>/dev/null || true)"
if [ -z "$ARCHIVE" ]; then
  mkdir -p "$ARCHIVE_DIR"; ARCHIVE="$ARCHIVE_DIR/$(date -u +%Y-%m-%dT%H%M)-$(basename "$WT")-$(basename "$WS").md"
fi
{
  echo; echo "## End-of-plan count ($(now))"; echo; echo '```'; printf '%s\n' "$COUNT"; echo '```'
  echo; echo "## Full ledger"; echo; cat "$LEDGER"
  for f in minor.md preflight.md interfaces.md; do
    [ -f "$WS/$f" ] && { echo; echo "## $f"; echo; cat "$WS/$f"; }
  done
} >> "$ARCHIVE"
echo "Plan: $LINE"
echo "Archive: $ARCHIVE (the workspace can be deleted now)"
