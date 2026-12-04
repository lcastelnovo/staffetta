#!/usr/bin/env bash
# Closes an implementation round of a task (local or Claude), instead of the coordinator's manual
# commands: checks, git status, diff --numstat, commit, review package, review prompt, ledger lines.
# The coordinator reads no build output and no diff: it reads the exit code and at most five lines.
#
# Usage: close-task.sh <N> -m "<commit message>" [-x] [-n]
#   -x  accept stray files and suspicious deletions (after the coordinator has looked at them)
#   -n  checks only: no commit and no review (attempt already failed, the findings are needed)
# Checks: <workspace>/task-N-checks.sh (written by the preflight, corrected by the preparer): one
# command per line, each run from the worktree's root with the variables of plan.env exported.
#
# Exit: 0 checked and committed, review prompt ready (task-N-review-prompt.md)
#       1 checks failed: findings in task-N-findings.md, no commit
#       2 usage error or missing files
#       3 to look at: files stray from the task or suspicious deletions, no commit
#       4 no change in the worktree
set -euo pipefail
. "$(dirname "$0")/common.sh"
load_plan
N="${1:?usage: close-task.sh N -m message [-x] [-n]}"; shift
MSG=""; ACCEPT=0; CHECKS_ONLY=0
while getopts "m:xn" o; do
  case "$o" in m) MSG="$OPTARG" ;; x) ACCEPT=1 ;; n) CHECKS_ONLY=1 ;; *) exit 2 ;; esac
done
[ -f "$(state_file "$N")" ] || { echo "Task $N not open (open-task.sh)" >&2; exit 2; }
[ "$CHECKS_ONLY" = 1 ] || [ -n "$MSG" ] || { echo "needs -m \"commit message\"" >&2; exit 2; }
CHECKS="$WS/task-$N-checks.sh"
[ -s "$CHECKS" ] || { echo "missing $CHECKS: write it (or have it written) before closing" >&2; exit 2; }
ROUND="$(state_get "$N" ROUND)"; ROUND="${ROUND:-0}"
FINDINGS="$WS/task-$N-findings.md"
CHECKS_OUT="$WS/task-$N-checks-output.txt"

# 1. Checks, with the output in a file.
set +e
# One line, one command, each in a subshell from the worktree's root: a `cd api` does not carry
# over to the next line. They all run; the exit is the first one other than 0.
RC=0
: > "$CHECKS_OUT"
while IFS= read -r CMD || [ -n "$CMD" ]; do
  case "$CMD" in ''|'#'*) continue ;; esac
  echo "\$ $CMD" >> "$CHECKS_OUT"
  (cd "$WT" && bash -c "$CMD") >> "$CHECKS_OUT" 2>&1 < /dev/null
  R=$?; echo "(exit $R)" >> "$CHECKS_OUT"
  [ "$R" -ne 0 ] && [ "$RC" -eq 0 ] && RC=$R
done < "$CHECKS"
set -e
# db:migrate noise in schema.rb (check constraint casts rewritten by a different Postgres): back to
# how it was at the plan's head. Otherwise every round of checks puts it back and the fix loop runs out.
CLEANED="$(python3 -I "$SCRIPTS/clean-schema.py" "$WT" "$(plan_head)" 2>/dev/null || true)"
[ -n "$CLEANED" ] && ledger "Task $N: schema.rb noise removed after the checks: $(printf '%s' "$CLEANED" | paste -sd';' -)"
SUMMARY="$(grep -aE '[0-9]+ examples?,|[0-9]+ (tests? )?passed|[0-9]+ failed|offenses|[0-9]+ errors?|All tests|Some tests failed|No issues found|issues? found' "$CHECKS_OUT" \
  | tail -3 | cut -c1-120 | paste -sd';' - | sed 's/;/; /g' || true)"
[ -n "$SUMMARY" ] || SUMMARY="$(grep -avE '^[[:space:]]*$|^\$ |^\(exit [0-9]+\)$' "$CHECKS_OUT" | tail -1 | cut -c1-120 || true)"
SUMMARY="${SUMMARY:-exit $RC, no output}"

if [ "$RC" -ne 0 ]; then
  {
    echo "# Checks failed (task $N, round $ROUND)"
    echo
    echo "Commands: $CHECKS, exit $RC. Full output in $CHECKS_OUT."
    echo "Below only the failed commands, without the gems' backtrace lines (first 80 and last 40 lines of each)."
    echo
    # The last lines of a test run are often only backtrace: the findings would not say which
    # example fails or why.
    awk '
      function dump(   k, from) {
        if (cmd == "" || rc == 0) return
        print "## " cmd " (exit " rc ")"; print ""; print "```"
        for (k = 1; k <= n && k <= 80; k++) print line[k]
        if (n > 120) print "[... " n - 120 " lines omitted ...]"
        from = (n > 120) ? n - 39 : 81
        for (k = from; k <= n; k++) print line[k]
        print "```"; print ""
      }
      /^\$ / { cmd = substr($0, 3); n = 0; rc = 0; next }
      /^\(exit [0-9]+\)$/ { rc = substr($0, 7) + 0; dump(); cmd = ""; next }
      /^[ \t]*# \// || /\/gems\// { next }
      { line[++n] = $0 }
    ' "$CHECKS_OUT"
  } > "$FINDINGS"
  ledger "Task $N: checks failed (round $ROUND, exit $RC): $SUMMARY; findings in task-$N-findings.md"
  echo "Task $N: checks FAILED (exit $RC) — $SUMMARY"
  echo "Findings: $FINDINGS"
  exit 1
fi
if [ "$CHECKS_ONLY" = 1 ]; then
  echo "Task $N: checks ok — $SUMMARY (checks only, no commit)"
  exit 0
fi

