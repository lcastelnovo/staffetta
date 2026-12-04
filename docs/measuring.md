# Measuring

The local model, or any other change to the relay, pays off only if Claude's **total** goes down,
coordinator included. staffetta writes the numbers you need while it runs.

## Where the numbers are

- **The ledger** (`<worktree>/.superpowers/sdd/<plan>/progress.md`):
  - after each task, a token line from `count-tokens.py`: tokens per model, coordinator turns, and
    the coordinator's context at the start and at the end of the task;
  - at the end of the plan, the `Plan:` line (`close-plan.sh`) for the whole plan;
  - after each launch on the local host, a `Local measure task N ...` line from `measure-local.py`:
    duration, requests, tokens read and written, prefill and generation time, output tok/s.
- **`<workspace>/claude-p/*.json`**: the final JSON of every `claude -p` session, with its usage per
  model. These sessions have no transcript; `count-tokens.py --headless` reads these files.
- **The measurement archive**, `$CLAUDE_CONFIG_DIR/staffetta/measurements/` (by default under
  `~/.claude`, or `$STAFFETTA_ARCHIVE`). Every ledger line also goes there, and `close-plan.sh` copies
  the ledger, `minor.md` and `preflight.md`. The archive survives the deletion of the workspace at the
  end of the plan.

To count a window by hand:

```
python3 <skill>/scripts/count-tokens.py --from 2026-01-10T09:00:00Z --to 2026-01-10T12:30:00Z \
  --project <folder the session started from> --headless <workspace>/claude-p
```

"weight" in its output is equivalent input tokens of the same model: input + 1.25 × cache written +
0.1 × cache read + 5 × output. Compare only lines of the same model.

## Replaying a plan

To compare two variants, run the same plan twice from the same commit:

1. Note the commit the plan started from (`Plan start:` and the first task's BASE in the ledger).
2. Make a fresh worktree at that commit for each run, and a fresh test database if the checks use
   one. Leftover state from a previous run changes what the model sees.
3. Start each run in a new session with the same coordinator model (`/model sonnet`).
4. Change one thing only: for example `STAFFETTA_LOCAL=off` against `on`, or one preparer against
   another.
5. Compare the `Plan:` lines, and the number of tasks that went to the local model.

## One run per side is not enough

Two identical all-Claude runs of the reference plan cost 4.57 M and 5.11 M tokens, about 10% apart.
The local model's measured advantage was of the same order. With one run per side you cannot tell
an effect of that size from noise: plan on 3–4 runs per side before drawing a conclusion. See
[results.md](results.md).

## Sharing measurements

Share the ledger's token lines and `Local measure` lines, with the variables you changed, the
coordinator model and the local model and hardware. Leave out project names, paths and code.
