#!/usr/bin/env bash
# The whole cycle of a task, to run IN THE BACKGROUND: opening, implementation, checks and commit,
# review, fix loop, completion. The coordinator gets a single event per task: the exit code. Each
# event costs the coordinator turns, and every turn re-reads its whole context.
#
# Who implements:
# - local model off (STAFFETTA_LOCAL, the default): a Claude implementer (claude -p) for every task.
# - local task (no -e) with the local model on: preparer (claude -p), then the local model. If the
#   host is not free, or the local model fails, the task goes to a Claude implementer.
# - Claude task (-e "<1|2|3>: <reason>", the skill's exceptions): Claude implementer.
# - with STAFFETTA_PREPARER=local (environment or plan.env) the preparer is the local model itself
#   (prepare-local.sh), in a session before the implementation: for the task Claude pays only review
#   and fix loop. A task whose brief mentions Figma goes to Claude as exception 2; if the local
#   preparation fails (incomplete, timed out, host off, exception or failed checks proposed by the
#   model) the task goes to the Claude implementer, without stopping (no exit 7).
# - with STAFFETTA_PREPARER=pipeline the local preparation is done by prepare-pipeline.sh (a package
#   built without a model and a few direct calls to Ollama), with the same outcomes as prepare-local.sh.
# Preparer, Claude implementers and reviews are `claude -p` sessions launched from here, not the
# coordinator's Agents. Fix loop: the first round of a local task goes to the local model (if the
# host is free and the launch did not time out), the others to Claude; at most $STAFFETTA_ROUNDS
# rounds (default 3), then it stops.
#
# Usage: task-cycle.sh <N> [-e "<k>: <reason>"] [-m "<commit message>"] [-s | -r]
#   -e  exception: the task goes to Claude (ledger line as with open-task.sh -e)
#   -m  commit message (default task-N-commit.txt, written by preparer or implementer)
#   -s  skip opening and preparer: after an exit 7 settled with a ruling, context already written
#   -r  restart from the review: after an exit 3 settled by the coordinator with close-task.sh (commit done)
# Full output in task-N-cycle.txt; the last line says what happened.
#
# Exit: 0 task complete (review clean, complete and token lines in the ledger): go to the next task
#       2 usage error or missing file: last lines of task-N-cycle.txt
#       3 to look at before the commit (stray files, suspicious deletions), as with run-local
#       7 the preparer proposes an exception or has failed checks: decide, then -s or -e (only with
#         the Claude preparer)
#       8 fix loop exhausted (STAFFETTA_ROUNDS rounds without a clean review): decide (SDD fix-loop.md)
#       9 a claude -p session failed, or the Claude implementer answered NEEDS_CONTEXT or BLOCKED:
#         last line
#      10 review clean, but with Cannot verify items to decide: then complete-task.sh N "<outcome>"
#         (only with CANNOT_VERIFY=stop in plan.env; by default the line goes to the ledger and the
#         task completes)
#
# Variables: STAFFETTA_MODEL_PREPARER, STAFFETTA_MODEL_IMPLEMENTER (sonnet), STAFFETTA_MODEL_REVIEW
# (sonnet; opus for Claude tasks with exception 2 or 3, as the skill asks for design choices:
# STAFFETTA_MODEL_REVIEW_DESIGN), STAFFETTA_CLAUDE_PERMISSIONS (auto), STAFFETTA_CLAUDE_MINUTES (30),
# STAFFETTA_ROUNDS (3), STAFFETTA_PREPARER (claude | local | pipeline), STAFFETTA_PREPARER_MINUTES
# (40, cap of the local preparation), STAFFETTA_LOCAL_MINUTES (30, cap of one local implementation launch).
set -uo pipefail
. "$(dirname "$0")/common.sh"
load_plan
. "$SCRIPTS/host.sh"
N="${1:?usage: task-cycle.sh N [-e k: reason] [-m message] [-s]}"; shift
MSG=""; SKIP=0; EXCEPTION=""; FROM_REVIEW=0
while getopts "e:m:sr" o; do
  case "$o" in e) EXCEPTION="$OPTARG" ;; m) MSG="$OPTARG" ;; s) SKIP=1 ;; r) SKIP=1; FROM_REVIEW=1 ;; *) exit 2 ;; esac
done
LOG="$WS/task-$N-cycle.txt"
exec > >(tee -a "$LOG") 2>&1
echo "=== task-cycle.sh $N ${EXCEPTION:+-e \"$EXCEPTION\"} $( [ "$SKIP" = 1 ] && echo -s) — $(now)"
FINDINGS="$WS/task-$N-findings.md"
MAX_ROUNDS="${STAFFETTA_ROUNDS:-3}"