# 2. What changed against the plan's head, new files included (the workspace is ignored by git).
# A temporary index: it also works in repos without commits, where the working tree accumulates
# the previous tasks.
INDEX="$(mktemp "${TMPDIR:-/tmp}/close-index.XXXXXX")"
trap 'rm -f "$INDEX"' EXIT
HEAD_P="$(plan_head)"
GIT_INDEX_FILE="$INDEX" git -C "$WT" read-tree "$HEAD_P"
GIT_INDEX_FILE="$INDEX" git -C "$WT" add -A .
CHANGED=()
while IFS= read -r p; do CHANGED+=("$p"); done < <(GIT_INDEX_FILE="$INDEX" git -C "$WT" diff --cached --name-only "$HEAD_P")
NUMSTAT="$(GIT_INDEX_FILE="$INDEX" git -C "$WT" diff --cached --numstat "$HEAD_P")"
STAT="$(GIT_INDEX_FILE="$INDEX" git -C "$WT" diff --cached --shortstat "$HEAD_P" | sed 's/^ *//')"
if [ "${#CHANGED[@]}" -eq 0 ]; then
  ledger "Task $N: no change in the worktree (round $ROUND)"
  echo "Task $N: no change in the worktree"; exit 4
fi

# Stray files: path and name not mentioned by brief, context, report or findings (debug files,
# copies, experiments left by the model). Suspicious deletions: at least 20 lines removed and more
# than twice the lines added (no build notices an emptied CLAUDE.md).
TEXTS=()
for f in "$WS/task-$N-brief.md" "$WS/task-$N-context.md" "$WS/task-$N-report.md" "$FINDINGS"; do
  [ -f "$f" ] && TEXTS+=("$f")
done
STRAY=()
# A lockfile follows its manifest (Gemfile.lock with Gemfile, pubspec.lock with pubspec.yaml...): it
# is not stray if the manifest in the same folder changed or is mentioned.
manifest() {
  case "$(basename "$1")" in
    Gemfile.lock) echo Gemfile ;; pubspec.lock) echo pubspec.yaml ;;
    package-lock.json|yarn.lock|pnpm-lock.yaml) echo package.json ;;
    Cargo.lock) echo Cargo.toml ;; poetry.lock|uv.lock) echo pyproject.toml ;; *) echo "" ;;
  esac
}
for p in "${CHANGED[@]}"; do
  m="$(manifest "$p")"
  if [ -n "$m" ]; then
    mp="$(dirname "$p")/$m"; mp="${mp#./}"
    printf '%s\n' "${CHANGED[@]}" | grep -qxF -- "$mp" && continue
    grep -qF -- "$m" "${TEXTS[@]}" 2>/dev/null && continue
  fi
  grep -qF -- "$(basename "$p")" "${TEXTS[@]}" 2>/dev/null || STRAY+=("$p")
done
SUSPICIOUS=()
while IFS=$'\t' read -r added removed p; do
  [ "$added" = "-" ] && continue
  if [ "$removed" -ge 20 ] && [ "$removed" -gt $((2 * added)) ]; then SUSPICIOUS+=("$p (+$added −$removed)"); fi
done <<< "$NUMSTAT"
if [ "$ACCEPT" = 0 ] && { [ "${#STRAY[@]}" -gt 0 ] || [ "${#SUSPICIOUS[@]}" -gt 0 ]; }; then
  ledger "Task $N: to look at before the commit (round $ROUND): stray ${STRAY[*]:-none}; deletions ${SUSPICIOUS[*]:-none}"
  echo "Task $N: checks ok — $SUMMARY — but NO COMMIT:"
  [ "${#STRAY[@]}" -gt 0 ] && echo "Stray (not mentioned by brief, context or report): ${STRAY[*]}"
  [ "${#SUSPICIOUS[@]}" -gt 0 ] && echo "Suspicious deletions: ${SUSPICIOUS[*]}"
  echo "Remove what is not needed and run again, or run again with -x if it belongs to the task."
  exit 3
fi

# 3. Commit (or snapshot in repos that forbid commits).
if [ "${NO_COMMIT:-0}" = 1 ]; then
  NEW="$(bash "$SCRIPTS/snapshot.sh" "$WT" "$HEAD_P" "$MSG")"
  printf '%s\n' "$NEW" > "$WS/head"
else
  git -C "$WT" add -A -- "${CHANGED[@]}"
  git -C "$WT" commit -q -m "$MSG"
  NEW="$(git -C "$WT" rev-parse HEAD)"
fi
ROUND=$((ROUND + 1))
state_set "$N" ROUND "$ROUND"; state_set "$N" HEAD "$NEW"
queue_review "$N"   # after a commit, a relaunched chain restarts from the review, not from scratch

# 4. Review package from the point the previous review already saw (or from BASE) and review prompt.
FROM="$(state_get "$N" REVIEWED)"; FROM="${FROM:-$(state_get "$N" BASE)}"
PACKAGE="$(bash "$SDD/scripts/review-package" -C "$WT" "$PLAN" "$FROM" "$NEW" | sed -n 's/^wrote \(.*\): .*/\1/p')"
state_set "$N" PACKAGE "$PACKAGE"
PROMPT="$(python3 -I "$SCRIPTS/make-prompt.py" review "$N")"

LIST="$(printf '%s, ' "${CHANGED[@]}" | sed 's/, $//' | cut -c1-160)"
ledger "Task $N: round $ROUND checked ($SUMMARY), commit $(short "$NEW") \"$MSG\" — $STAT"
echo "Task $N: checks ok — $SUMMARY"
echo "Files (${#CHANGED[@]}): $LIST — $STAT"
echo "Commit: $(short "$NEW") $MSG"
echo "Prompt (review): $PROMPT"
