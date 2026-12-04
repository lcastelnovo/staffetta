#!/usr/bin/env bash
# Runs one task of a plan with Claude Code pointed at the local model (Ollama).
# Usage:
#   implement-local.sh -C <worktree> -b <brief> -c <context> -r <report>
#                      [-m model] [-t minutes] [-p "dotnet:*,npm run build:*"] [-f review] [-k]
#                      [-a "/path/gem1,/path/gem2"]
#   implement-local.sh -C <worktree> -P <prompt> -r <report> [-m] [-t] [-p] [-k] [-a]
# -b  the task's brief (subagent-driven-development's scripts/task-brief)
# -c  context file (written by the preparer: where the task lives, Global Constraints, interfaces, ...)
# -r  report file to write (the model's report + statistics)
# -p  Bash commands allowed beyond git status/diff, ls and mkdir (comma-separated)
# -P  ready-made prompt (e.g. the local preparer's, prepare-local.sh): it goes to the model as it
#     is, instead of the implementer template; -b, -c and -f are not needed
# -f  review comments: the previous work is in the worktree, the model fixes those
# -k  keep the model's reasoning on (off by default: see ollama-proxy.py)
# -a  folders outside the worktree the model may read (--add-dir), e.g. the gems' sources
#     (`bundle show <gem>`): without them, Grep and Read there are refused
# Full log in <report>.jsonl, prompt in <report>.prompt.
# Lessons learned: no --bare (it removes Write), absolute path in the prompt, a cap on output
# tokens, none of the user's hooks/plugins/MCPs for the model, no commits by the model. Reasoning
# switched off by a local proxy (Claude Code always asks for "adaptive") and a declared context
# window (Claude Code does not know Ollama's models, assumes 1M tokens and never compacts): together
# they took a task from over 40 minutes to a few minutes.
# Variables: STAFFETTA_OLLAMA_URL and STAFFETTA_MODEL (required), STAFFETTA_CONTEXT (window, default
# 65536, as the host's OLLAMA_CONTEXT_LENGTH), STAFFETTA_OUTPUT (4000), STAFFETTA_EFFORT
# (CLAUDE_CODE_EFFORT_LEVEL, matters only for gpt-oss), STAFFETTA_SENTINEL (8).
# Exit: 0 launch done (the status line says how it went), 2 usage or configuration error,
#       3 host unreachable.
set -u
HERE="$(cd "$(dirname "$0")/.." && pwd)"
. "$HERE/scripts/host.sh"
MODEL="${STAFFETTA_MODEL:-}"
MINUTES=20; READY_PROMPT=""; ADDED=""; PERMISSIONS=""; REVIEW=""; FOLDER=""; BRIEF=""; CONTEXT=""; REPORT=""; REASON=0
while getopts "C:b:c:r:m:t:p:f:ka:P:" o; do
  case "$o" in
    C) FOLDER="$OPTARG" ;; b) BRIEF="$OPTARG" ;; c) CONTEXT="$OPTARG" ;; r) REPORT="$OPTARG" ;;
    m) MODEL="$OPTARG" ;; t) MINUTES="$OPTARG" ;; p) PERMISSIONS="$OPTARG" ;; f) REVIEW="$OPTARG" ;; k) REASON=1 ;; a) ADDED="$OPTARG" ;; P) READY_PROMPT="$OPTARG" ;;
    *) echo "invalid option" >&2; exit 2 ;;
  esac
done
[ -n "$MODEL" ] || { echo "STAFFETTA_MODEL is not set (or pass -m)" >&2; exit 2; }
URL="$(ollama_url)" || exit 2
if [ -n "$READY_PROMPT" ]; then
  if [ -z "$FOLDER" ] || [ -z "$REPORT" ] || [ -n "$REVIEW" ]; then
    echo "with -P you need -C <worktree> and -r <report>, and no -f" >&2; exit 2
  fi
  FILES_TO_CHECK=("$READY_PROMPT")
else
  if [ -z "$FOLDER" ] || [ -z "$BRIEF" ] || [ -z "$CONTEXT" ] || [ -z "$REPORT" ]; then
    echo "needs -C <worktree> -b <brief> -c <context> -r <report>" >&2; exit 2
  fi
  FILES_TO_CHECK=("$BRIEF" "$CONTEXT" ${REVIEW:+"$REVIEW"})
fi
FOLDER="$(cd "$FOLDER" && pwd)" || exit 2
for f in "${FILES_TO_CHECK[@]}"; do
  [ -f "$f" ] || { echo "missing file: $f" >&2; exit 2; }
done

