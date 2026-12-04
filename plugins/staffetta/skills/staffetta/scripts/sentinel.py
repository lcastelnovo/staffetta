#!/usr/bin/env python3
"""Stops the local model when it repeats a command the permissions deny it.

Usage: sentinel.py <stream-json log> <pid to stop> <signal file> [threshold]

Reads the log while it grows. If the same Bash command is refused for lack of permission
`threshold` times (default 8), it writes the command to the signal file and kills the process: a
model left alone repeated one denied command hundreds of times until its time ran out.
It exits by itself when the process ends.

It also stops the model when it is stalling, with a line "stall: ..." in the signal file:
STAFFETTA_STALL_OUTSIDE actions outside the repo (default 25), STAFFETTA_STALL_FAILED failed test
runs in a row (12) or STAFFETTA_STALL_TESTS test runs in total (35). In the measured runs the
launches that finished had at most 6, 9 and 20; the ones that timed out had around 100 actions
outside the repo (library sources), or 14 failed test runs in a row and 51 runs.
The repo is SENTINEL_FOLDER (else the cwd).
"""
import json
import os
import re
import signal
import sys
import time

log, pid, signal_file = sys.argv[1], int(sys.argv[2]), sys.argv[3]
threshold = int(sys.argv[4]) if len(sys.argv) > 4 else 8
commands, refusals, pos = {}, {}, 0
FOLDER = os.path.realpath(os.environ.get("SENTINEL_FOLDER") or os.getcwd())
CAP_OUTSIDE = int(os.environ.get("STAFFETTA_STALL_OUTSIDE") or 25)
CAP_FAILED = int(os.environ.get("STAFFETTA_STALL_FAILED") or 12)
CAP_TESTS = int(os.environ.get("STAFFETTA_STALL_TESTS") or 35)
TEST = re.compile(r"\b(rspec|flutter test|pytest|go test|cargo test|npm (run )?test|ng test|vitest|jest|rails test|dotnet test)\b")
FAILED = re.compile(r"\b[1-9]\d* failures?\b|Some tests failed|\b[1-9]\d* failed\b|^FAILED|\bFAIL\b", re.M)
OUTSIDE_BASH = re.compile(r"(/\.asdf/|/\.pub-cache/|/\.rbenv/|/\.gem/|/node_modules/|/site-packages/|\bbundle (show|info)\b|\bgem (contents|which)\b)")
test_ids, stall = {}, {"outside": 0, "failed": 0, "tests": 0}


def stop(reason):
    with open(signal_file, "w", encoding="utf-8") as s:
        s.write(reason + "\n")
    for sig in (signal.SIGTERM, signal.SIGKILL):
        try:
            os.kill(pid, sig)
        except OSError:
            pass
        time.sleep(3)
    sys.exit(0)


def outside(name, inp):
    p = inp.get("file_path") or inp.get("path") or ""
    if p and os.path.isabs(p) and not os.path.realpath(p).startswith(FOLDER + os.sep):
        return True
    return name == "Bash" and bool(OUTSIDE_BASH.search(inp.get("command", "")))


def alive():
    try:
        os.kill(pid, 0)
        return True
    except OSError:
        return False


while alive():
    try:
        with open(log, encoding="utf-8", errors="replace") as f:
            f.seek(pos)
            lines = f.readlines()
            # a half-written line waits for the next pass
            if lines and not lines[-1].endswith("\n"):
                pos = f.tell() - len(lines[-1].encode("utf-8"))
                lines = lines[:-1]
            else:
                pos = f.tell()
    except OSError:
        lines = []
    for line in lines:
        try:
            d = json.loads(line)
        except ValueError:
            continue
        m = d.get("message") if isinstance(d, dict) else None
        cont = m.get("content") if isinstance(m, dict) else None
        if not isinstance(cont, list):
            continue
        for b in cont:
            if not isinstance(b, dict):
                continue
            if b.get("type") == "tool_use":
                inp = b.get("input") or {}
                if b.get("name") == "Bash":
                    commands[b.get("id")] = inp.get("command", "")
                    if TEST.search(inp.get("command", "")):
                        test_ids[b.get("id")] = True
                if outside(b.get("name"), inp):
                    stall["outside"] += 1
                    if stall["outside"] >= CAP_OUTSIDE:
                        stop(f"stall: {stall['outside']} actions outside the repo (library sources or system files)")
            if b.get("type") == "tool_result" and b.get("tool_use_id") in test_ids:
                text = b.get("content")
                text = text if isinstance(text, str) else json.dumps(text)
                stall["tests"] += 1
                stall["failed"] = stall["failed"] + 1 if (b.get("is_error") or FAILED.search(text)) else 0
                if stall["failed"] >= CAP_FAILED:
                    stop(f"stall: {stall['failed']} failed test runs in a row")
                if stall["tests"] >= CAP_TESTS:
                    stop(f"stall: {stall['tests']} test runs")
            if b.get("type") == "tool_result" and b.get("is_error"):
                t = b.get("content")
                t = t if isinstance(t, str) else json.dumps(t)
                if "requires approval" in t or "was blocked" in t:
                    c = commands.get(b.get("tool_use_id"), "?")
                    refusals[c] = refusals.get(c, 0) + 1
                    if refusals[c] >= threshold:
                        stop(f"{refusals[c]} times: {c}")
    time.sleep(2)
