#!/usr/bin/env python3
"""Fake Ollama for the pipeline tests: answers /api/version and /api/chat.

Usage: fake-ollama.py <port>
The answer depends on FAKE_CASE and on the `KEY: <key>` line at the end of the last message
(choose, section-N, close). Every /api/chat call appends the key to FAKE_LOG, if set.
Fixed durations: load 0, prompt_eval 1 s, total 2 s; prompt_eval_count 1000, eval_count 100.
"""
import json
import os
import re
import sys
import time
from http.server import BaseHTTPRequestHandler, HTTPServer

CASE = os.environ.get("FAKE_CASE", "good")
LOG = os.environ.get("FAKE_LOG")
SEEN = {}
TOTAL = [0]


def answer(key, n):
    if CASE == "long":
        return ("part1 ", "length") if TOTAL[0] == 1 else ("part2", "stop")
    if key == "choose":
        if CASE == "secret-choice":
            return "secret.key\napi/app.rb", "stop"
        if CASE == "big-choice":
            return "api/big.rb\napi/app.rb", "stop"
        if CASE == "dirty-choice":
            return "../etc/passwd\nnonexistent.rb\nI would read the app file.", "stop"
        return "api/app.rb", "stop"
    if key == "close" and CASE == "bold":
        return "**Commit:** feat: line in app\n**Exceptions:** 3: design not fixed by the plan\n**Risks:** none", "stop"
    if key == "close" and CASE == "dash":
        return "Commit: feat: line in app\nExceptions: 2 - layout described in words\nRisks: none", "stop"
    if key == "close":
        exc = "3: design not fixed by the plan" if CASE == "exception" else "none"
        return f"Commit: feat: line in app\nExceptions: {exc}\nRisks: none", "stop"
    if key == "section-4" and CASE == "section4-new":
        return ("- `api/new.rb` (new) - the new class\n- `api/app.rb:1-3` - one line more\n"
                "Note: `api/new.rb` is loaded by `api/app.rb`; `user.id` and `Report.find` stay."), "stop"
    if key == "section-4" and CASE == "section4-short":
        if n == 1:
            return ("- `api/missing.rb` - a long and useful description of what changes in this file, "
                    "with the method names and the lines to touch\n- `api/app.rb` - another useful line"), "stop"
        return "`api/app.rb`", "stop"
    if key == "section-8" and CASE == "eight-long":
        return "- value one\n- value two\n- value thr", "length"
    if CASE == "titles":
        if key == "section-4":
            return "Files to touch:\n\n- `api/app.rb` - one line more", "stop"
        if key == "section-6":
            return "## 6. Tests\n\nThe tests of the app.\n\nKEY: section-6", "stop"
    if key == "section-6" and (CASE == "always-empty" or (CASE == "empty-section" and n == 1)):
        return "", "stop"
    return f"Text written for {key}.", "stop"


class H(BaseHTTPRequestHandler):
    def log_message(self, *a):
        pass

    def send(self, obj):
        b = json.dumps(obj).encode()
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(b)))
        self.end_headers()
        self.wfile.write(b)

    def do_GET(self):
        self.send({"version": "fake"})

    def do_POST(self):
        d = json.loads(self.rfile.read(int(self.headers.get("Content-Length", 0))) or b"{}")
        last = (d.get("messages") or [{}])[-1].get("content", "")
        m = re.findall(r"^KEY: (\S+)", last, re.M)
        key = m[-1] if m else "?"
        SEEN[key] = SEEN.get(key, 0) + 1
        TOTAL[0] += 1
        if LOG:
            with open(LOG, "a") as f:
                f.write(key + "\n")
            if os.environ.get("FAKE_LOG_OPTS"):
                with open(os.environ["FAKE_LOG_OPTS"], "a") as f:
                    f.write(f"{key} {(d.get('options') or {}).get('num_predict')}\n")
        if CASE == "slow":
            time.sleep(10)
        text, reason = answer(key, SEEN[key])
        self.send({"model": d.get("model"), "message": {"role": "assistant", "content": text},
                   "done": True, "done_reason": reason, "load_duration": 0,
                   "prompt_eval_duration": 1_000_000_000, "eval_duration": 900_000_000,
                   "total_duration": 2_000_000_000, "prompt_eval_count": 1000, "eval_count": 100})
        if CASE == "ollama-down" and key == "choose":
            self.wfile.flush()
            os._exit(0)


if __name__ == "__main__":
    HTTPServer(("127.0.0.1", int(sys.argv[1])), H).serve_forever()
