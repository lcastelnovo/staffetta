#!/usr/bin/env python3
"""Proxy between Claude Code and Ollama, started by implement-local.sh for every launch.

Why it is needed: Claude Code sends `thinking: {"type": "adaptive"}` (and without the field Ollama
makes qwen reason anyway). Reasoning at every step made the tasks 5-10 times slower. With
NO_THINK=1 the proxy rewrites the field to {"type": "disabled"}, the only value Ollama respects for
qwen (gpt-oss reasons anyway: tune it with CLAUDE_CODE_EFFORT_LEVEL).

Forwards everything to $UPSTREAM_URL (e.g. http://gpu-box:11434) streaming, and writes to LOG one
JSON line per request (model, thinking, bytes, seconds to the first byte and in total).
Usage: NO_THINK=1 UPSTREAM_URL=http://gpu-box:11434 LOG=/path.jsonl python3 -I ollama-proxy.py <port>
"""
import http.client, http.server, json, os, sys, time
from urllib.parse import urlsplit

UPSTREAM = urlsplit(os.environ.get("UPSTREAM_URL", "http://127.0.0.1:11434"))
NO_THINK = os.environ.get("NO_THINK") == "1"
LOG = os.environ.get("LOG", "/dev/null")


def connect():
    cls = http.client.HTTPSConnection if UPSTREAM.scheme == "https" else http.client.HTTPConnection
    return cls(UPSTREAM.hostname, UPSTREAM.port or (443 if UPSTREAM.scheme == "https" else 11434), timeout=3600)


class Proxy(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.0"  # no chunked encoding towards the client: the connection closes at the end

    def _forward(self, method):
        n = int(self.headers.get("content-length") or 0)
        body = self.rfile.read(n) if n else b""
        info = {"t": time.strftime("%H:%M:%S"), "path": self.path, "bytes": len(body)}
        if method == "POST" and self.path.startswith("/v1/messages") and body:
            try:
                d = json.loads(body)
                info["model"] = d.get("model")
                if NO_THINK:
                    d["thinking"] = {"type": "disabled"}
                    body = json.dumps(d).encode()
                info["thinking"] = d.get("thinking")
            except ValueError as e:  # not JSON: pass it as it is
                info["error"] = str(e)
        headers = {k: v for k, v in self.headers.items() if k.lower() not in ("host", "content-length", "connection")}
        headers["Content-Length"] = str(len(body))
        t0 = time.time()
        conn = connect()
        conn.request(method, (UPSTREAM.path.rstrip("/") or "") + self.path, body=body or None, headers=headers)
        r = conn.getresponse()
        self.send_response(r.status)
        for k, v in r.getheaders():
            if k.lower() not in ("transfer-encoding", "connection", "content-length"):
                self.send_header(k, v)
        self.end_headers()
        first = None
        while True:
            chunk = r.read1(65536)
            if not chunk:
                break
            if first is None:
                first = time.time() - t0
            self.wfile.write(chunk)
            self.wfile.flush()
        conn.close()
        info.update(status=r.status, first_byte_s=round(first or 0, 2), total_s=round(time.time() - t0, 2))
        with open(LOG, "a") as f:
            f.write(json.dumps(info) + "\n")

    def do_POST(self):
        self._forward("POST")

    def do_GET(self):
        self._forward("GET")

    def do_HEAD(self):
        self._forward("HEAD")

    def log_message(self, *a):
        pass


if __name__ == "__main__":
    http.server.ThreadingHTTPServer(("127.0.0.1", int(sys.argv[1])), Proxy).serve_forever()
