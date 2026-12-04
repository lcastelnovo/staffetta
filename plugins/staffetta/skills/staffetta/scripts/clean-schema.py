#!/usr/bin/env python3
"""Removes from db/schema.rb the noise that `db:migrate` puts back at every round of checks.

With a Postgres newer than the one that wrote the schema, the dump rewrites the check constraints
with different casts (`'a'::character varying` becomes `'a'::character varying::text`,
`ARRAY[...]::text[]` becomes `ARRAY[...]`). The review asks to remove the noise, the implementer
removes it, the checks put it back: a fix loop that never ends.

For every `db/schema.rb` of the worktree that differs from the given revision: a line that is not
literally in the revision, but matches one of its lines up to the casts (`::text`,
`::character varying`, `[]`, spaces), goes back to how it was. A constraint that really changed
(different values) stays as it is.

Usage: clean-schema.py <worktree> <revision>
Prints the cleaned files and how many lines (nothing if there was no noise). Always exits 0, except on bad arguments.
"""
import re
import subprocess
import sys


def normal(line):
    r = re.sub(r"::(text|character varying|bpchar)(\[\])?", "", line)
    return re.sub(r"\s+", "", r)


def main():
    if len(sys.argv) != 3:
        print(__doc__.strip().splitlines()[-2], file=sys.stderr)
        sys.exit(2)
    wt, rev = sys.argv[1], sys.argv[2]
    paths = subprocess.run(["git", "-C", wt, "diff", "--name-only", rev, "--", "*db/schema.rb"],
                           capture_output=True, text=True).stdout.split()
    for path in paths:
        before = subprocess.run(["git", "-C", wt, "show", f"{rev}:{path}"], capture_output=True, text=True)
        if before.returncode != 0:
            continue  # new file: nothing to restore
        old = before.stdout.splitlines()
        exact = set(old)
        by_shape = {}
        for v in old:
            if "::" in v:
                by_shape.setdefault(normal(v), v)
        try:
            with open(f"{wt}/{path}") as f:
                text = f.read()
        except FileNotFoundError:
            continue
        lines = text.splitlines()
        n = 0
        for i, r in enumerate(lines):
            if r in exact or "::" not in r:
                continue
            v = by_shape.get(normal(r))
            if v is not None:
                lines[i] = v
                n += 1
        if n:
            with open(f"{wt}/{path}", "w") as f:
                f.write("\n".join(lines) + ("\n" if text.endswith("\n") else ""))
            print(f"{path}: {n} noise lines restored")


if __name__ == "__main__":
    main()
