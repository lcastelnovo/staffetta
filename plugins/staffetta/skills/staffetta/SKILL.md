---
name: staffetta
description: "Use when executing a superpowers implementation plan (subagent-driven-development) and you want to cut Claude token usage: runs tasks as a relay of claude -p sessions driven by scripts, optionally sending implementation to a local model (Ollama)."
---

# Staffetta

Extends **superpowers:subagent-driven-development** (SDD). REQUIRED SUB-SKILL: follow SDD for the
workspace and ledger, preflight, per-task review, fix loop, final review and finishing.
This skill changes two things: **how the coordinator works** (scripts and files instead of reads and
hand-written prompts, every step a `claude -p` session) and, optionally, **who implements** (a local
model when it is configured and its host is free, except for three exceptions). Where this skill and
SDD say different things, this skill wins.

Agent tool subagents always go to Claude models, even if you ask for "the local model": the only
way to the local model is `scripts/run-local.sh`.

`<skill>` below is the folder of this file.

## Configuration

Settings are shell assignments (`NAME=value`) read in this order, the first one found wins:
1. the coordinator's environment;
2. `<workspace>/plan.env` (written by `start-plan.sh`, one per plan);
3. `${STAFFETTA_CONFIG:-~/.config/staffetta/config.env}` (yours, for every plan).

None is required. With nothing set the local model is off and every task goes to Claude.

- `STAFFETTA_LOCAL=on` turns the local model on (default `off`). When it is on you also need:
  - `STAFFETTA_OLLAMA_URL`, e.g. `http://my-gpu-box:11434`;
  - `STAFFETTA_MODEL`, the Ollama model name (no default: it depends on your hardware).
- Optional host commands, for a host that is not always on or not always yours:
  - `STAFFETTA_HOST_STATUS_CMD` prints `free`, `busy` or `off` (without it: Ollama answers → `free`);
  - `STAFFETTA_HOST_WAKE_CMD` switches the host on (e.g. Wake-on-LAN), then the scripts wait up to
    `STAFFETTA_WAKE_SECONDS` (180) for Ollama. If waking fails, the plan does not retry it.
  - `STAFFETTA_HOST_ALWAYS=1` treats `busy` as `free` (the user says to use the host anyway).
- `STAFFETTA_PREPARER`: `claude` (default), `local` or `pipeline`, see below. With the local model
  off it is forced to `claude`, with a ledger line.

Ollama has no authentication: expose it only on a network you trust. Host requirements and setup:
`docs/local-host.md` in the staffetta repository.

## Before the plan: a new session on sonnet

Almost all of Claude's cost in a plan is the coordinator's: on every turn it re-reads the whole
conversation, so it costs about turns × context. Run the plan **in a new session, with the sonnet
model**. If the skill starts in a conversation that already holds the brainstorming or the writing of
the plan, tell the user so, with this reason, and give them the line for a new session:
```
/model sonnet
execute the plan <path of the plan> with staffetta
```
If the user wants to go on here, go on and write in the ledger `Ruling: execution in the plan's
session, the user's choice`.

## The coordinator works on files

Every character that enters your context is re-read on every later turn. In a measured replay the
coordinator's context grew from 29k to 317k tokens in 148 turns, filled by subagent answers,
hand-written prompts and the plan read twice. So:
- **you do not read the plan**, nor briefs, contexts, reports, reviews, findings, diffs or build
  output: the subagents read them. SDD's reading of the plan is replaced by the preflight (below);
- **every dispatch is one line:** `Read <path of the prompt> and follow the instructions.` The prompts
  are written by `open-task.sh`, `close-task.sh` and `make-prompt.py`, from SDD's templates;
- **every subagent answers in 3–5 lines** and writes the detail to files (the prompts say so);
- **fewer turns:** the scripts do checks, `git status`, `diff`, commit, review package and ledger
  lines in one call, and tell you the next step with their exit code;
- between one step and the next, write at most one line of text.

The subagents' questions, the review's ⚠️ and the rulings stay yours: decide from the lines you get,
the ledger and the preflight's lines. If deciding needs the code, ask the subagent that read it
(SendMessage) for a one-line answer; do not open files.

## Starting the plan

1. From the worktree (SDD: superpowers:using-git-worktrees):
   `bash <skill>/scripts/start-plan.sh <plan>`. It creates the workspace, the ledger with
   `Plan start:`, `constraints.md` (the Global Constraints verbatim), `plan.env` and the preflight's
   prompt. If the ledger already exists it prints its last lines: it is a resume (SDD
   `references/resuming.md`).
