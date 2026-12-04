# Functions shared by the task-cycle scripts (open-task, run-local, close-task, complete-task, ...).
# Source it with `. common.sh`, from the plan's worktree (or with STAFFETTA_WT).
#
# The plan's state lives entirely in the SDD workspace (<worktree>/.superpowers/sdd/<plan>/):
#   progress.md       the SDD ledger (the scripts append lines to it)
#   plan.env          variables for checks and the local host, written once by the coordinator
#   task-N.state      BASE, START, ROLE, ROUND, REVIEWED, ... (KEY=value lines)
#   task-N-*.md       brief, context, report, review, findings, subagent prompts
# The pointer <worktree>/.superpowers/sdd/staffetta-active names the workspace of the running plan.
#
# Configuration, highest precedence first: the process environment, the plan's plan.env, then
# ${STAFFETTA_CONFIG:-$HOME/.config/staffetta/config.env}. None of them is required: with nothing
# set, every task goes to Claude.

SKILL_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPTS="$SKILL_DIR/scripts"
PROMPTS="$SKILL_DIR/prompts"

find_sdd() {
  local d
  for d in "${CLAUDE_CONFIG_DIR:-$HOME/.claude}" "$HOME/.claude"; do
    ls -d "$d"/plugins/cache/*/superpowers/*/skills/subagent-driven-development 2>/dev/null
  done | sort -V | tail -1
}
SDD="${SDD_DIR:-$(find_sdd)}"
[ -n "$SDD" ] && [ -d "$SDD" ] || { echo "subagent-driven-development skill not found (install superpowers, or set SDD_DIR)" >&2; exit 2; }

WT="$(git -C "${STAFFETTA_WT:-$PWD}" rev-parse --show-toplevel 2>/dev/null)" || { echo "not in a git repo (STAFFETTA_WT)" >&2; exit 2; }
POINTER="$WT/.superpowers/sdd/staffetta-active"

