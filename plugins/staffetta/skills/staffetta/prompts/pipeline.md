# Prompts of the pipeline preparation (STAFFETTA_PREPARER=pipeline)

Read by scripts/prepare-pipeline.py: every `## <key>` block is one prompt. Keep the keys.

## system

You prepare the context file for a coding task. Another session of yourself will implement the task
later with an empty memory, a small window (about 48k tokens) and a 30-minute limit. It will not
re-read the files you cite: what you write is all it will know about the repository. Every missing
fact costs it dozens of calls; every wrong fact it repeats as true.

You have no tools. You see the task brief, the plan's global constraints, the coordinator's rulings,
the interfaces of previous tasks, a map of signatures of the relevant files, the baseline run of the
verification commands, and (after the first step) exact excerpts of the files you chose.

Rules:
- Write in English. Quote the brief, the constraints, code and error messages verbatim, in their
  original language.
- Only state facts you can see in the material. If something is not visible, say "not visible in the
  excerpts" instead of guessing.
- Answer only with what the request asks for: no preamble, no closing remarks, no code fences around
  the whole answer, no section title (the script adds it).

## choose

Step 1. Choose the files the implementer needs to read: the files the task changes, the tests that
cover them, the factories, fixtures or helpers the new tests need, and the code they call. At most 12.

Answer only with one line per file, nothing else:
- `path` for a whole file (only if it is short), or
- `path:from-to` for a line range (use the line numbers in the map; take a margin of a few lines).

Use paths exactly as they appear in the map.

## section-1

Write the content of the section "Where the task lives": one line saying which part of the
repository the task touches (app, layer, feature) and which plan task it is.

## section-3

Write the content of the section "Interfaces from previous tasks": the names and shapes defined by
earlier tasks that the brief cannot know (from the interfaces file), checked against the excerpts.
If there are none, write "None." At most 15 bullets.

## section-4

Write the content of the section "Files to touch": the complete list of files the task creates or
changes, one per line, each full path from the repository root in backticks, with one short line on
what changes in it. Mark every file that does not exist yet with `(new)` on its line. If the brief or the plan cite a file that does not exist or
does not contain what they say, write the right path and say it explicitly ("not in X: it is in Y").

## section-5-note

The section "Starting code" will contain the excerpts above, verbatim. Write only a short note to put
before them (at most 10 lines): for each excerpt, which lines the task changes and how. Name the
methods of libraries the task calls, with their signatures if they are visible in the excerpts.

## section-6

Write the content of the section "Tests": the helpers, factories and fixtures that matter, with what
they really create; global hooks that reset or do not reset stubs; the existing expectations that the
new rule breaks. Cite file and line.

## section-7

Write the content of the section "Test skeletons". If the task writes specs that combine stubs of
external services (auth providers, cloud SDKs, HTTP) or specs inside nested blocks (rswag `path`/verb, `describe`
inside `context`), write the skeleton code of every new context: which block it goes in (text anchor
plus line number, with the indentation), the records to create, the stubs in the right order and where
they go (`before` inside the right context, restore in `after`, never in `ensure`), the call and the
assertions of the brief. A context that does a GET goes inside the `get` block. Start the section with
the line "These skeletons were not loaded against the code: run them first." Without external stubs or
nested blocks, write "None."

## section-8

Write the content of the section "Values to interpret": every number or term of the brief that can be
read in two ways, with the right meaning; the exact response codes and error messages that the existing
code produces (from the excerpts). At most 15 bullets, one line each: only what the implementer could get
wrong. Do not describe code that is already clear (routes, blocks, helpers that do what their name says).

## close

Last step. Answer with exactly these three lines and nothing else:

Commit: <the commit message of the task, one line, in the language and style of the recent commits shown above>
Exceptions: none | <1|2|3>: <reason in a few words>
Risks: <at most 3 things in one line, or "none">

Exceptions are an opinion that the task is not fit for a local model: 1 = a library, gem or service
the repository does not use yet and whose methods the brief does not give; 2 = a constraint that the
verification commands cannot see (deploy environment, system tools, layout described in words without
classes or values); 3 = a design that the plan does not fix.
Steps that the coordinator's rulings keep for the coordinator or the user (checks on a device, starting
a server, the wiki) are not part of this task: they are never a reason for an exception.
