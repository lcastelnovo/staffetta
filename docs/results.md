# Results

What was measured: the Claude tokens of a whole plan, coordinator included, counted with
`count-tokens.py` (from the session transcripts and from the final JSON of every `claude -p`
session). The reference plan is a 12-task Rails API + Flutter plan. The preflight splits some tasks,
so the runs had 14 to 16 tasks. Every replay started from the same commit, with a fresh worktree and
a fresh test database.

Token figures are in millions (M). Opus and sonnet tokens do not cost the same, so where a total
adds them up, the two parts are shown too.

Each run was done once, except the all-Claude reference, which was done twice. Read the differences
with the variance section in mind.

## The coordinator's cost is about turns × context

The plan's original run used an opus coordinator in a long session. It made 168 turns and started
from 189805 tokens of context. On average it re-read 306935 tokens per turn: 51565197 tokens of cache
read against 90498 tokens of output.

| | Original run | New sonnet session | Coordinator that does not read code or the plan |
|---|---|---|---|
| Coordinator | 5.49 M opus | 4.14 M sonnet | 2.30 M sonnet |
| Coordinator turns | 168 | 148 | 160 |
| Coordinator context | 189805 at the first turn | 28740 at the first turn, 317405 at the last | 66k→175k |

The new session started small but grew. Subagent results, the prompts the coordinator wrote for 33
subagents, Bash output and the whole plan read twice filled it. Every early character is re-read on
every later turn. With prompts written to files by scripts and answers of 3–4 lines, the context
grew by 5k, 7k and 4k tokens per task instead of 17k, 11k and 12k.

Interpretation: the number of turns and the size of the context drive the cost, more than the work
itself.

## The chain of `claude -p` sessions

The chain (`run-chain.sh` / `task-cycle.sh`) runs preparer, implementer and review as `claude -p`
sessions. The coordinator gets one exit code per task.

| | Coordinator in the conversation | The chain |
|---|---|---|
| Coordinator | 2.30 M sonnet, 160 turns | 0.37 M sonnet, 33 turns |
| Coordinator context | 66k→175k | 41k→86k |
| Sonnet in all | 8.16 M | 5.26 M (0.37 + 0.20 + 4.69) |

In 13 tasks out of 15 the coordinator spent nothing.

The headline, on the reference plan:
- **Original run:** coordinator 5.49 M opus + sonnet subagents 4.19 M = 9.68 M. With the opus
  subagents (0.74 M) and the haiku subagents (0.11 M) it is 10.53 M. That run used an older version
  of the skill, which also sent tasks 1, 2 and 4 to the local model.
- **The chain, everything on Claude:** 5.11 M (4.41 M sonnet + 0.70 M opus), in about 51 minutes.

Interpretation: most of the saving comes from the chain, not from the local model.

## Reduced tool set for the `claude -p` sessions

With the default flags a `claude -p` session started from 26796 tokens of context: 163 tools, 22 MCP
connectors and the skills. With the basic tools only and `--strict-mcp-config` it starts from 9368, and
from 17163 if it keeps ToolSearch, Skill and the project's MCP servers. With `--tools` but without
`--strict-mcp-config` it goes up to 125341, because the MCP schemas are no longer loaded on demand.

Now reviews get the basic tools only. Preflight, preparers and implementers also get ToolSearch,
Skill and the project's MCP servers.

| | Before | Reduced tools |
|---|---|---|
| Reviews of 5 tasks, measured alone | 0.34 M | 0.19 M (same verdicts) |
| One review on the whole plan, on average | 0.069 M | 0.044 M |
| Average context per turn | 41.6k | 27.9k |
| Sonnet on the whole plan | 5.26 M | 5.18 M |

The preparers did not move: 2.18 M against 2.17 M on the same 11 tasks. Their cost is in the turns
spent reading code.

Interpretation: each review costs about 35% less, but the plan total barely moves.

## A haiku review did not help

The first reviews of 7 local tasks were redone with haiku on the saved review packages. Haiku found
the same two bugs as sonnet and approved the same five tasks. On one task it found one Important,
where sonnet found two in each of two runs.

Haiku used more turns and more tokens: 0.94 M on the 7 tasks against 0.53 M for sonnet. At list
price, about a third of sonnet per token, that is about 0.31 M equivalent: a saving of about 0.2 M on
a plan of over 5 M.

Interpretation: a small saving for a slightly less careful review.

## Claude preparer, local preparer, pipeline

`STAFFETTA_PREPARER` picks who writes the context for a local task.

| | All Claude | Claude preparer | Local preparer | Pipeline preparer |
|---|---|---|---|---|
| Sonnet | 4.41 M | 5.18 M | 3.23 M | 3.37 M |
| Opus | 0.70 M | 0.58 M | 1.06 M | 1.49 M |
| Sonnet + opus | 5.11 M | | 4.29 M | 4.86 M |
| Duration | about 51 min | about 106 min | about 229 min | about 206 min |
| Local preparations that succeeded | — | — | 5 of 9 | 10 of 10 |