# cycle-running: task and pid, for a run-chain.sh relaunched after a timed-out Bash; task-N.exit:
# the exit, because the chain is not the cycle's parent and cannot see it with wait.
printf '%s %s\n' "$N" "$$" > "$WS/cycle-running"; rm -f "$WS/task-$N.exit"
trap 'rc=$?; [ -s "$WS/task-$N.exit" ] || echo "$rc" > "$WS/task-$N.exit"; rm -f "$WS/cycle-running"' EXIT
end() {  # end <exit> <last line>
  echo "$2"; echo "$1" > "$WS/task-$N.exit"; exit "$1"
}

findings_empty() {
  [ -s "$FINDINGS" ] && [ "$(tr -d '[:space:]`' < "$FINDINGS" | tr '[:upper:]' '[:lower:]')" = none ]
}

host_free() {
  local_enabled || return 1
  [ "${STAFFETTA_HOST_ALWAYS:-0}" = 1 ] || [ "$(host_status 2>/dev/null || true)" = free ]
}

commit_msg() {
  [ -n "$MSG" ] || MSG="$(head -1 "$WS/task-$N-commit.txt" 2>/dev/null | cut -c1-120 || true)"
  [ -n "$MSG" ] || end 2 "Task $N: missing commit message (task-$N-commit.txt empty): run again with -m"
}

# One round of the local model: run-local.sh (host, checks, commit). Returns its exit.
local_round() {  # local_round [findings]
  commit_msg
  local args=("$N" -m "$MSG")
  [ -n "${1:-}" ] && args+=(-f "$1")
  bash "$SCRIPTS/run-local.sh" "${args[@]}" > /dev/null 2>&1
  local rc=$?
  tail -3 "$WS/task-$N-run.txt" | sed 's/^/  /'
  return "$rc"
}

# One round of a Claude implementer (claude -p), then close-task.sh. Returns the exit of close-task
# (0 committed, 1 checks failed, 3 to look at, 4 no change).
K_CLAUDE=0
claude_round() {  # claude_round [findings]
  local args=(implementer "$N") p r st
  [ -n "${1:-}" ] && args+=(--findings "$1")
  [ "$KIND" = local ] && args+=(--after-local)
  p="$(python3 -I "$SCRIPTS/make-prompt.py" "${args[@]}")"
  K_CLAUDE=$((K_CLAUDE + 1))
  claude_p "task-$N-implementer-$K_CLAUDE" "${STAFFETTA_MODEL_IMPLEMENTER:-sonnet}" "$p" \
    || end 9 "Task $N: Claude implementer failed; redo it with the Agent tool: Read $p and follow the instructions."
  r="$WS/claude-p/task-$N-implementer-$K_CLAUDE.txt"
  st="$(field "$r" Status)"
  case "$st" in
    *NEEDS_CONTEXT*|*BLOCKED*)
      ledger "Task $N: Claude implementer $st ($(field "$r" Concerns | cut -c1-150))"
      end 9 "Task $N: Claude implementer $st: answer in $r (SDD handling-reports.md)" ;;
  esac
  commit_msg
  bash "$SCRIPTS/close-task.sh" "$N" -m "$MSG" | tail -4 | sed 's/^/  /'
  return "${PIPESTATUS[0]}"
}

# One implementation or fix round. Who does it: the local model for round 0 of a local task and for
# the first fix round (if the host is free and it did not time out); Claude otherwise.
# Leaves the script with 3 (to look at); returns 0 if there is a checked commit.
ROUND_N=0; LOCAL_USED=0; TIMED_OUT=0; WHO=""
round() {  # round <reason> [findings]
  local reason="$1" findings="${2:-}" rc
  # A timed-out launch or an unreachable host leave no findings: the next round starts without.
  if [ -n "$findings" ] && { [ ! -s "$findings" ] || findings_empty; }; then findings=""; fi
  if [ "$KIND" = local ] && [ "$TIMED_OUT" = 0 ] && [ "$LOCAL_USED" -lt 2 ] && host_free; then
    WHO=local; LOCAL_USED=$((LOCAL_USED + 1))
  else
    WHO=Claude
  fi
  [ "$ROUND_N" -gt 0 ] && ledger "Fix loop task $N round $ROUND_N: $WHO ($reason)"
  if [ "$WHO" = local ]; then
    local_round "$findings"; rc=$?
    # Stopped by the sentinel (permission denied): another local round would repeat the same mistake.
    if [ "$rc" = 4 ] && tail -3 "$LEDGER" | grep -q "STOPPED by the sentinel"; then TIMED_OUT=1; fi
    case "$rc" in
      0) return 0 ;;
      3) end 3 "Task $N: to look at before the commit: last lines of task-$N-run.txt" ;;
      5) TIMED_OUT=1; return 5 ;;
      6) TIMED_OUT=1; return 6 ;;   # host unreachable: no more local rounds
      *) return "$rc" ;;
    esac
  else
    claude_round "$findings"; rc=$?
    [ "$rc" = 3 ] && end 3 "Task $N: to look at before the commit: output of close-task.sh in task-$N-cycle.txt"
    return "$rc"
  fi
}