2. If the checks need variables (e.g. a separate test DB), permissions or gem folders common to all
   tasks, write them in `plan.env` with one command (`PERMISSIONS`, `GEM_DIRS`). No secrets.
3. **Preflight:** Bash in the background, `bash <skill>/scripts/preflight.sh` (timeout 7200000).
   It runs the preflight as a `claude -p` session: SDD's conflict scan, the check commands of every
   task (`task-N-checks.sh`), the briefs of tasks to split and the execution queue `queue.txt` (one
   line per task: `N` local, `N|k: reason` to Claude). Then it checks that the files are really
   there. With exit 0 read the answer: `cat <workspace>/claude-p/preflight.txt` (one line per task,
   splits, conflicts, proposed rulings). With exit 2 or 9 redo it with the Agent tool (`Read
   <workspace>/preflight-prompt.md and follow the instructions.`), not by hand.
   The preflight runs the same way with the local model off: its splits and queue are harmless for
   an all-Claude run.
4. Decide the rulings and write in the ledger, with one command, the `Preflight:` line and the
   rulings (`Ruling: ... — ... — ...`). If a ruling changes who implements a task, fix its line in
   `queue.txt` in the same command.

### Who implements

With the local model off, every task goes to a Claude implementer (`Task N: local model off, run
with Claude` in the ledger); everything else in this skill stays the same.

With the local model on and the host free, the task goes to the local model; it goes to a Claude
subagent only for an exception:
1. **library to discover** (a library, gem or service the repo does not use yet and whose methods
   the brief does not give);
2. **constraint the checks cannot see** (deploy environment, layout described only in words);
3. **design not fixed** by the plan.
Number of files, migrations, existing logic and test expectations to fix are not exceptions: at
most they split the task (`Task NL` local + `Task N`), and the preflight writes the pieces' briefs.
The detail of the rules is in `prompts/preflight.md`; the preflight and the preparer give an opinion,
you decide who implements.

#### Local preparer (`STAFFETTA_PREPARER=local`)

By default the context of a local task is written by a Claude preparer. Measured that way, the
delegation cost Claude more than it saved (see `docs/results.md`). With `STAFFETTA_PREPARER=local` the
local model writes the context itself, and for a local task Claude pays only review and fix loop.
- **Two passes on the host.** `task-cycle.sh` runs `prepare-local.sh N`: the model explores the repo
  and writes context, checks and commit message (prompt: `prompts/local-preparer.md`). The cap is
  `STAFFETTA_PREPARER_MINUTES`, 40 minutes by default. Then `run-local.sh` implements with an empty
  window.
- **The script's checks** after the preparation:
  - repo files changed or created are restored or deleted, except the workspace's, with a ledger
    line;
  - the context must have 9 sections, none empty;
  - checks must not be empty; a missing commit message is derived from the brief's title.
- **Tasks with Figma:** if the brief mentions Figma, the task goes to Claude as exception 2, because
  the local model has no MCP.
- **Back to Claude:** an incomplete or timed-out preparation, an unreachable host, or an exception or
  `ko` check proposed by the model sends the task to the Claude implementer. There is a ledger line
  (`local preparation failed (...)`), no Claude preparer and no stop (exit 7).

#### Pipeline (`STAFFETTA_PREPARER=pipeline`)

Exploring with Claude Code on a local model took from 14 to 165 requests and 3 to 30 minutes per
task, and failed often. With `pipeline` the preparation is done by `prepare-pipeline.sh`, with the
same files, exits and ledger lines:
- **Package without a model** (`context-pack.py`): stack (rails, flutter, angular, react, fastapi,
  go, rust, else generic), terms of the brief, candidate files with their neighbours (tests,
  factories, services), map of signatures and baseline of the checks.
- **Direct calls to Ollama** (`/api/chat`, prompts in `prompts/pipeline.md`): one chooses the files,
  one per section, one closes (commit, exceptions, risks). Every answer stays under
  `STAFFETTA_OUTPUT`. An empty section is asked a second time.
- **What it does not try:** test skeletons and `db:migrate`. The context says so, and the implementer
  checks them first.
- **Measure:** log in the proxy's format, so the `Local measure` line stays the same.