- **Claude preparer:** preparers and implementers together cost 3.31 M (2.82 + 0.49), against 2.42 M
  for the Claude implementers alone. The preparer costs more than the Claude implementer it replaces.
- **Local preparer:** on the 4 tasks the local model prepared and implemented, Claude spent 0.33 M
  against 1.00 M (−67%). On the whole plan: −27% sonnet, +51% opus. Two preparations failed on the
  4000-token output cap. The 9 preparations took 7361 s on the host, 4712.6 s of it prefill.
- **Pipeline preparer:** a script builds the package (stack, candidate files, signature map). The
  model then writes one section per call. On three tasks the preparations went from 4428 s to 764 s,
  with 31 requests instead of 386, and prefill went from 57% to 24% of the time. On the whole plan the
  preparations took 2473 s against 7361 s. On the 5 tasks the local model closed alone, Claude spent
  0.30 M against 0.94 M (−68%). Three implementations (tasks 2, 4, 9) still timed out at 20 minutes.

Interpretation: the local model saves Claude tokens only when Claude does not write its context;
the pipeline made the local preparation reliable, and the bottleneck moved to implementation.

## The touch-ups replay

Four changes before this replay:
- the background Bash timeout for the chain went from 3600000 to 7200000 ms (the chain had been
  killed at 60 minutes);
- `schema.rb` lines that `db:migrate` rewrites only in casts are restored after the checks;
- the `RAILS_ENV=test` form of rails and rake commands is in the permissions;
- the cap of a local implementation went from 20 to 30 minutes.

Result: 4.08 M (3.01 M sonnet + 1.07 M opus), about 182 minutes. The local model closed 6 tasks
alone. Final review: 0 Critical, 1 Important. Preparations: 10 of 10 in 2084 s. Two tasks still timed
out at 30 minutes, with 3 compactions each: together 3600 s of about 6070 s of implementations.

Interpretation: the fixes removed the failures around the model, but a longer cap did not save the
tasks where the model goes round in circles (library sources, the same failing test).

## The stall detector

The sentinel (`sentinel.py`) got a stall detector. It stops a local launch after 25 actions outside
the repo, 12 failed test runs in a row or 35 test runs. The task then goes to Claude.

Result: 4.03 M (3.19 M sonnet + 0.84 M opus). Final review: 0 Critical, 3 Important. About 249
minutes, 52 of them stopped on one task. The local model closed 5 tasks alone and did most of 2
more. One task was stopped for "25 actions outside the repo", reading library sources; Claude closed
it with 0.34 M.

Against the all-Claude reference (5.11 M) that is 1.08 M less (5.11 − 4.03), about 21%, for about
four hours of host time instead of 51 minutes.

Interpretation: the stall detector stops launches that are lost before the cap, but the gain over
the touch-ups replay is only 0.05 M (4.08 − 4.03).

## A prepared context for a Claude implementer was worse

Three of the most expensive tasks went to a Claude implementer, one launch per variant: with no
context, with the pipeline's context, and with the script's package only.

| | No context | Pipeline context | Package only |
|---|---|---|---|
| Claude tokens on the 3 tasks | 0.75 M | 0.99 M (+32%) | 0.93 M (+24%) |
| Implementer turns | 59 | 68 | 65 |
| Average context per turn | 36.1k | 51.2k | 46.4k |

The turns do not go down. The pipeline's contexts weighed 78301, 62842 and 62481 bytes, and they are
re-read on every turn.

The same three tasks had cost 1.15 M in the all-Claude reference, with identical prompts. The same
task, redone the same way, can cost 35–45% more or less.

Interpretation: giving a Claude implementer a prepared context made things worse; Claude needs only
the brief.

## Variance between two identical all-Claude runs

The all-Claude reference was run a second time: same commit, same prompts, local model not used.

| | All Claude, run 1 | All Claude, run 2 | Touch-ups (local) | Stall detector (local) |
|---|---|---|---|---|
| Sonnet | 4.41 M | 3.80 M | 3.01 M | 3.19 M |
| Opus | 0.70 M | 0.77 M | 1.07 M | 0.84 M |
| Sonnet + opus | 5.11 M | 4.57 M | 4.08 M | 4.03 M |
| Claude fix loop rounds | 6 | 3 | | |

- The two identical runs are 0.54 M apart (5.11 − 4.57), −11%. Most of it is fewer fix loop rounds,
  a shorter preflight (0.38 → 0.21 M) and no final fix wave. The average context per turn was the
  same (25.0k and 26.5k).
- Per task: −35%, −39% and +54% on three tasks, depending on whether the first review passes. Tasks
  with no fix loop in either run cost the same within 10%.
- The local runs (4.03 M and 4.08 M) are below both all-Claude runs: −12% and −11% from the second
  run, −21% and −20% from the first.
