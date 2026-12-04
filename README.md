# staffetta

*Staffetta* is Italian for "relay race".

staffetta is a Claude Code plugin that runs a [superpowers](https://github.com/obra/superpowers)
implementation plan as a relay of `claude -p` sessions driven by shell scripts. The scripts handle
preflight, preparation, implementation, checks, commit and review, one task after another. The
coordinator, which is your Claude Code session, only reads short lines and exit codes.

Most of a plan's Claude cost is the coordinator re-reading its own growing conversation on every
turn. Moving the work into scripts and one-shot sessions keeps that conversation small.

**Result on the reference plan:** the relay alone took the plan from **9.68 M to 4.6–5.1 M Claude
tokens** (two identical runs; 9.68 M is the original run's coordinator and sonnet
subagents, 10.53 M with its opus and haiku subagents). Optionally, a local model served by Ollama can be one of the runners.
It saved maybe another 10% on the reference plan, but that is within the noise between two runs. See
[docs/results.md](docs/results.md).

## Requirements

- [Claude Code](https://docs.claude.com/en/docs/claude-code).
- The superpowers plugin. Tested with superpowers 7.0.2: the scripts use the templates of its
  subagent-driven-development skill from the plugin cache.
- bash, git, python3, curl, `timeout` (GNU coreutils; on macOS `brew install coreutils`) and [ripgrep](https://github.com/BurntSushi/ripgrep) (`rg`, used by the
  pipeline preparer).
- Optional: a machine running [Ollama](https://ollama.com), for the local model. See
  [docs/local-host.md](docs/local-host.md).

## Install

```
/plugin marketplace add lcastelnovo/staffetta
/plugin install staffetta@staffetta
```

## Usage

Write a plan with superpowers (brainstorming, then writing-plans). Then open a **new** session,
because a coordinator that starts with the brainstorming in its context pays for it on every turn:

```
/model sonnet
execute the plan docs/superpowers/plans/<plan>.md with staffetta
```

The skill starts the plan, runs the preflight and launches the chain in the background. It stops
only when a decision is yours: an exception, a failed fix loop, stray files before a commit. At the
end it runs a final review of the branch. The ledger (`.superpowers/sdd/<plan>/progress.md` in the
worktree) has a token line for each task and one for the whole plan.

## Configuration

Settings are shell assignments, read from the environment first, then from the plan's `plan.env`,
then from `~/.config/staffetta/config.env` (or `$STAFFETTA_CONFIG`). Nothing is required: by
default the local model is off and every task goes to Claude.

| Variable | Default | Meaning |
|---|---|---|
| `STAFFETTA_LOCAL` | `off` | `on` sends implementation to the local model when its host is free |
| `STAFFETTA_OLLAMA_URL` | none | Ollama's URL, e.g. `http://gpu-box.local:11434` (required when on) |
| `STAFFETTA_MODEL` | none | the Ollama model (required when on) |
| `STAFFETTA_PREPARER` | `claude` | who writes a local task's context: `claude`, `local` or `pipeline` |
| `STAFFETTA_HOST_STATUS_CMD` | none | prints `free`, `busy` or `off`; without it, Ollama answering means `free` |
| `STAFFETTA_HOST_WAKE_CMD` | none | switches the host on (e.g. Wake-on-LAN) |
| `STAFFETTA_WAKE_SECONDS` | `180` | how long to wait for Ollama after the wake command |
| `STAFFETTA_HOST_ALWAYS` | `0` | `1` treats a busy host as free |
| `STAFFETTA_CONTEXT` | `65536` | the context window declared to Claude Code; must match the host's |
| `STAFFETTA_LOCAL_MINUTES` | `30` | time cap of one local implementation |
| `STAFFETTA_MODEL_PREPARER`, `_IMPLEMENTER`, `_REVIEW` | `sonnet` | Claude models of the `claude -p` sessions |
| `STAFFETTA_MODEL_REVIEW_DESIGN`, `_FINAL_REVIEW` | `opus` | review of design exceptions, final review |

The full list, with the stall thresholds and the other caps, is in
[SKILL.md](plugins/staffetta/skills/staffetta/SKILL.md).

## Docs

- [docs/results.md](docs/results.md): what was measured and what it showed.
- [docs/local-host.md](docs/local-host.md): setting up a host for the local model.
- [docs/measuring.md](docs/measuring.md): how to measure your own plans.
- [CONTRIBUTING.md](CONTRIBUTING.md): tests, and how to propose a change with measurements.

## License

MIT. See [LICENSE](LICENSE).