## Execution: the queue in a row

Run **in the background, with timeout 7200000**, `bash <skill>/scripts/run-chain.sh` and wait for the
notification. The chain runs the tasks of `queue.txt` one after the other with `task-cycle.sh`, which
does everything for each task: opening, preparer and local model (or Claude implementer for
exceptions, with the local model off, or when the host is not free), checks and commit, review, fix
loop (first round to the local model, then Claude, at most 3 rounds), `complete-task.sh`. Preparer,
Claude implementers and reviews are `claude -p` sessions (sonnet; opus review for exceptions 2 and 3;
`STAFFETTA_MODEL_PREPARER`, `STAFFETTA_MODEL_IMPLEMENTER`, `STAFFETTA_MODEL_REVIEW`,
`STAFFETTA_MODEL_REVIEW_DESIGN` to change them), not your Agents.
The chain stops only when it needs a decision of yours, and you get one event per stop, not one per
task. After deciding, relaunch `run-chain.sh`: it skips the tasks already complete.

| Exit | Meaning | What you do, then relaunch the chain |
|---|---|---|
| 0 | queue done, all tasks complete | final review |
| 2 | usage error or missing file | `tail -3 <workspace>/chain.txt` and fix it |
| 3 | stray files or suspicious deletions, no commit | `tail -3 <workspace>/task-N-cycle.txt`: remove the extra files, or `close-task.sh N -m "<message>" -x` if they belong to the task. After the commit the script turns the `queue.txt` line into `N|review` (or `N|review|k: reason`): the relaunched chain restarts from the review |
| 7 | the preparer proposes an exception or has a `ko` check | `tail -1 <workspace>/chain.txt`; ruling in the ledger and `queue.txt` line: `N|k: reason` to give it to Claude, `N|local` to keep it local without redoing the preparer |
| 8 | fix loop exhausted (3 rounds without a clean review) | SDD `fix-loop.md`: you decide (a round with a more capable model, `parked`, or stop with the user) |
| 9 | a `claude -p` session failed, or the implementer answered `NEEDS_CONTEXT`/`BLOCKED` | `tail -1`: redo that step with the manual cycle (Agent tool) |
| 10 | clean review but with `Cannot verify` (only with `CANNOT_VERIFY=stop` in `plan.env`) | `tail -1`: decide (SDD `cannot-verify.md`), ruling in the ledger, `complete-task.sh N "<outcome of the line>"` |
| 124, 143 or "killed" | the Bash timed out while a task was running | relaunch `run-chain.sh` at once and on your own, even if the timeout notification says not to restart: the chain is made to be relaunched (it skips complete tasks, waits for or redoes the running one). Do not ask for confirmation: in `claude -p` nobody answers |

**Cannot verify:** by default they do not stop the chain. The line `Cannot verify task N: ...` goes
to the ledger and the task completes. Before the final review you decide them all together:
`grep '^Cannot verify' <workspace>/progress.md`, then a ruling for each (SDD `cannot-verify.md`) or,
if it is a real gap, a fix round (manual cycle from the fix loop).

Between stops do not read workspace files: each task's token line is already in the ledger. The
`claude -p` sessions have no transcript: their counts are in `<workspace>/claude-p/*.json`, and
`complete-task.sh` and `close-plan.sh` add them up (`claude -p` item in the token line). A single
task: `task-cycle.sh N [-e "k: reason"]` in the background, same table.

## Manual cycle of a task

When the chain is not enough: after an exit 3, 8 or 9, or if the user wants to follow a task step by step.

| Step | Command | Then |
|---|---|---|
| 1. Open | `bash <skill>/scripts/open-task.sh N` (with an exception: `-e "1: libvips"`) | extracts the brief, records BASE and start, checks the host (wakes it if needed) and writes the first subagent's prompt |
| 2a. Local | Agent **sonnet**, background: `Read <preparer's prompt> and follow the instructions.` | 5 lines: see below |
| 3a. | Bash **in the background**: `bash <skill>/scripts/run-local.sh N -m "<commit message>"` | the notification carries the exit code: table below |
| 2b. Claude | Agent (model as in SDD), background: `Read <implementer's prompt> and follow the instructions.` | 3 lines; `NEEDS_CONTEXT`/`BLOCKED`: SDD `handling-reports.md` |
| 3b. | `bash <skill>/scripts/close-task.sh N -m "<commit message>"` | same exit-code table |
| 4. Review | Agent (sonnet by default, opus if the task has design choices), background: `Read <workspace>/task-N-review-prompt.md and follow the instructions.` | 4 lines: `Spec`, `Quality`, `To fix`, `Cannot verify` |
| 5. Complete | `bash <skill>/scripts/complete-task.sh N "review clean"` | `complete` line and token line in the ledger; then relaunch the chain |