load_plan() {
  [ -f "$POINTER" ] || { echo "no active plan: run start-plan.sh <plan> first" >&2; exit 2; }
  WS="$(cat "$POINTER")"
  [ -d "$WS" ] || { echo "missing workspace: $WS" >&2; exit 2; }
  PLAN="$(cat "$WS/plan-path")"
  case "$PLAN" in /*) ;; *) PLAN="$WT/$PLAN" ;; esac
  LEDGER="$WS/progress.md"
  # The environment wins: remember what it sets, read the config file and plan.env, then put the
  # environment's values back (set -a would otherwise overwrite them).
  local saved="" v
  for v in $(compgen -v | grep -E '^(STAFFETTA_|PERMISSIONS$|GEM_DIRS$|PROJECT$|NO_COMMIT$|CANNOT_VERIFY$)' || true); do
    saved="$saved$(printf '%s=%q' "$v" "${!v}")"$'\n'
  done
  # Defaults; the config file and plan.env can change them.
  PERMISSIONS=""; GEM_DIRS=""; PROJECT="$WT"; NO_COMMIT=0; STAFFETTA_HOST_ALWAYS=0
  local cfg="${STAFFETTA_CONFIG:-$HOME/.config/staffetta/config.env}"
  # shellcheck disable=SC1090
  if [ -f "$cfg" ]; then set -a; . "$cfg"; set +a; fi
  # shellcheck disable=SC1090
  if [ -f "$WS/plan.env" ]; then set -a; . "$WS/plan.env"; set +a; fi
  eval "$saved"
  STAFFETTA_LOCAL="${STAFFETTA_LOCAL:-off}"
  # STAFFETTA_PREPARER (claude | local | pipeline): who writes the context of local tasks. Without a
  # local model only claude makes sense.
  STAFFETTA_PREPARER="${STAFFETTA_PREPARER:-claude}"
  if ! local_enabled && [ "$STAFFETTA_PREPARER" != claude ]; then
    # Before start-plan.sh has written the ledger the line waits in PREPARER_IGNORED: writing it
    # here would create the ledger and make start-plan.sh take a new plan for a resume.
    PREPARER_IGNORED="Config: preparer $STAFFETTA_PREPARER ignored: local model off (STAFFETTA_LOCAL)"
    if [ -f "$LEDGER" ]; then
      grep -qxF -- "$PREPARER_IGNORED" "$LEDGER" 2>/dev/null || ledger "$PREPARER_IGNORED"
    fi
    STAFFETTA_PREPARER=claude
  fi
  export STAFFETTA_LOCAL STAFFETTA_PREPARER
}

local_enabled() { [ "${STAFFETTA_LOCAL:-off}" = on ]; }

# Every ledger line also goes to the measurement archive, outside the worktree: SDD deletes the
# workspace after the final review, and the per-task token lines would go with it. start-plan.sh
# creates the archive.
ledger() {
  printf '%s\n' "$*" >> "$LEDGER"
  if [ -s "$WS/archive" ]; then printf '%s\n' "$*" >> "$(cat "$WS/archive")"; fi
}

# After every commit of `close-task.sh N` (by hand too, with or without -x) the task's line in queue.txt
# becomes `N|review` (`N|review|k: reason` for a Claude task): a relaunched chain resumes from the
# review instead of redoing the task from scratch.
queue_review() {  # queue_review <N>
  local q="$WS/queue.txt" r t a out="" changed=0 new=""
  [ -f "$q" ] || return 0
  while IFS= read -r r || [ -n "$r" ]; do
    t="$(printf '%s' "${r%%|*}" | tr -d '[:space:]')"; a=""; [ "$r" != "${r#*|}" ] && a="${r#*|}"
    if [ "$changed" = 0 ] && [ "$t" = "$1" ] && [ "${r#\#}" = "$r" ]; then
      case "$a" in
        ''|local) r="$1|review"; changed=1 ;;
        review|review\|*) ;;
        *) r="$1|review|$a"; changed=1 ;;
      esac
      new="$r"
    fi
    out="$out$r"$'\n'
  done < "$q"
  [ "$changed" = 1 ] || return 0
  # A new file and mv, not a rewrite in place: a chain reading queue.txt still sees whole lines
  # (an in-place rewrite made a running chain read lines from the middle).
  printf '%s' "$out" > "$q.new" && mv -f "$q.new" "$q"
  ledger "Task $1: queue set to $new (commit done)"
}

state_file() { echo "$WS/task-$1.state"; }
state_get() {  # state_get N KEY
  local f; f="$(state_file "$1")"
  [ -f "$f" ] || return 0
  { grep -E "^$2=" "$f" || true; } | tail -1 | cut -d= -f2-
}
state_set() {  # state_set N KEY value
  local f; f="$(state_file "$1")"
  touch "$f"; grep -vE "^$2=" "$f" > "$f.tmp" || true
  printf '%s=%s\n' "$2" "$3" >> "$f.tmp"; mv "$f.tmp" "$f"
}

# Current head of the plan: HEAD, or the latest snapshot in repos that forbid commits.
plan_head() {
  if [ "${NO_COMMIT:-0}" = 1 ] && [ -s "$WS/head" ]; then cat "$WS/head"; else git -C "$WT" rev-parse HEAD; fi
}
# Measurement archive: $CLAUDE_CONFIG_DIR/staffetta/measurements (by default under ~/.claude).
ARCHIVE_DIR="${STAFFETTA_ARCHIVE:-${CLAUDE_CONFIG_DIR:-$HOME/.claude}/staffetta/measurements}"
short() { git -C "$WT" rev-parse --short "$1"; }
now() { date -u +%FT%TZ; }

# A claude -p session (preflight.sh, task-cycle.sh): prompt in a file, answer (the 3-5 lines) in
# claude-p/<name>.txt, final JSON in claude-p/<name>.json (read by count-tokens.py --headless). No
# transcript: the session must not become "the project's most recent one" instead of the coordinator.
# Tools: every turn re-reads the starting context, which with all tools, claude.ai connectors and
# skills is about 27k tokens. Reviews with the base tools only and no MCP start from about 9.4k and
# cost 44% less for the same verdict. Preflight, preparer and implementers keep ToolSearch, Skill
# and only the project's MCPs (.mcp.json, e.g. for Figma). Careful: --tools without
# --strict-mcp-config loads the schemas of every MCP. STAFFETTA_CLAUDE_TOOLS=all goes back to the
# full session.
claude_tools() {  # claude_tools <name>: prints the flags, one per line
  [ "${STAFFETTA_CLAUDE_TOOLS:-}" = all ] && return 0
  printf '%s\n' --tools Bash Read Write Edit Grep Glob
  case "$1" in *review*) ;; *)
    printf '%s\n' ToolSearch Skill
    [ -f "$WT/.mcp.json" ] && printf '%s\n' --mcp-config "$WT/.mcp.json" ;;
  esac
  printf '%s\n' --strict-mcp-config
}
claude_p() {  # claude_p <name> <model> <prompt>
  local name="$1" model="$2" prompt="$3" out
  local tools=(); while IFS= read -r s; do tools+=("$s"); done < <(claude_tools "$name")
  mkdir -p "$WS/claude-p"; out="$WS/claude-p/$name"
  echo "claude -p $name ($model): $prompt"
  (cd "$WT" && env -u ANTHROPIC_BASE_URL -u ANTHROPIC_AUTH_TOKEN \
    timeout "$((${STAFFETTA_CLAUDE_MINUTES:-30} * 60))" \
    claude -p "Read $prompt and follow the instructions." --model "$model" \
      --output-format json --no-session-persistence --setting-sources project,local \
      --permission-mode "${STAFFETTA_CLAUDE_PERMISSIONS:-auto}" --disallowedTools Agent \
      ${tools[@]+"${tools[@]}"} \
    > "$out.json" 2> "$out.err" < /dev/null)
  local rc=$?
  python3 -I - "$out.json" "$out.txt" <<'EOF'
import json, sys
try:
    d = json.load(open(sys.argv[1], encoding="utf-8"))
except (ValueError, OSError):
    sys.exit(1)
open(sys.argv[2], "w", encoding="utf-8").write((d.get("result") or "").strip() + "\n")
sys.exit(1 if d.get("is_error") or d.get("subtype") != "success" else 0)
EOF
  local ok=$?
  [ "$rc" -eq 0 ] && [ "$ok" -eq 0 ] || { echo "claude -p $name: exit $rc (details in $out.err)"; return 1; }
  sed 's/^/  /' "$out.txt"
}

# Permissions and read-only folders of a local model launch (implement-local.sh -p and -a): sets
# PERM and ADD. Used by run-local.sh and prepare-local.sh.
# The commands of task-N-checks.sh are always allowed to the model: without them the model cannot
# run the tests and burns its time on denied actions. "cd api && bundle exec rspec spec/x" gives
# "bundle exec rspec:*".
perm_from_checks() {  # perm_from_checks <N> <context>
  local N="$1" CONTEXT="$2"
  # The lines of task-N-checks.sh, plus the commands of the context's section 9 (Verifications): a context
  # can ask the model for a command the checks do not contain (e.g. `bundle exec rails db:migrate`),
  # and the model then retries it hundreds of times. From the context only known build and test
  # commands get in, never drop/reset/purge.
  {
    [ -f "$WS/task-$N-checks.sh" ] && cat "$WS/task-$N-checks.sh"
    [ -f "$CONTEXT" ] && awk '
      /^## / { inside = ($0 ~ /^## *(9|Verifications)/) ; next }
      inside { print }' "$CONTEXT" \
      | grep -oE '`[^`]+`|^[[:space:]]*(bundle|bin/rails|bin/rake|flutter|dart|fvm|npm|npx|yarn|pnpm|make|pytest|cargo|go) .*' \
      | tr -d '`' | grep -E '^[[:space:]]*(cd [^&;]+&& *)?(bundle|bin/rails|bin/rake|flutter|dart|fvm|npm|npx|yarn|pnpm|make|pytest|cargo|go) ' \
      | grep -viE 'drop|reset|purge|rm -' || true
  } | awk '
    /^[ \t]*(#|$)/ { next }
    { gsub(/[()]/, "")
      n = split($0, parts, /&&|\|\||;|\|/)
      for (i = 1; i <= n; i++) {
        s = parts[i]; sub(/^[ \t]+/, "", s)
        if (s ~ /["\047`$]/) continue   # substitutions and quotes: nothing to guess
        split(s, w, /[ \t]+/); j = 1
        while (w[j] ~ /^[A-Za-z_][A-Za-z0-9_]*=/) j++
        if (w[j] !~ /^[A-Za-z][A-Za-z0-9._\/-]*$/) continue
        if (w[j] ~ /^(cd|true|false|set|test|echo|export|exit)$/) continue
        # bundle exec rails db:migrate and the like: four words, not the whole of rails
        if (w[j] == "bundle" && w[j+1] == "exec" && (w[j+2] == "rails" || w[j+2] == "rake")) k = 4
        else if ((w[j] == "bundle" && w[j+1] == "exec") || w[j] == "fvm" || w[j] == "npx") k = 3
        else k = 2
        c = w[j]
        for (m = 1; m < k && w[j+m] != "" && w[j+m] !~ /^[-0-9>]/; m++) c = c " " w[j+m]
        print c ":*"
        # The model often prepends RAILS_ENV=test: the rule without the prefix does not cover it.
        if (c ~ /^(bundle exec (rails|rake)|bin\/rails|bin\/rake)( |$)/) print "RAILS_ENV=test " c ":*"
      } }' | sort -u | paste -sd, -
}
local_permissions() {  # local_permissions <N>: uses $CONTEXT if set, else task-N-context.md
  local ctx="${CONTEXT:-$WS/task-$1-context.md}"
  PERM="${PERMISSIONS:+$PERMISSIONS,}$(perm_from_checks "$1" "$ctx")"; ADD="$GEM_DIRS"
  # Ruby projects: reading the gems is always allowed (read-only commands and the gem folder
  # read-only). Without it the model gets stopped by the sentinel while looking for a gem's source.
  local g GD
  for g in "$WT/Gemfile" "$WT"/*/Gemfile; do
    [ -f "$g" ] || continue
    PERM="$PERM,bundle show:*,bundle info:*,bundle list:*,gem contents:*"
    GD="$(cd "$(dirname "$g")" && ruby -e 'print Gem.dir' 2>/dev/null || true)"
    [ -n "$GD" ] && [ -d "$GD/gems" ] && ADD="${ADD:+$ADD,}$GD/gems"
    [ -n "$GD" ] && [ -d "$GD/bundler/gems" ] && ADD="${ADD:+$ADD,}$GD/bundler/gems"
    break
  done
  if [ -f "$WS/task-$1-launch.env" ]; then
    # shellcheck disable=SC1090
    TASK_PERMISSIONS=""; TASK_GEM_DIRS=""; . "$WS/task-$1-launch.env"
    PERM="${PERM:+$PERM,}$TASK_PERMISSIONS"; ADD="${ADD:+$ADD,}$TASK_GEM_DIRS"
  fi
  PERM="${PERM#,}"; PERM="${PERM%,}"; ADD="${ADD#,}"; ADD="${ADD%,}"
}