PROMPT_FILE="$REPORT.prompt"
if [ -n "$READY_PROMPT" ]; then cp "$READY_PROMPT" "$PROMPT_FILE"; else
python3 -I - "$HERE/prompts/local-implementer.md" "$FOLDER" "$BRIEF" "$CONTEXT" "${REVIEW:-}" > "$PROMPT_FILE" <<'PY'
import sys
tpl, folder, brief, context, review = sys.argv[1:6]
t = open(tpl).read()
rev = ""
if review:
    rev = ("\n## Review of the previous attempt\n\nThe previous attempt's work is already in the "
           "folder. Fix these points, then run the task's checks again:\n\n" + open(review).read())
for k, v in (("{{FOLDER}}", folder), ("{{BRIEF}}", open(brief).read().strip()),
             ("{{CONTEXT}}", open(context).read().strip()), ("{{REVIEW}}", rev)):
    t = t.replace(k, v)
print(t)
PY
fi

ALLOWED=("Bash(git status:*)" "Bash(git diff:*)" "Bash(ls:*)" "Bash(mkdir:*)")
IFS=',' read -ra EXTRA <<< "$PERMISSIONS"
for p in ${EXTRA[@]+"${EXTRA[@]}"}; do  # macOS bash 3.2: empty array with set -u
  p="$(echo "$p" | sed 's/^ *//;s/ *$//')"; [ -n "$p" ] && ALLOWED+=("Bash($p)")
done

ADDED_DIRS=(); DENIED=()
IFS=',' read -ra _ADD <<< "$ADDED"
for d in ${_ADD[@]+"${_ADD[@]}"}; do
  d="$(echo "$d" | sed 's/^ *//;s/ *$//')"; if [ -d "$d" ]; then
    ADDED_DIRS+=(--add-dir "$d")
    # read-only: changes in the added folders do not show in the worktree's git
    DENIED+=("Edit(/$d/**)" "Write(/$d/**)")
  else
    echo "-a folder ignored, it does not exist: '$d'" >&2
  fi
done

LOG="$REPORT.jsonl"
ollama_answers || { echo "local host unreachable: $URL" >&2; exit 3; }
# Local proxy on a free port; it stops when the script exits.
PORT="$(python3 -I -c 'import socket; s=socket.socket(); s.bind(("127.0.0.1", 0)); print(s.getsockname()[1])')"
PROXY_LOG="$REPORT.proxy.jsonl"; : > "$PROXY_LOG"
NO_THINK=$(( 1 - REASON )) UPSTREAM_URL="$URL" LOG="$PROXY_LOG" \
  python3 -I "$HERE/scripts/ollama-proxy.py" "$PORT" 2>> "$REPORT.err" &
PROXY_PID=$!
trap 'kill "$PROXY_PID" 2>/dev/null' EXIT
for _ in $(seq 1 50); do curl -s -m 1 -o /dev/null "http://127.0.0.1:$PORT/api/version" && break; sleep 0.2; done
[ -n "${STAFFETTA_EFFORT:-}" ] && export CLAUDE_CODE_EFFORT_LEVEL="$STAFFETTA_EFFORT"
START=$(date +%s)
cd "$FOLDER"
# Output reserve 4000 and no more: Claude Code compacts at (window - output reserve - about 13k). With
# 16000 on 65536 it compacted at about 36.5k, several minutes each time; the real output per turn
# stayed under 1.7k. It still stops a runaway output.
CLAUDE_CODE_MAX_CONTEXT_TOKENS="${STAFFETTA_CONTEXT:-65536}" \
ANTHROPIC_BASE_URL="http://127.0.0.1:$PORT" \
ANTHROPIC_AUTH_TOKEN=ollama \
ANTHROPIC_API_KEY="" \
ANTHROPIC_DEFAULT_HAIKU_MODEL="$MODEL" \
ANTHROPIC_DEFAULT_SONNET_MODEL="$MODEL" \
ANTHROPIC_DEFAULT_OPUS_MODEL="$MODEL" \
CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 \
CLAUDE_CODE_MAX_OUTPUT_TOKENS="${STAFFETTA_OUTPUT:-4000}" \
timeout "$((MINUTES * 60))" claude -p "$(cat "$PROMPT_FILE")" --model "$MODEL" \
  --setting-sources local --strict-mcp-config --disable-slash-commands \
  --settings '{"disableAllHooks":true}' \
  --tools "Bash,Read,Edit,Write,Glob,Grep" \
  --permission-mode acceptEdits ${ADDED_DIRS[@]+"${ADDED_DIRS[@]}"} \
  --allowedTools "${ALLOWED[@]}" ${DENIED[@]+--disallowedTools "${DENIED[@]}"} \
  --output-format stream-json --verbose > "$LOG" 2> "$REPORT.err" &