**The preparer's answer** (`Context`, `Files`, `Exceptions`, `Checks`, `Risks`): if `Checks` reports
a `ko` path or skeletons that fail by their own fault, send it back (SendMessage) quoting the line;
if `Risks` is about checks or schema, write it in the ledger. If `Exceptions` is not `none` and you
agree, write the ruling and go to Claude with `python3 <skill>/scripts/make-prompt.py implementer N`.
Do not open the context: `run-local.sh` checks by itself that it exists and has the nine sections.

**The preparer of task N+1 starts after the commit of task N**, never while the host works: it uses
the same worktree and the same test DB.

**Review:** `To fix` other than `none` (or spec ❌) opens the fix loop; the reviewer has already
written the Minors in `minor.md` and the new interfaces in `interfaces.md` (the next preparer reads
them). `Cannot verify`: you decide (SDD `cannot-verify.md`); if it is a real gap, enter the fix loop
with a line added to `task-N-findings.md`.

**Commit message:** the one the repo uses (style of the recent commits, ticket references).

### Exit codes of `run-local.sh` and `close-task.sh`

| Exit | Meaning | What you do |
|---|---|---|
| 0 | checks passed, commit done, review prompt ready | step 4 |
| 1 | checks failed, findings in `task-N-findings.md` | fix loop |
| 2 | usage error or missing file (incomplete context, missing checks, local model not configured) | read `task-N-run.txt` (only the last lines) |
| 3 | files outside the task or suspicious deletions, no commit | read the last lines of `task-N-run.txt` (or `close-task`'s output): remove the extra files with `rm`, or relaunch `close-task.sh N -m ... -x` if they belong to the task |
| 4 | the model declared itself BLOCKED or changed nothing | failed attempt: fix loop |
| 5 | INTERRUPTED: timed out or stall stopped by the sentinel | straight to Claude (fix loop, from the second round) |
| 6 | local host unreachable at launch | to Claude: `make-prompt.py implementer N` |

`close-task.sh` always re-runs the commands of `task-N-checks.sh` with the output to a file: the
model's report is not evidence (local models have declared builds they never ran). A new or changed
file that brief, context, report and findings do not mention is "stray"; a file with at least 20 lines
removed and more than twice as many as added is "suspicious" (no build flags an emptied `CLAUDE.md`).
Only the reviewer reads the full diff.

If the repo's rules forbid commits (`AGENTS.md`, `CLAUDE.md`), put `NO_COMMIT=1` in `plan.env`: the
scripts take a snapshot of every round with `snapshot.sh` (a dangling commit, without touching HEAD,
branches or index) and use it as HEAD for the reviews. The user makes the commit.

## Fix loop

SDD's fix loop applies (re-read `references/fix-loop.md` before every round: cap, breaker and ledger
line), with who runs it changed. The findings are always in `task-N-findings.md`: the reviewer writes
them (or `close-task.sh` when the checks fail), you pass the path.
- **Timed-out launch (exit 5):** no second local round, Claude at once as from the second round. A
  launch restarted from scratch redoes the same reads and compactions.
- **First round of a local task:** the local model again, in the background:
  `bash <skill>/scripts/run-local.sh N -m "<message>" -f <workspace>/task-N-findings.md`.
  With exit 0 the ready prompt is already SDD's limited re-review. With exit 6 (host not free), Claude.
- **From the second round of a local task:**
  `python3 <skill>/scripts/make-prompt.py implementer N --after-local --findings <workspace>/task-N-findings.md`,
  Agent sonnet with that prompt, then `close-task.sh` and re-review.
