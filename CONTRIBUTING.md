# Contributing

staffetta exists to find cheaper ways to run a plan with Claude. Better ideas are welcome, and
measurements are the most useful kind of contribution.

## Before a pull request

Run the tests. They use a fake repo, a fake `claude` and a fake Ollama, so they need no local host
and spend no tokens:

```
for t in plugins/staffetta/skills/staffetta/tests/test-*.sh; do bash "$t" || echo "FAILED $t"; done
```

Every test must print `OK <name>`. Do not run them while a plan is using the plugin from the same
folder.

If you change `SKILL.md` or a manifest, also run `claude plugin validate .`.

## Proposing a change with measurements

A change that claims to save tokens needs numbers:

- **One variable per experiment.** Change one thing, such as a preparer, a prompt, a model or a
  cap, and keep everything else the same.
- **The same plan from the same commit**, replayed as [docs/measuring.md](docs/measuring.md)
  describes, with 3–4 runs per side. Two identical runs can differ by about 10%.
- **Share token lines, not project data.** Put the ledger's token lines and `Local measure` lines
  in the pull request, with the coordinator model, the local model and the hardware. Leave out
  project names, paths, code and anything else that identifies the project.

## Style

- Scripts are bash and python3, with no dependencies beyond the ones in the README.
- Every script starts with a comment that says what it does, how to call it and what its exit
  codes mean.
- Ledger lines and messages are short and in English, because the coordinator reads them.
