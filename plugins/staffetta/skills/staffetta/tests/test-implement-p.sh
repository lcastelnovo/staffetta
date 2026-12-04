#!/usr/bin/env bash
# Test of implement-local.sh's -P option (ready-made prompt) and of its configuration checks. No host:
# STAFFETTA_OLLAMA_URL points to a closed port, so the launch stops with exit 3 after writing <report>.prompt.
set -u
HERE="$(cd "$(dirname "$0")/.." && pwd)"; I="$HERE/scripts/implement-local.sh"
T="$(mktemp -d)"; trap 'rm -rf "$T"' EXIT
export STAFFETTA_OLLAMA_URL=http://127.0.0.1:9 STAFFETTA_MODEL=fake STAFFETTA_LOCAL=on
git init -q "$T/repo"; printf 'hello {{FOLDER}}\n' > "$T/p.md"
FAIL=0
expect() { if [ "$2" = "$3" ]; then echo "ok $1"; else echo "FAIL $1 (got $2, expected $3)"; FAIL=1; fi; }

bash "$I" -C "$T/repo" -P "$T/p.md" -r "$T/r.md" >/dev/null 2>&1; expect "-P: host off" "$?" 3
cmp -s "$T/p.md" "$T/r.md.prompt"; expect "-P: prompt copied as it is" "$?" 0
bash "$I" -C "$T/repo" -P "$T/missing.md" -r "$T/r2.md" >/dev/null 2>&1; expect "-P on a missing file" "$?" 2
bash "$I" -C "$T/repo" -P "$T/p.md" -f "$T/p.md" -r "$T/r3.md" >/dev/null 2>&1; expect "-P with -f" "$?" 2
bash "$I" -C "$T/repo" -r "$T/r4.md" >/dev/null 2>&1; expect "neither -P nor -b" "$?" 2
OUT="$(STAFFETTA_MODEL= bash "$I" -C "$T/repo" -P "$T/p.md" -r "$T/r5.md" 2>&1)"; expect "no model: exit 2" "$?" 2
case "$OUT" in *"STAFFETTA_MODEL is not set"*) expect "no model: message" 0 0 ;; *) expect "no model: message" "$OUT" "STAFFETTA_MODEL is not set" ;; esac
OUT="$(STAFFETTA_OLLAMA_URL= bash "$I" -C "$T/repo" -P "$T/p.md" -r "$T/r6.md" 2>&1)"; expect "no URL: exit 2" "$?" 2
[ "$FAIL" = 0 ] && echo "OK test-implement-p" || exit 1
