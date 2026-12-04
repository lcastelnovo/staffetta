#!/usr/bin/env python3
"""Counts the Claude tokens spent in a time window: coordinator and subagents.

Usage:
  python3 count-tokens.py --from 2026-11-25T20:19:00Z [--to 2026-11-25T21:58:00Z]
                          [--project <folder the session started from>] [--session <file.jsonl>]

Reads the Claude Code transcripts: the coordinator's session (by default the most recent one in
~/.claude/projects/<project folder>/) and its subagents (<session>/subagents/*.jsonl). Only Claude
models count: the local model's launches go to Ollama and cost no Claude tokens.
A subagent counts if its first answer falls in the window.
With --headless <folder> it also counts the `claude -p` sessions launched by the scripts
(task-cycle.sh): they have no transcript (--no-session-persistence), but the final JSON of each one,
saved in the folder, has the usage per model (modelUsage). A session counts if its file was written
in the window.

"weight" = equivalent input tokens of the same model: input + 1.25 × cache written + 0.1 × cache
read + 5 × output. Compare only lines of the same model (opus costs more than sonnet).
Prints a summary line to copy into the ledger and the detail per subagent.
"""
import argparse
import glob
import json
import os
import sys
from datetime import datetime, timezone


def iso(s):
    """Accepts 2026-11-25T20:19:00Z, with or without Z/seconds; returns a UTC datetime."""
    s = s.strip().replace("Z", "+00:00")
    d = datetime.fromisoformat(s)
    return d if d.tzinfo else d.replace(tzinfo=timezone.utc)


def read(path, start, end):
    """Sums the usage per model of the answers in the window.

    Returns (prompt, first ts, {model: [in, cw, cr, out]}, [context of every turn, in order]).
    The context of a turn is input + cache written + cache read: what the model re-reads."""
    messages, prompt, first = {}, None, None
    with open(path, encoding="utf-8") as f:
        for line in f:
            try:
                d = json.loads(line)
            except ValueError:
                continue
            if prompt is None and d.get("type") == "user":
                c = d.get("message", {}).get("content")
                prompt = (c if isinstance(c, str) else json.dumps(c, ensure_ascii=False))[:70].replace("\n", " ")
            if d.get("type") != "assistant" or "timestamp" not in d:
                continue
            ts = iso(d["timestamp"])
            if not (start <= ts <= end):
                continue
            m = d.get("message", {})
            model = m.get("model", "")
            if not model.startswith("claude"):
                continue
            first = first or ts
            # A streamed answer appears on several lines with the same id: the last one counts.
            messages[m.get("id") or id(d)] = (model, m.get("usage") or {})
    totals, contexts = {}, []
    for model, u in messages.values():
        contexts.append(u.get("input_tokens", 0) + u.get("cache_creation_input_tokens", 0)
                        + u.get("cache_read_input_tokens", 0))
        t = totals.setdefault(model, [0, 0, 0, 0])
        t[0] += u.get("input_tokens", 0)
        t[1] += u.get("cache_creation_input_tokens", 0)
        t[2] += u.get("cache_read_input_tokens", 0)
        t[3] += u.get("output_tokens", 0)
    return prompt, first, totals, contexts


def weight(t):
    return t[0] + 1.25 * t[1] + 0.1 * t[2] + 5 * t[3]


def short(model):
    for name in ("opus", "sonnet", "haiku", "fable"):
        if name in model:
            return name
    return model


def add(dest, totals):
    for model, t in totals.items():
        d = dest.setdefault(model, [0, 0, 0, 0])
        for i in range(4):
            d[i] += t[i]


def fmt(totals):
    if not totals:
        return "0"
    return ", ".join(f"{weight(t) / 1e6:.2f} M {short(m)}" for m, t in sorted(totals.items()))


def main():
    p = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    p.add_argument("--from", dest="start", required=True, help="start of the window, ISO 8601 (UTC if no zone)")
    p.add_argument("--to", dest="end", help="end of the window (default: now)")
    p.add_argument("--project", default=os.getcwd(), help="folder the coordinator's session started from")
    p.add_argument("--session", help="coordinator transcript (.jsonl); default the project's most recent one")
    p.add_argument("--headless", help="folder with the final JSON of the scripts' claude -p sessions")
    args = p.parse_args()

    start = iso(args.start)
    end = iso(args.end) if args.end else datetime.now(timezone.utc)
    session = args.session
    if not session:
        base = os.environ.get("CLAUDE_CONFIG_DIR") or os.path.expanduser("~/.claude")
        folder = os.path.join(base, "projects", os.path.abspath(args.project).replace("/", "-").replace(".", "-"))
        candidates = glob.glob(os.path.join(folder, "*.jsonl"))
        if not candidates and not args.headless:
            sys.exit(f"no transcript in {folder}: pass --session")
        session = max(candidates, key=os.path.getmtime) if candidates else None

    coordinator, contexts, subagents, detail = {}, [], {}, []
    if session:
        _, _, coordinator, contexts = read(session, start, end)
    for path in sorted(glob.glob(os.path.join(session[:-len(".jsonl")], "subagents", "*.jsonl"))) if session else []:
        prompt, first, totals, _ = read(path, start, end)
        if totals:
            add(subagents, totals)
            detail.append((first, prompt, totals))

    scripts, script_detail = {}, []
    if args.headless and os.path.isdir(args.headless):
        for path in sorted(glob.glob(os.path.join(args.headless, "*.json"))):
            done = datetime.fromtimestamp(os.path.getmtime(path), timezone.utc)
            if not (start <= done <= end):
                continue
            try:
                with open(path, encoding="utf-8") as f:
                    usage = json.load(f).get("modelUsage") or {}
            except (ValueError, OSError):
                continue
            totals = {m: [u.get("inputTokens", 0), u.get("cacheCreationInputTokens", 0),
                          u.get("cacheReadInputTokens", 0), u.get("outputTokens", 0)]
                      for m, u in usage.items() if m.startswith("claude")}
            if totals:
                add(scripts, totals)
                script_detail.append((done, os.path.basename(path), totals))

    turns = (f" ({len(contexts)} turns, context {contexts[0] / 1000:.0f}k→{contexts[-1] / 1000:.0f}k)"
             if contexts else "")
    print(f"Claude tokens {start:%Y-%m-%dT%H:%MZ}–{end:%H:%MZ}: coordinator {fmt(coordinator)}{turns}; "
          f"subagents {fmt(subagents)} ({len(detail)})"
          + (f"; claude -p {fmt(scripts)} ({len(script_detail)})" if script_detail else ""))
    for first, prompt, totals in sorted(detail, key=lambda x: x[0]):
        print(f"  {first:%H:%M} {fmt(totals):>14}  {prompt}")
    for done, name, totals in script_detail:
        print(f"  {done:%H:%M} {fmt(totals):>14}  claude -p {name}")
    print(f"  (session: {session or 'no coordinator transcript'})")


if __name__ == "__main__":
    main()
