#!/usr/bin/env python3
"""Pipeline preparation of a local task (STAFFETTA_PREPARER=pipeline). Launched by prepare-pipeline.sh.

Usage: prepare-pipeline.py <N>
Environment: WS, WT (from load_plan), STAFFETTA_OLLAMA_URL, STAFFETTA_MODEL, STAFFETTA_CONTEXT,
STAFFETTA_OUTPUT.

Steps: package built without a model (context-pack.py) and baseline of the checks; one call to
choose the files; one call per section (2 and 9 from the script, 5 = excerpts + note); one retry for
sections that are empty or cite paths that do not exist; one closing call (commit, exceptions, risks).
Prompts in prompts/pipeline.md. Every call goes to the log <report>.proxy.jsonl (ollama_call.py).

Exit: 0 ready, 2 incomplete context or not configured, 6 host or Ollama unreachable, 7 exception proposed.
The last stdout line says how it went.
"""
import importlib.util
import os
import re
import subprocess
import sys
import time

SCRIPTS = os.path.dirname(os.path.abspath(__file__))
SKILL = os.path.dirname(SCRIPTS)
sys.path.insert(0, SCRIPTS)
import ollama_call as oc  # noqa: E402

_spec = importlib.util.spec_from_file_location("context_pack", os.path.join(SCRIPTS, "context-pack.py"))
pk = importlib.util.module_from_spec(_spec)
_spec.loader.exec_module(pk)

TITLES = {1: "Where the task lives", 2: "Global constraints", 3: "Interfaces from previous tasks",
          4: "Files to touch", 5: "Starting code", 6: "Tests", 7: "Test skeletons",
          8: "Values to interpret", 9: "Verifications"}
FROM_MODEL = [1, 3, 4, 6, 7, 8]
# "List" sections: low output cap and no continuation, because the model tends to list everything
# (a section 8 once went round in circles for 7518 tokens); the truncated line is removed.
SHORT = {3: 1500, 8: 2000}
EXTENSIONS = {"rb", "erb", "rake", "dart", "ts", "tsx", "js", "jsx", "mjs", "py", "go", "rs", "java", "kt",
              "swift", "html", "scss", "css", "yml", "yaml", "json", "toml", "lock", "md", "sql", "sh",
              "arb", "xml", "gradle", "mod", "sum"}
MAX_FILES, MAX_FILE_LINES, EXCERPT_BUDGET = 12, 400, 24000
NOTE_9 = ("Before writing code, run these verifications once. The preparation could not run them "
          "after the task (only the baseline below). If `db:migrate` rewrites unrelated lines in "
          "`schema.rb`, keep only the lines of this task.")


def read(p):
    try:
        with open(p, encoding="utf-8", errors="replace") as f:
            return f.read()
    except OSError:
        return ""


def leave(rc, reason):
    print(f"pipeline preparation: {reason}")
    sys.exit(rc)


def prompt_blocks():
    blocks, key = {}, None
    for line in read(os.path.join(SKILL, "prompts", "pipeline.md")).splitlines():
        m = re.match(r"^## (\S+)\s*$", line)
        if m:
            key = m.group(1)
            blocks[key] = []
        elif key:
            blocks[key].append(line)
    return {k: "\n".join(v).strip() for k, v in blocks.items()}


def baseline(ws, wt, n):
    v = os.path.join(ws, f"task-{n}-checks.sh")
    if not os.path.exists(v):
        return None, "(no checks file)"
    try:
        r = subprocess.run(["bash", v], cwd=wt, capture_output=True, text=True, timeout=600,
                           stdin=subprocess.DEVNULL)
        tail = (r.stdout + r.stderr).strip().splitlines()[-15:]
        return r.returncode, "\n".join(tail)
    except subprocess.TimeoutExpired:
        return 124, "(timed out after 600 s)"


def tracked(wt):
    r = subprocess.run(["git", "ls-files", "-co", "--exclude-standard"], cwd=wt, capture_output=True, text=True,
                       stdin=subprocess.DEVNULL)
    return set(r.stdout.splitlines())