# The answer lines of a session (claude -p or local preparer): task-cycle.sh and prepare-local.sh.
field() {  # field <answer file> <Field>  → the value after "Field:"
  { grep -m1 -E "^[*\`]{0,2}$2:" "$1" || true; } | sed -E "s/^[*\`]{0,2}$2:[*\`]{0,2}[[:space:]]*//"
}

is_empty() {  # is_empty <value>: empty, none, n/a, -
  case "$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]' | tr -d ' .`*')" in ''|none|n/a|-|empty) return 0 ;; esac
  return 1
}

# The repo as it was after a local preparation: only the git status lines that are new or differ
# from the ones saved before (git status --porcelain --untracked-files=all), outside the workspace.
# New files are deleted, modified ones restored; a ledger line. Used by prepare-local.sh and
# prepare-pipeline.sh (the checks' baseline can rewrite schema.rb with db:migrate).
restore_repo() {  # restore_repo <N> <file with the git status from before>
  local N="$1" BEFORE="$2"
  local r st p LIST; RESTORED=()
  while IFS= read -r r; do
    [ -n "$r" ] || continue
    grep -qxF -- "$r" "$BEFORE" && continue
    st="${r:0:2}"; p="${r:3}"; p="${p##* -> }"; p="${p#\"}"; p="${p%\"}"
    case "$p" in .superpowers/*) continue ;; esac
    case "$st" in
      '??') rm -f -- "$WT/$p" ;;
      A?)   git -C "$WT" rm -q -f -- "$p" ;;
      *)    git -C "$WT" checkout -q -- "$p" 2>/dev/null || git -C "$WT" checkout -q HEAD -- "$p" ;;
    esac
    RESTORED+=("$p")
  done < <(git -C "$WT" status --porcelain --untracked-files=all)
  if [ "${#RESTORED[@]}" -gt 0 ]; then
    LIST="$(printf '%s, ' "${RESTORED[@]}")"; LIST="${LIST%, }"
    ledger "Task $N: local preparation, restored ${#RESTORED[@]} files: $(printf '%s' "$LIST" | cut -c1-150)"
  fi
}
