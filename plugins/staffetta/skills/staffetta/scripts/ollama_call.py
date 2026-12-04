"""Direct calls to Ollama's /api/chat API, for the pipeline preparation.

Every HTTP request appends a record to the log in ollama-proxy.py's format
(`<report>.proxy.jsonl`), so measure-local.py writes the measurement line as for the launches with
Claude Code: first_byte_s = load_duration + prompt_eval_duration, total_s = total_duration.
"""
import json
import time
import urllib.error
import urllib.request

CONTINUE = "Continue exactly where you stopped, without repeating anything."


class CallFailed(Exception):
    pass


def _post(url, body, log, model):
    data = json.dumps(body).encode()
    req = urllib.request.Request(url + "/api/chat", data=data, headers={"Content-Type": "application/json"})
    try:
        with urllib.request.urlopen(req, timeout=1800) as r:
            d = json.loads(r.read())
            status = r.status
    except (urllib.error.URLError, OSError, ValueError) as e:
        raise CallFailed(str(e)) from e
    ns = 1e9
    rec = {"t": time.strftime("%H:%M:%S"), "path": "/v1/messages", "bytes": len(data), "model": model,
           "status": status,
           "first_byte_s": round((d.get("load_duration", 0) + d.get("prompt_eval_duration", 0)) / ns, 3),
           "total_s": round(d.get("total_duration", 0) / ns, 3)}
    with open(log, "a", encoding="utf-8") as f:
        f.write(json.dumps(rec) + "\n")
    return d


def call(url, model, messages, log, num_predict=4000, num_ctx=65536, cont=True):
    """One answer of the model; a single continuation if it stops for length (if cont)."""
    start = time.time()
    body = {"model": model, "messages": messages, "stream": False, "think": False, "keep_alive": "5m",
            "options": {"num_predict": num_predict, "num_ctx": num_ctx}}
    d = _post(url, body, log, model)
    text = (d.get("message") or {}).get("content", "")
    pe, ev, reason = d.get("prompt_eval_count", 0), d.get("eval_count", 0), d.get("done_reason", "")
    if reason == "length" and cont:
        body["messages"] = messages + [{"role": "assistant", "content": text},
                                       {"role": "user", "content": CONTINUE}]
        d = _post(url, body, log, model)
        text += (d.get("message") or {}).get("content", "")
        pe += d.get("prompt_eval_count", 0)
        ev += d.get("eval_count", 0)
        reason = d.get("done_reason", "")
    return {"text": text, "done_reason": reason, "prompt_eval_count": pe, "eval_count": ev,
            "duration_s": time.time() - start}


def write_result(report, duration_s, input_tokens, output_tokens):
    """The final record measure-local.py reads from <report>.jsonl (duration and tokens)."""
    with open(report + ".jsonl", "w", encoding="utf-8") as f:
        f.write(json.dumps({"type": "result", "duration_ms": round(duration_s * 1000),
                            "usage": {"input_tokens": input_tokens, "cache_read_input_tokens": 0,
                                      "cache_creation_input_tokens": 0,
                                      "output_tokens": output_tokens}}) + "\n")