# --- 1. opening and preparer ------------------------------------------------------------------
if [ "$SKIP" = 0 ]; then
  if [ -n "$EXCEPTION" ]; then OPEN="$(bash "$SCRIPTS/open-task.sh" "$N" -e "$EXCEPTION")"
  else OPEN="$(bash "$SCRIPTS/open-task.sh" "$N")"; fi || end 2 "Task $N: open-task.sh failed"
  echo "$OPEN"
fi
if [ "$(state_get "$N" ROLE)" = preparer ] && [ -z "$EXCEPTION" ]; then KIND=local; else KIND=claude; fi
state_set "$N" KIND "$KIND"

# The task goes to the Claude implementer: the first round goes to claude_round without --after-local.
to_claude() {  # to_claude <ledger line>
  KIND=claude; state_set "$N" KIND claude; state_set "$N" ROLE implementer
  ledger "$1"
}

if [ "$KIND" = local ] && [ "$SKIP" = 0 ] && { [ "$STAFFETTA_PREPARER" = local ] || [ "$STAFFETTA_PREPARER" = pipeline ]; }; then
  if grep -qi figma "$WS/task-$N-brief.md" 2>/dev/null; then
    EXCEPTION="2: Figma, the local model has no MCP"
    to_claude "Task $N: exception 2 (Figma, the local model has no MCP), run with Claude"
  else
    PREPARE="$SCRIPTS/prepare-local.sh"
    [ "$STAFFETTA_PREPARER" = pipeline ] && PREPARE="$SCRIPTS/prepare-pipeline.sh"
    PREP="$(bash "$PREPARE" "$N" 2>&1)"; PREP_RC=$?
    printf '%s\n' "$PREP" > "$WS/task-$N-preparation.txt"
    PREP_LAST="$(printf '%s\n' "$PREP" | tail -1)"
    echo "  $PREP_LAST"
    if [ "$PREP_RC" = 0 ]; then
      RISKS="$(field "$WS/claude-p/task-$N-preparer.txt" Risks)"
      is_empty "$RISKS" || ledger "Risk task $N: $RISKS"
    else
      case "$PREP_LAST" in
        *"proposes exception "[23]:*)
          # Design or constraint exception: like -e, for the review too (STAFFETTA_MODEL_REVIEW_DESIGN).
          EXCEPTION="${PREP_LAST##*proposes exception }"
          to_claude "Task $N: exception ${EXCEPTION%%:*} (${EXCEPTION#*: }, proposed by the local preparer), run with Claude" ;;
        *) to_claude "Task $N: local preparation failed ($PREP_LAST), run with Claude" ;;
      esac
    fi
  fi
elif [ "$KIND" = local ] && [ "$SKIP" = 0 ]; then
  P="$WS/task-$N-preparer-prompt.md"
  claude_p "task-$N-preparer" "${STAFFETTA_MODEL_PREPARER:-sonnet}" "$P" \
    || end 9 "Task $N: preparer failed; redo it with the Agent tool: Read $P and follow the instructions."
  R="$WS/claude-p/task-$N-preparer.txt"
  EXC="$(field "$R" Exceptions)"; CHK="$(field "$R" Checks)"; RISKS="$(field "$R" Risks)"
  is_empty "$RISKS" || ledger "Risk task $N: $RISKS"
  if ! is_empty "$EXC"; then
    ledger "Task $N: the preparer proposes exception $EXC"
    end 7 "Task $N: the preparer proposes exception \"$EXC\". Agree: ruling and task-cycle.sh $N -s -e \"$EXC\"; disagree: ruling and task-cycle.sh $N -s"
  fi
  if printf '%s' "$CHK" | grep -qiE '(^|[^[:alpha:]])ko([^[:alpha:]]|$)'; then
    end 7 "Task $N: the preparer's checks have a ko: \"$CHK\". Send the preparer back (Agent: Read $P, fix: ...) then task-cycle.sh $N -s"
  fi
fi

# After -s -e on a task opened as local: the implementer's prompt must be rewritten for Claude.
if [ "$KIND" = claude ] && [ "$SKIP" = 1 ] && [ "$FROM_REVIEW" = 0 ] && [ -n "$EXCEPTION" ]; then
  state_set "$N" ROLE implementer
  ledger "Task $N: exception ${EXCEPTION%%:*} (${EXCEPTION#*: }), run with Claude"
fi