CPID=$!
# Sentinel: stops the model if it repeats a command the permissions deny, or if it is stalling
# (actions outside the repo, failed tests in a row, too many test runs: sentinel.py).
SIGNAL="$REPORT.denied"; rm -f "$SIGNAL"
SENTINEL_FOLDER="$FOLDER" python3 -I "$HERE/scripts/sentinel.py" "$LOG" "$CPID" "$SIGNAL" "${STAFFETTA_SENTINEL:-8}" &
SPID=$!
trap 'kill "$PROXY_PID" "$SPID" 2>/dev/null' EXIT
wait "$CPID"; EXIT_CODE=$?
kill "$SPID" 2>/dev/null

python3 -I - "$LOG" "$REPORT" "$MODEL" "$EXIT_CODE" "$(( $(date +%s) - START ))" "$PROXY_LOG" "$REASON" "$SIGNAL" <<'PY'
import json, os, sys
log, report, model, exit_code, seconds, proxy_log, reason, signal = sys.argv[1:9]
stopped = open(signal).read().strip() if os.path.exists(signal) else ""
calls = []
for l in open(proxy_log):
    try:
        d = json.loads(l)
    except ValueError:
        continue
    if d.get("path", "").startswith("/v1/messages"):
        calls.append(d)
in_model = round(sum(c.get("total_s", 0) for c in calls))
avg = round(in_model / len(calls), 1) if calls else 0
proxy_line = f"{len(calls)} model calls, {in_model} s in the model ({avg} s on average), reasoning {'on' if reason == '1' else 'off'}"
res = None; actions = 0; errors = []; compactions = []
for l in open(log):
    try: d = json.loads(l)
    except Exception: continue
    if d.get('type') == 'assistant':
        actions += sum(1 for c in d['message'].get('content', []) if c.get('type') == 'tool_use')
    if d.get('type') == 'user':
        for c in d['message'].get('content', []):
            if isinstance(c, dict) and c.get('type') == 'tool_result' and c.get('is_error'):
                errors.append(str(c.get('content'))[:200].replace('\n', ' '))
    if d.get('type') == 'system' and d.get('subtype') == 'compact_boundary':
        compactions.append(d)
    if d.get('type') == 'result': res = d
if stopped.startswith("stall:"):
    # like a timeout: the work stays in the worktree and the task goes straight to Claude
    outcome = f"INTERRUPTED ({stopped})"
    text = "(no report) The model was going round in circles and the sentinel stopped it before the cap."
elif stopped:
    outcome = f"STOPPED by the sentinel: permission denied {stopped}"
    text = (f"(no report) The model repeated a command the permissions deny ({stopped}). "
            f"If the task needs it, add it to the permissions (task-N-checks.sh or TASK_PERMISSIONS in "
            f"task-N-launch.env); if not, the context must not ask for it.")
elif res is None:
    outcome = f"INTERRUPTED (exit {exit_code}, no result: timed out or error)"
    text = "(no report)"
else:
    outcome = f"{res.get('subtype')}{' ERROR' if res.get('is_error') else ''}, {round(res['duration_ms']/1000)} s, {res.get('num_turns')} turns, {res['usage']['output_tokens']} output tokens"
    text = res.get('result') or "(empty report)"
listing = "".join(f"\n- {e}" for e in errors) or " none"
with open(report, 'w') as f:
    f.write(f"# Local implementer report\n\n- Model: {model}\n- Launch outcome: {outcome}\n- Actions: {actions}\n- Wall time: {seconds} s\n- Calls: {proxy_line}\n- Context compactions: {len(compactions)}\n- Log: {log} (proxy: {proxy_log})\n\nThe report below is the model's: it is not evidence. Build and tests are re-run by the coordinator.\n\n## Actions refused or failed ({len(errors)})\n\nA refused action (permissions) that the report claims as done is a failed attempt.\n{listing}\n\n## The model's report\n\n{text}\n")
status = "BLOCKED" if stopped and not stopped.startswith("stall:") else ("INTERRUPTED" if res is None or stopped else "BLOCKED")
if res is not None and not stopped:
    for s in ("DONE_WITH_CONCERNS", "BLOCKED", "DONE"):
        if s in text: status = s; break
    else: status = "UNKNOWN"
print(f"Declared status: {status} | {outcome} | failed actions: {len(errors)} | compactions: {len(compactions)} | report: {report}")
PY