def choices(text, wt, candidates):
    """Valid `path` or `path:from-to` lines: inside the repo, not ignored by git (no master.key or .env),
    text under 200 KB. If there are none, the first candidates."""
    out, wt_real, ok = [], os.path.realpath(wt), tracked(wt)
    for line in text.splitlines():
        line = line.strip().strip("-*` ").strip()
        m = re.match(r"^([\w./@+-]+?)(?::(\d+)-(\d+))?$", line)
        if not m or ".." in m.group(1).split("/"):
            continue
        p = os.path.realpath(os.path.join(wt, m.group(1)))
        if not p.startswith(wt_real + os.sep) or not os.path.isfile(p):
            continue
        rel = os.path.relpath(p, wt_real)
        if rel not in ok or not pk.useful(wt_real, rel):
            continue
        start, end = (int(m.group(2)), int(m.group(3))) if m.group(2) else (None, None)
        if all(x[0] != rel or x[1] != start for x in out):
            out.append((rel, start, end))
        if len(out) >= MAX_FILES:
            break
    return out or [(c, None, None) for c in candidates[:6]]


def excerpts(wt, chosen):
    parts, chars = [], 0
    for rel, start, end in chosen:
        lines = read(os.path.join(wt, rel)).splitlines()
        start = max(1, start or 1)
        end = min(len(lines), end or len(lines), start + MAX_FILE_LINES - 1)
        if start > end:
            continue
        body = "\n".join(f"{i:5d}| {lines[i - 1][:300]}" for i in range(start, end + 1))
        block = f"### {rel} (lines {start}-{end} of {len(lines)})\n```\n{body}\n```"
        if chars + len(block) > EXCERPT_BUDGET * 4:
            continue
        parts.append(block)
        chars += len(block)
    return "\n\n".join(parts)


def cited_path(p):
    """The file path in a backtick token, without `:line`, `:from-to` or `#method`; None if it is not a file."""
    p = re.sub(r"(:\d+(-\d+)?|#\w+[?!]?)$", "", p.strip())
    if "/" not in p or p.startswith(("/", "http")):
        return None   # a name without a folder (report_spec.rb) or an identifier (user.id) is not checked
    ext = p.rsplit(".", 1)[-1] if "." in p.rsplit("/", 1)[-1] else ""
    return p if ext in EXTENSIONS else None


def section_problems(n, text, wt):
    if len(text.strip()) < 20:
        return "the section is empty or too short"
    if n == 4:
        new = {cited_path(p) for line in text.splitlines() if "(new)" in line
               for p in re.findall(r"`([^`\s]+)`", line)}
        bad = []
        for p in re.findall(r"`([^`\s]+)`", text):
            q = cited_path(p)
            if q and q not in new and q not in bad and not os.path.exists(os.path.join(wt, q)):
                bad.append(q)
        if bad:
            return ("these paths do not exist and are not marked (new): " + ", ".join(bad[:5]) +
                    ". Fix them or mark new files with (new).")
    return None


def clean_section(k, text):
    """Removes the section title repeated at the top and the `KEY:` lines copied from the prompt."""
    lines = [r for r in text.splitlines() if not re.match(r"^\s*KEY:\s*\S+\s*$", r)]
    title = re.escape(TITLES[k].lower())
    while lines and (not lines[0].strip() or re.match(
            rf"^[#*\s]*(\d+\.\s*)?{title}[*:\s]*$", lines[0].strip().lower())):
        lines.pop(0)
    return "\n".join(lines).strip()


def field(text, name):
    m = re.findall(rf"^[-*`\s]*{name}[*`]*\s*:[*`\s]*(.*)$", text, re.M | re.I)
    return m[-1].strip() if m else ""


