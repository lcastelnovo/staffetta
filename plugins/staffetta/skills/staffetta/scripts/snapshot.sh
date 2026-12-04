#!/usr/bin/env bash
# Records the working tree in a "floating" commit without touching HEAD, branch or index, and prints
# its SHA. For repos where you do not commit (e.g. an AGENTS.md saying "no commits, not even local
# ones"): SDD wants BASE..HEAD for review-package, and here HEAD becomes the snapshot's SHA.
# Usage: snapshot.sh <worktree> <parent> <message>
#   <parent>: BASE for the first task, then the SHA of the previous task's snapshot.
# Honours .gitignore (master.key, .env and the like stay out). Write the SHA in the ledger: a
# floating commit is on no branch.
set -eu
W="$1"; PARENT="$2"; MESSAGE="$3"
INDEX="$(mktemp -u "${TMPDIR:-/tmp}/snapshot-index.XXXXXX")"
trap 'rm -f "$INDEX"' EXIT
cd "$W"
GIT_INDEX_FILE="$INDEX" git read-tree "$PARENT"
GIT_INDEX_FILE="$INDEX" git add -A .
TREE="$(GIT_INDEX_FILE="$INDEX" git write-tree)"
git commit-tree "$TREE" -p "$PARENT" -m "$MESSAGE"