- **Claude's tasks, rounds 1–3:** SendMessage to the same implementer: `Fix the points in
  <workspace>/task-N-findings.md, add the report at the bottom of your report, make no commit and
  answer with the same 3 lines.` Then `close-task.sh` and re-review. **Rounds 4–5:**
  `make-prompt.py implementer N --findings ...` with a more capable model.
- After every round write SDD's ledger line with who did it (`local` or `Claude`).
- `STAFFETTA_ROUNDS` changes the chain's cap of 3 rounds.

## Final review

1. Decide the queue's `Cannot verify` (above), then Bash in the background, timeout 7200000:
   `bash <skill>/scripts/final-review.sh`. Opus review of the branch (`claude -p`, SDD's
   `code-reviewer.md` template, with `minor.md` and the ledger's rulings to sort;
   `STAFFETTA_MODEL_FINAL_REVIEW` to change the model); if it finds things to fix, a single fix wave
   (Claude implementer, checks from `task-final-checks.sh`, commit) and re-review; at the end
   `close-plan.sh`: the ledger's `Plan:` token line and a copy of the ledger, `minor.md` and
   `preflight.md` in the measurement archive, outside the worktree.
2. Exit 0: read the review lines (`cat <workspace>/claude-p/task-final-review-*.txt`).
   Exit 8: findings left after the fix wave (`task-final-findings.md`), decide with the user.
   Exit 9: redo the step with the Agent tool and the prompt the last line names. Exit 3: like
   `close-task.sh`'s exit 3.
3. **Do not delete the workspace before `close-plan.sh`**: SDD deletes it after the final review, and
   the per-task token lines would go with it. If you did the final review by hand, run
   `bash <skill>/scripts/close-plan.sh` yourself first.
4. Finish as SDD `references/final-review.md`: take the "Rulings I made" list with
   `grep 'Ruling:' <workspace>/progress.md`; in the report give the `Plan:` line and the archive's
   path.

## Claude tokens

The local model pays off only if Claude's total goes down, coordinator included.
`complete-task.sh` writes for every task the line of `count-tokens.py` (tokens, coordinator turns and
starting and ending context), and `close-plan.sh` the plan's one. Every line the scripts write also
goes to the measurement archive (`$CLAUDE_CONFIG_DIR/staffetta/measurements/`, or
`STAFFETTA_ARCHIVE`; `start-plan.sh` prints the path), which survives the deletion of the workspace.
In the report give the `Plan:` line and how many tasks the local model implemented. Reference numbers
from real plans: `docs/results.md` in the staffetta repository; how to measure your own:
`docs/measuring.md`.

## The local launch

`run-local.sh` calls `implement-local.sh` with the task's brief, context and report and these
permissions:
- the commands of `task-N-checks.sh` (always allowed: `cd api && bundle exec rspec x` gives
  `bundle exec rspec:*`; the `Model permissions:` line of `task-N-run.txt` says which);
- the build and test commands of the context's Verifications section;
- in Ruby projects, reading the gems (`bundle show`, `bundle info`, the gem folder read-only);
- the ones in `plan.env` (`PERMISSIONS`, `GEM_DIRS`) and the task's (`task-N-launch.env`, from the
  preparer: in Ruby projects `ruby:*,bundle exec ruby:*,bundle show:*` and the gem folders, which
  outside the worktree the model could not read otherwise).

Notes:
- **Sentinel:** if the model repeats 8 times a command the permissions deny, the launch stops
  (`STOPPED by the sentinel` in the ledger, `STAFFETTA_SENTINEL` for the threshold) and the task goes
  to Claude without a second local round. One model repeated a denied `bundle exec rails db:migrate`
  280 times before its time ran out.
- **Stall:** the sentinel also closes the launch before the cap after 25 actions outside the repo,
  12 failed test runs in a row or 35 test runs (`STAFFETTA_STALL_OUTSIDE`, `STAFFETTA_STALL_FAILED`,
  `STAFFETTA_STALL_TESTS`). The launch is INTERRUPTED and the task goes to Claude. In the measured
  replays it caught every launch that would have timed out and none of those that finished.
- **The model** is `STAFFETTA_MODEL`. On requirements written in words it can be wrong and declare
  itself done: the review matters more there than anywhere. One task at a time: one GPU.
- **`schema.rb` noise:** after the checks `close-task.sh` runs `clean-schema.py`. Lines that
  `db:migrate` rewrites only in casts (`::character varying::text` and the like) go back to how they
  are at the plan's head, and the ledger notes it. Left alone, that noise once exhausted a fix loop.
- **Cap** of 30 minutes per launch (`STAFFETTA_LOCAL_MINUTES`). At 20 minutes a third of the
  implementations timed out after 2-3 compactions.
- **Reasoning off** through the proxy (`ollama-proxy.py`), declared window (`STAFFETTA_CONTEXT`, 65536,
  as the host's `OLLAMA_CONTEXT_LENGTH`) and reserved output 4000 (`STAFFETTA_OUTPUT`): every
  compaction on the host costs minutes, and the report counts them. `STAFFETTA_EFFORT` sets the effort
  level for models that use it.
- **Task size:** the model works well while the task fits in about 48k tokens: beyond about 6 files,
  or with model and migration together with API and documentation, the task is split (the preflight
  does it).
- **Host:** `open-task.sh` checks it with `STAFFETTA_HOST_STATUS_CMD` and wakes it with
  `STAFFETTA_HOST_WAKE_CMD` if it is off. If it does not wake, the plan does not retry it. `busy`
  means someone is using it: if the user says to use it anyway, `STAFFETTA_HOST_ALWAYS=1` in
  `plan.env` and a ledger line.
- **Measure lines.** After every launch on the host there is a ledger line
  `Local measure task N preparation: ...` or `Local measure task N implementation (round G): ...`
  (`measure-local.py <report>`). The fields:
  - duration;
  - requests to the model;
  - tokens read (input + cache) and written;
  - **prefill:** sum of the times to the first byte, that is the prompt processing;
  - **generation:** the rest of the time in the model;
  - **other:** the model's commands (rspec, flutter test, ...);
  - output tok/s.

  To estimate different hardware, prefill and generation matter; "other" depends on the machine
  running the commands and on the project.
- If the worktree is under `~/.claude/`, Claude Code refuses the changes ("sensitive file"): put
  worktrees elsewhere.

## Tests of the skill

`bash tests/test-*.sh` tests the scripts on a fake repo, with no local host and no Claude:
- `tests/fake-implement.sh` replaces the launch on the host (`STAFFETTA_IMPLEMENT`);
- `tests/fake-ollama.py` answers like Ollama for the pipeline;
- `tests/fake-claude/claude` makes every `claude -p` fail.

Run them after every change to the scripts, never while a plan is using the skill (an installed
plugin or a symlinked folder is live).

## Plans for the local model

The rules of `superpowers:writing-plans` apply; for the local model these are binding:
- conditions written exactly (`if (before) article.urgent = false;`), not described;
- package versions that can be installed without network or without tokens, if the project has
  private ones;
- only icon names, CSS tokens and APIs that exist in the repo (check them yourself while writing the
  plan);
- claims about the repo's state verified (e.g. warnings already present on the main branch): the
  model repeats them as true.

## Common mistakes

| Mistake | Instead |
|---|---|
| Reading the plan, a brief, a review or a build's output | the subagents read them; you read short lines and exit codes |
| Preparer, launch and review by hand, or one `task-cycle.sh` per task | `run-chain.sh` in the background: one event per stop |
| Writing a subagent's prompt by hand | `open-task.sh`, `close-task.sh`, `make-prompt.py`, and a one-line dispatch |
| Checks, status, diff, commit and review package by hand | `run-local.sh` or `close-task.sh` |
| `cat` of `run-local.sh`'s output after a notification with exit 0 | the exit code is enough: step 4 |
| Scripts in a pipe (`\| tail`) or followed by `; echo exit=$?` | bare launch: the pipe or the echo hide the exit code (in a replay a 4 passed as 0) |
| Agent tool with model "local" | `run-local.sh`: the Agent tool always goes to Claude |
| Commit left to the model or to the Claude implementer | `close-task.sh` does it after the checks |
| Two local tasks in parallel, or the preparer while the host works | one at a time, preparer after the commit |
| Task to Claude because it touches many files or changes existing logic | only one of the three exceptions counts; at most it is split |
| Relaunching a timed-out task locally | timed out means Claude, at once |
| Deleting the workspace (SDD, end of plan) before `close-plan.sh` | first the measurement archive, then the deletion |
| Skipping a review because the checks are green | the review stays: green tests with 4 Important findings have happened |
| `--bare` or a high `CLAUDE_CODE_MAX_OUTPUT_TOKENS` for the local model | `--bare` removes Write; every token reserved for output brings compaction forward |
| Loading data into the test DB to check something | the model then works around the extra rows in the tests: use the development DB |
| `tsc --noEmit` with a `tsconfig.json` that has `"files": []` and only `references` | it checks nothing: `tsc -b` |