def main():
    n = sys.argv[1]
    ws, wt = os.environ["WS"], os.environ["WT"]
    url = os.environ.get("STAFFETTA_OLLAMA_URL", "").rstrip("/")
    model = os.environ.get("STAFFETTA_MODEL", "")
    if not url:
        leave(2, "STAFFETTA_OLLAMA_URL is not set")
    if not model:
        leave(2, "STAFFETTA_MODEL is not set")
    output = int(os.environ.get("STAFFETTA_OUTPUT") or 4000)
    window = int(os.environ.get("STAFFETTA_CONTEXT") or 65536)
    report = os.path.join(ws, f"task-{n}-preparation.md")
    log_file = report + ".proxy.jsonl"
    context_out = os.path.join(ws, f"task-{n}-context.md")
    for f in (log_file, report + ".jsonl", context_out):
        if os.path.exists(f):
            os.remove(f)
    P = prompt_blocks()
    brief = read(os.path.join(ws, f"task-{n}-brief.md")).strip()
    constraints = read(os.path.join(ws, "constraints.md")).strip() or "(the plan has no global constraints)"
    rulings = "\n".join(r for r in read(os.path.join(ws, "progress.md")).splitlines() if "Ruling:" in r) or "none"
    interfaces = read(os.path.join(ws, "interfaces.md")).strip()
    checks = read(os.path.join(ws, f"task-{n}-checks.sh")).strip()
    log = subprocess.run(["git", "log", "--oneline", "-15"], cwd=wt, capture_output=True, text=True,
                         stdin=subprocess.DEVNULL).stdout.strip()

    start = time.time()
    tok = {"in": 0, "out": 0}
    entries = []

    def ask(key, base_text, extra="", cap=None):
        t0 = time.time()
        msg = [{"role": "system", "content": P["system"]},
               {"role": "user", "content": f"{base_text}\n\n---\n\n{P[key]}{extra}\n\nKEY: {key}"}]
        r = oc.call(url, model, msg, log_file, num_predict=min(cap or output, output), num_ctx=window,
                    cont=cap is None)
        tok["in"] += r["prompt_eval_count"]
        tok["out"] += r["eval_count"]
        text = r["text"]
        truncated = r["done_reason"] == "length" and cap is not None
        if truncated and "\n" in text.strip():
            text = text.strip().rsplit("\n", 1)[0]   # the last line is cut in half
        entries.append(f"- {key}: {time.time() - t0:.1f} s, {r['prompt_eval_count']} in, {r['eval_count']} out"
                       + (" (truncated at the cap)" if truncated else ""))
        return text.strip()

    try:
        pac = pk.package(wt, brief, interfaces)
        rc_base, tail_base = baseline(ws, wt, n)
        base = (f"# Task {n}\n\n## Brief (verbatim)\n\n{brief}\n\n## Global constraints of the plan (verbatim)\n\n"
                f"{constraints}\n\n## Rulings of the coordinator\n\n{rulings}\n\n## Interfaces from previous tasks\n\n"
                f"{interfaces or 'none'}\n\n## Recent commits\n\n{log}\n\n## Verification commands\n\n```\n{checks}\n```\n\n"
                f"## Baseline of the verifications (exit {rc_base})\n\n```\n{tail_base}\n```\n\n"
                f"## Map of the relevant files (signatures with line numbers)\n\n{pac['map'] or '(no candidate files found)'}")
        cand = pac["candidates"] + [os.path.join(d, "package.json") for d in pac["libraries"]["node"]]
        chosen = choices(ask("choose", base), wt, cand)
        exc = excerpts(wt, chosen)
        base2 = f"{base}\n\n## Excerpts of the chosen files\n\n{exc or '(none)'}"

        sections = {2: f"Constraints of the plan, verbatim:\n\n{constraints}\n\nRulings of the coordinator:\n\n{rulings}"}
        for k in FROM_MODEL:
            if k == 3 and not interfaces:
                sections[3] = "None: no previous task wrote interfaces."
                continue
            text = clean_section(k, ask(f"section-{k}", base2, cap=SHORT.get(k)))
            err = section_problems(k, text, wt)
            if err:
                retry = clean_section(k, ask(f"section-{k}", base2, f"\n\nYour previous answer was not "
                                             f"usable: {err} Write the section again.", cap=SHORT.get(k)))
                # A retry that still has problems or is less than half as long loses information (bare
                # paths instead of descriptions): the first one stays, if it is not empty.
                worse = section_problems(k, retry, wt) or len(retry) < len(text) / 2
                if not (worse and len(text) >= 20):
                    text = retry
            sections[k] = text
        note = clean_section(5, ask("section-5-note", base2))
        sections[5] = f"{note}\n\n{exc or '(no excerpts)'}"
        sections[9] = (f"{NOTE_9}\n\n```\n{checks or '(no verification commands)'}\n```\n\n"
                       f"Baseline before the task (exit {rc_base}), last lines:\n\n```\n{tail_base}\n```")
        closing = ask("close", base2)
    except oc.CallFailed as e:
        oc.write_result(report, time.time() - start, tok["in"], tok["out"])
        leave(6, f"local host unreachable ({str(e)[:80]})")

    # After the retry only the text counts: a wrong path in section 4 is found by the implementer.
    empty = [k for k in range(1, 10) if len(sections.get(k, "").strip()) < 20]
    oc.write_result(report, time.time() - start, tok["in"], tok["out"])
    with open(report, "w", encoding="utf-8") as f:
        f.write(f"# Pipeline preparation of task {n}\n\n- Launch outcome: success\n- Stack: {pac['stack']}\n"
                f"- Candidates: {len(pac['candidates'])}; chosen: {', '.join(s[0] for s in chosen)}\n"
                + "\n".join(entries) + f"\n\n## The model's report\n\n{closing}\n")
    if empty:
        leave(2, f"context with {len(empty)} empty sections ({', '.join(map(str, empty))})")

    with open(context_out, "w", encoding="utf-8") as f:
        for k in range(1, 10):
            f.write(f"## {k}. {TITLES[k]}\n\n{sections[k].strip()}\n\n")

    commit = field(closing, "Commit").strip("`\"' ")
    if not commit:
        t = re.sub(r"^#+\s*(Task\s+[^:]+:\s*)?", "", next((r for r in brief.splitlines() if r.startswith("#")), ""))
        commit = f"feat: {t[:100]}" if t else ""
    if commit:
        with open(os.path.join(ws, f"task-{n}-commit.txt"), "w", encoding="utf-8") as f:
            f.write(commit + "\n")

    if any(s[0] == "rails" for s in pac["stack"]):
        with open(os.path.join(ws, f"task-{n}-launch.env"), "w", encoding="utf-8") as f:
            f.write('TASK_PERMISSIONS="ruby:*,bundle exec ruby:*,bundle show:*"\n')
            if pac["libraries"]["gem_dirs"]:
                f.write(f'TASK_GEM_DIRS="{",".join(pac["libraries"]["gem_dirs"])}"\n')

    exc_field = field(closing, "Exceptions")
    risks = field(closing, "Risks") or "none"
    if rc_base == 127:
        risks = f"{risks}; a verification command does not exist (exit 127)"
    migration = re.search(r"db/migrate|migration", brief, re.I)
    touched = re.findall(r"`([^`\s]+)`", sections.get(4, "")) or [s[0] for s in chosen]
    m_exc = re.match(r"^([123])\s*[:\-–]\s*(.*)$", exc_field)
    exception = f"{m_exc.group(1)}: {m_exc.group(2)}"[:200] if m_exc else "none"
    os.makedirs(os.path.join(ws, "claude-p"), exist_ok=True)
    with open(os.path.join(ws, "claude-p", f"task-{n}-preparer.txt"), "w", encoding="utf-8") as f:
        f.write(f"Context: {context_out}\n"
                f"Files: {', '.join(dict.fromkeys(touched))[:200]}\n"
                f"Exceptions: {exception}\n"
                f"Checks: paths ok; schema: {'to be checked by the implementer' if migration else 'no migration'}; "
                f"skeletons: not loaded; verifications: baseline exit {rc_base}\n"
                f"Risks: {risks[:200]}\n")
    if m_exc:
        leave(7, f"the model proposes exception {m_exc.group(1)}: {m_exc.group(2)}")
    leave(0, "ready")


if __name__ == "__main__":
    main()
