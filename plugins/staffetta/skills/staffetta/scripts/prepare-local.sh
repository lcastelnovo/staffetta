#!/usr/bin/env bash
# Preparation of a task done by the local model (STAFFETTA_PREPARER=local): instead of the Claude
# preparer, a first session on the host writes task-N-context.md, task-N-checks.sh and
# task-N-commit.txt; then run-local.sh implements with an empty window. Launched by task-cycle.sh.
#
# Usage: prepare-local.sh <N>
# After the launch, the checks are done by the script, not by the model:
#   - the repo goes back to how it was: files that appeared or changed since before (outside
#     .superpowers/) are restored (git checkout) or deleted (untracked); ledger line;
#   - the context has at least 9 `## ` sections, all with some text, and the checks are not empty;
#     without a commit message the script derives it from the brief's title;
#   - the model's final 5 lines (Context, Files, Exceptions, Checks, Risks) go to
#     claude-p/task-N-preparer.txt, where task-cycle.sh reads Risks.
# Measurement line in the ledger (measure-local.py). The last stdout line says how it went.
#
# Exit: 0 ready for run-local.sh
#       2 incomplete preparation (context, checks or commit missing)
#       5 launch timed out (STAFFETTA_PREPARER_MINUTES, default 40)
#       6 local host unreachable
#       7 the model proposes an exception or has failed checks
# Every exit other than 0 sends the task to the Claude implementer (task-cycle.sh).
set -uo pipefail
. "$(dirname "$0")/common.sh"
load_plan
N="${1:?usage: prepare-local.sh N}"
REPORT="$WS/task-$N-preparation.md"
CONTEXT="$WS/task-$N-context.md"

leave() {  # leave <exit> <reason>
  echo "local preparation: $2"; exit "$1"
}

PROMPT="$(python3 -I "$SCRIPTS/make-prompt.py" local-preparer "$N")" || leave 2 "prompt not written"
# No files from a previous attempt: after the launch they must be this one's.
rm -f "$CONTEXT" "$WS/task-$N-commit.txt" "$WS/task-$N-launch.env" "$WS/claude-p/task-$N-preparer.txt"
BEFORE="$WS/task-$N-prep-before.txt"
git -C "$WT" status --porcelain --untracked-files=all > "$BEFORE"

local_permissions "$N"
# No find: with -delete or -exec it would also touch the files ignored by git (master.key, .env),
# which the cleanup below does not see. To look for files the model has Glob and Grep.
PERM="${PERM:+$PERM,}git log:*,git show:*,grep:*,cat:*,head:*,wc:*"
ARGS=(-C "$WT" -P "$PROMPT" -r "$REPORT" -t "${STAFFETTA_PREPARER_MINUTES:-40}" -p "$PERM")
[ -n "$ADD" ] && ARGS+=(-a "$ADD")
echo "Local preparer permissions: $PERM"
# STAFFETTA_IMPLEMENT: only to test this script without a host.
LAUNCH="$(bash "${STAFFETTA_IMPLEMENT:-$SCRIPTS/implement-local.sh}" "${ARGS[@]}")"; RC=$?
echo "$LAUNCH"
STATUS_LINE="$(printf '%s\n' "$LAUNCH" | grep -m1 '^Declared status:' || true)"

restore_repo "$N" "$BEFORE"
[ -f "$REPORT.jsonl" ] && \
  ledger "Local measure task $N preparation: $(python3 -I "$SCRIPTS/measure-local.py" "$REPORT")"

if [ "$RC" -eq 3 ] && [ -z "$STATUS_LINE" ]; then leave 6 "local host unreachable"; fi
[ -n "$STATUS_LINE" ] || leave 2 "the launch exited with $RC without a status line"
case "$STATUS_LINE" in *INTERRUPTED*) leave 5 "launch timed out (${STAFFETTA_PREPARER_MINUTES:-40} minutes)" ;; esac
case "$STATUS_LINE" in *STOPPED*) leave 2 "stopped by the sentinel (${STATUS_LINE#Declared status: })" ;; esac
# A launch that ended with an error (Ollama down, host off halfway) leaves half-written files.
OUTCOME="$(grep -m1 '^- Launch outcome: ' "$REPORT" 2>/dev/null | sed 's/^- Launch outcome: //')"
case "$OUTCOME" in success*ERROR*|'') leave 2 "launch did not end well (${OUTCOME:-no outcome})" ;; success*) ;;
  *) leave 2 "launch did not end well ($OUTCOME)" ;; esac

if [ ! -s "$CONTEXT" ] || [ "$(grep -c '^## ' "$CONTEXT")" -lt 9 ]; then
  leave 2 "context missing or with fewer than 9 sections"
fi
# The prompt asks to write the 9 headings first: only sections with some text count.
EMPTY="$(awk '/^## / { if (h && !c) v++; h = 1; c = 0; next } h && NF { c = 1 } END { if (h && !c) v++; print v + 0 }' "$CONTEXT")"
[ "$EMPTY" = 0 ] || leave 2 "context with $EMPTY empty sections"
[ -s "$WS/task-$N-checks.sh" ] || leave 2 "task-$N-checks.sh missing or empty"
# The commit message is the file the model forgets most often. It is not worth the work: derive it
# from the brief's title.
if [ ! -s "$WS/task-$N-commit.txt" ]; then
  TITLE="$(grep -m1 '^#' "$WS/task-$N-brief.md" | sed -E 's/^#+[[:space:]]*(Task[[:space:]]+[^:]+:[[:space:]]*)?//' | cut -c1-100)"
  [ -n "$TITLE" ] || leave 2 "task-$N-commit.txt missing and brief without a title"
  printf 'feat: %s\n' "$TITLE" > "$WS/task-$N-commit.txt"
  ledger "Task $N: local preparation without a commit message, derived from the brief: feat: $TITLE"
fi

# The 5 lines, from the model's report section (the last ones, if it repeats them).
mkdir -p "$WS/claude-p"; R="$WS/claude-p/task-$N-preparer.txt"
awk '/^## The model.s report/ { inside = 1; next } inside' "$REPORT" \
  | grep -E '^[-*` ]*(Context|Files|Exceptions|Checks|Risks)[*`]*:' \
  | sed -E 's/^[-*` ]*(Context|Files|Exceptions|Checks|Risks)[*`]*:[*`]*[[:space:]]*/\1: /' \
  | awk -F: '{ k = $1; last[k] = $0; if (!(k in seen)) { seen[k] = 1; order[++n] = k } }
             END { for (i = 1; i <= n; i++) print last[order[i]] }' > "$R"
EXC="$(field "$R" Exceptions)"; CHK="$(field "$R" Checks)"
is_empty "$EXC" || leave 7 "the model proposes exception $EXC"
if printf '%s' "$CHK" | grep -qiE '(^|[^[:alpha:]])ko([^[:alpha:]]|$)'; then leave 7 "checks with a ko: $CHK"; fi
leave 0 "ready"