# --- 2. implementation and checks, with fix rounds if the checks fail ---------------------------
REASON="implementation"
[ "$FROM_REVIEW" = 1 ] && [ -n "$(state_get "$N" KIND)" ] && KIND="$(state_get "$N" KIND)"
[ "$FROM_REVIEW" = 1 ] || until round "$REASON" "$( [ "$ROUND_N" -gt 0 ] && echo "$FINDINGS")"; do
  RC=$?
  case "$RC" in
    1) REASON="checks failed" ;;
    4) REASON="$WHO: blocked or no change" ;;
    5) REASON="local model timed out or stalled" ;;
    6) REASON="local host unreachable" ;;
    *) end 2 "Task $N: unexpected exit $RC from $WHO: last lines of task-$N-cycle.txt" ;;
  esac
  ROUND_N=$((ROUND_N + 1))
  [ "$ROUND_N" -le "$MAX_ROUNDS" ] || {
    ledger "Task $N: fix loop exhausted ($MAX_ROUNDS rounds, last: $REASON)"
    end 8 "Task $N: fix loop exhausted after $MAX_ROUNDS rounds (last: $REASON). Findings: $FINDINGS"; }
done

# --- 3. review and re-review, with fix rounds until it is clean ---------------------------------
REVIEW_MODEL="${STAFFETTA_MODEL_REVIEW:-sonnet}"
case "$EXCEPTION" in [23]*) REVIEW_MODEL="${STAFFETTA_MODEL_REVIEW_DESIGN:-opus}" ;; esac
K_REVIEW=0
while :; do
  P="$WS/task-$N-review-prompt.md"   # written by close-task.sh: review, or re-review after a round
  [ -s "$P" ] || end 2 "Task $N: missing $P"
  K_REVIEW=$((K_REVIEW + 1))
  claude_p "task-$N-review-$K_REVIEW" "$REVIEW_MODEL" "$P" \
    || end 9 "Task $N: review failed; redo it with the Agent tool: Read $P and follow the instructions."
  R="$WS/claude-p/task-$N-review-$K_REVIEW.txt"
  if findings_empty; then
    if [ "$ROUND_N" -gt 0 ]; then
      [ "$K_REVIEW" -gt 1 ] && OUTCOME="re-review clean" || OUTCOME="review clean"
      OUTCOME="$OUTCOME (fix loop: $ROUND_N $( [ "$ROUND_N" = 1 ] && echo round || echo rounds), $(grep -oE "Fix loop task $N round [0-9]+: [A-Za-z]+" "$WS/progress.md" | awk '{print $NF}' | paste -sd, -))"
    else OUTCOME="review clean"; fi
    CV="$(field "$R" "Cannot verify")"
    if ! is_empty "$CV"; then
      ledger "Cannot verify task $N: $CV"
      # By default they are recorded and the chain goes on: the coordinator decides them all before
      # the final review, instead of one chain stop each.
      if [ "${CANNOT_VERIFY:-record}" != stop ]; then
        bash "$SCRIPTS/complete-task.sh" "$N" "$OUTCOME, Cannot verify in the ledger" | tail -1
        end 0 "Task $N: complete ($OUTCOME, Cannot verify in the ledger)"
      fi
      end 10 "Task $N: review clean but Cannot verify: \"$CV\". Decide (ruling in the ledger), then complete-task.sh $N \"$OUTCOME\""
    fi
    bash "$SCRIPTS/complete-task.sh" "$N" "$OUTCOME" | tail -1
    end 0 "Task $N: complete ($OUTCOME)"
  fi
  ROUND_N=$((ROUND_N + 1))
  if [ "$ROUND_N" -gt "$MAX_ROUNDS" ]; then
    ledger "Task $N: fix loop exhausted ($MAX_ROUNDS rounds, review still to fix)"
    end 8 "Task $N: fix loop exhausted after $MAX_ROUNDS rounds, review still to fix. Findings: $FINDINGS"
  fi
  REASON="review: $(field "$R" "To fix" | cut -c1-150)"
  until round "$REASON" "$FINDINGS"; do
    RC=$?
    case "$RC" in
      1) REASON="checks failed after the review" ;;
      4) REASON="$WHO: blocked or no change" ;;
      5) REASON="local model timed out or stalled" ;;
      6) REASON="local host unreachable" ;;
      *) end 2 "Task $N: unexpected exit $RC from $WHO: last lines of task-$N-cycle.txt" ;;
    esac
    ROUND_N=$((ROUND_N + 1))
    [ "$ROUND_N" -le "$MAX_ROUNDS" ] || {
      ledger "Task $N: fix loop exhausted ($MAX_ROUNDS rounds, last: $REASON)"
      end 8 "Task $N: fix loop exhausted after $MAX_ROUNDS rounds (last: $REASON). Findings: $FINDINGS"; }
  done
done