- But the distance from the cheaper all-Claude run (about 0.5 M) is the same as the distance between
  the two all-Claude runs (0.54 M). With two runs per side there are no statistics.
- The saving is stable only on the tasks the local model closes alone: 0.75 M in the second
  all-Claude run against 0.25 M with the stall detector.

Interpretation: the local model's advantage cannot be told apart from noise. Maybe 10% less, maybe
nothing, for 4–5 times the time.

## Local models and hardware

The host is a consumer GPU with 16 GB of VRAM and 32 GB of system RAM. One task runs at a time.

**The model.** Qwen3.8-27B GSQ-RCO IQ3_S with MTP, as the Ollama tag `qwen3.8-gsq:iq3s-mtp-coding`
(created locally from the GGUF; see [local-host.md](local-host.md)).
- With the image projector it does not fit: 58/65 layers on the GPU, 16.8 tok/s. Without it, 64/65
  layers, 30.7 tok/s.
- With MTP and a q8_0 context cache it fits at 64k: generation 61.3–62.0 tok/s, against 32.3–32.5
  tok/s without MTP.
- On a Rails task, over 7 launches per side: median 158 s with q8_0 + MTP, 275 s with f16 and no
  MTP.

**Reasoning off and a declared window were the biggest levers.** Claude Code treats Ollama models as
Claude models. It asks for adaptive reasoning with high effort and, not knowing the model's name,
assumes a 1-million-token window and never compacts. With the window declared at 65536 and reasoning
switched off by a proxy, a small Rails task went from two failed 20-minute attempts to 3–9 minutes
with green tests. With reasoning on, a requirement written in words was understood once in two, at
about ten times the time (979 s against 74–108 s).

**Compactions.** With 16000 tokens reserved for output, compaction started at about 36.5k tokens.
Each one took about 2.5 to 5 minutes. With 4000 reserved, the compactions came at 48736 and 49058
tokens.

**The prefill dominates on this GPU.** With the local preparer the host worked about 157 minutes,
5729 s of it prefill and 3298 s generation, even with 96–97% of tokens read from the cache. With a GPU
4 times faster in prefill and generation, the host work would drop to about 44 minutes (estimate).
Failed preparations and Claude tokens would not change.

**Where the local model fails.** Two tasks of the reference plan timed out in most runs, even at 30
minutes: the model spent its time in library sources and in a loop on the same test. On requirements
written in words it can be wrong and declare itself done. The review after each task is necessary.

### A .NET app (backend and Angular frontend, 4 tasks)

The first test, a small real feature. Claude alone did it in 363 s.

| | Model time | Tasks to redo |
|---|---|---|
| `qwen3.6:35b-a3b-coding` | 799 s | 1 of 4 |
| `qwen3.6:35b-a3b` | 924 s | 1 of 4 |
| `gpt-oss:20b` | 2404 s | 2 of 4 |
| `bonsai-2:27b` | 7991 s | 3 of 4 |

- With a plan written by superpowers instead of by hand, `qwen3.6:35b-a3b-coding` got 4 tasks out of
  4 right at the first attempt, but in 2182 s instead of 799 s.
- Through the whole skill flow, `gpt-oss:20b` did the 4 tasks in 1702 s with no Claude intervention.
  `gemma4:12b` and `gemma4:26b-a4b-it-qat` each needed Claude to finish task 1.
- `gpt-oss:20b` is the fastest at generating (95.9 tok/s on a short prompt, against 68.5 for
  `qwen3.6:35b-a3b` and 41.8 for `bonsai-2:27b`). In the hand-written plan it also introduced an SQL
  bug the build does not see and declared a build it never ran.

Interpretation: on a small repo with small tasks the flow works with several models; speed does not
predict the result.

### A Rails app (API and React frontend)

A real plan already executed, redone by the local models.
- On the whole plan no model was usable: `gpt-oss:20b`, `qwen3.6:35b-a3b-coding` and `gemma4:12b`
  all failed task 1 beyond a 40-minute cap.
- Aider and OpenCode with qwen did not do better than Claude Code.
- Qwen3.8-27B GSQ-RCO did the small task three times out of three in 200, 246 and 286 s, all approved
  by the review. It did the hard task in 1455 s with the full suite green and one Important.

Interpretation: on a large repo the size of the task relative to the repo decides; the choice of
model comes after.

## Open experiments

- **Preflight without exceptions or splitting when the local model is off.** With everything on
  Claude, the routing work of the preflight has no use. In the two all-Claude runs the preflight cost
  0.38 M and 0.21 M.
- **3–4 runs per side to settle the local model's value.** Two runs per side cannot separate an
  effect of about 0.5 M from noise.
- **A larger local model.** 64 GB of system RAM would open MoE models of about 100B. A faster GPU
  would mostly cut the host time, not the Claude tokens.
