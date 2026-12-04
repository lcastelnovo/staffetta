#!/usr/bin/env python3
"""One measurement line of a launch on the local host (implement-local.sh), for the ledger.

Usage: measure-local.py <report>   (reads <report>.jsonl and <report>.proxy.jsonl)

  duration D s, R requests, read L tokens (input I + cache C), written O tokens,
  prefill P s, generation G s, other A s, T tok/s output

prefill = sum of first_byte_s of the model requests (includes prompt processing),
generation = sum of (total_s - first_byte_s), other = duration - prefill - generation (the commands
run by the model: rspec, flutter test, ...). On different hardware prefill and generation change;
"other" depends on the machine running Claude Code and on the project.
"""
import json
import os
import sys


def lines(path):
    if not os.path.exists(path):
        return
    for l in open(path, encoding="utf-8", errors="replace"):
        try:
            d = json.loads(l)
        except ValueError:
            continue
        if isinstance(d, dict):
            yield d


def main():
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    report = sys.argv[1]
    proxy = report + ".proxy.jsonl"
    if not os.path.exists(proxy):
        print(f"no measurement (missing {proxy})")
        return
    res = None
    for d in lines(report + ".jsonl"):
        if d.get("type") == "result":
            res = d
    calls = [d for d in lines(proxy) if str(d.get("path", "")).startswith("/v1/messages")]
    prefill = sum(float(c.get("first_byte_s") or 0) for c in calls)
    gen = sum(float(c.get("total_s") or 0) - float(c.get("first_byte_s") or 0) for c in calls)
    u = (res or {}).get("usage") or {}
    if res and "duration_ms" in res:
        duration = round(res["duration_ms"] / 1000)
        d_txt, other = f"duration {duration} s", f"{duration - prefill - gen:.1f}"
    else:
        d_txt, other = "duration ?", "?"
    if u:
        i = u.get("input_tokens", 0)
        c = u.get("cache_read_input_tokens", 0) + u.get("cache_creation_input_tokens", 0)
        o = u.get("output_tokens", 0)
        read, i_t, c_t, o_t = str(i + c), str(i), str(c), str(o)
        tps = f"{o / gen:.1f}" if gen > 0 else "?"
    else:
        read = i_t = c_t = o_t = tps = "?"
    print(f"{d_txt}, {len(calls)} requests, read {read} tokens (input {i_t} + cache {c_t}), "
          f"written {o_t} tokens, prefill {prefill:.1f} s, generation {gen:.1f} s, other {other} s, "
          f"{tps} tok/s output")


if __name__ == "__main__":
    main()
