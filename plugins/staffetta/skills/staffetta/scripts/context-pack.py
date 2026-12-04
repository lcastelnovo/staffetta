#!/usr/bin/env python3
"""Context package of a task, built without a model (STAFFETTA_PREPARER=pipeline).

Usage: context-pack.py <repo> <brief.md> [--interfaces <file>]

Prints a JSON with:
  stack       [[name, relative root], ...]  rails, flutter, angular, react, fastapi, go, rust
  terms       terms of the brief (paths, identifiers, routes)
  candidates  files of the repo, most relevant first (at most 40)
  map         signatures of the candidates with line numbers (about 6k tokens)
  libraries   {"gem_dirs": [...], "node": [...]}  external libraries named in the brief

An unknown stack uses the generic profile: only the search for terms, no neighbours.
"""
import json
import os
import re
import subprocess
import sys

EXCLUDED = {"node_modules", "vendor", ".venv", "venv", "build", "dist", "target", ".git",
            ".superpowers", ".dart_tool", "coverage", "tmp", "log", ".angular", ".next", "__pycache__"}
LOCK = re.compile(r"(\.lock|-lock\.json|-lock\.yaml|lock\.yaml|go\.sum|\.min\.(js|css)|\.map)$")
MAX_BYTES = 200_000

# Extensions of the "neighbour" files per stack: files with the same name stem (see stem()).
NEIGHBOURS = {
    "rails": (".rb",), "flutter": (".dart",), "angular": (".ts", ".html", ".scss", ".css"),
    "react": (".tsx", ".ts", ".jsx", ".js"), "fastapi": (".py",), "go": (".go",), "rust": (".rs",),
}

SIGNATURES = {
    ".rb": r"^\s*(class|module|def|scope|has_many|has_one|belongs_to|validates|validate|before_action|resources?"
           r"|describe|context|it|path|get|post|put|patch|delete|let!?|before|after|subject|shared_examples"
           r"|factory|trait|namespace|resource|response)\b",
    ".py": r"^\s*(class|def|async def)\b|^\s*@(router|app)\.\w+",
    ".go": r"^(func|type)\b",
    ".rs": r"^\s*(pub(\([^)]*\))?\s+)?(async\s+)?(fn|struct|enum|trait|impl|mod|type)\b",
    ".ts": r"^\s*(export\s+)?(default\s+)?(abstract\s+)?(class|interface|type|enum|function|async function)\b"
           r"|^\s*export\s+const\b|^\s*@(Component|Injectable|Input|Output|NgModule|Directive|Pipe)\b"
           r"|^\s*(public\s+|private\s+|protected\s+|static\s+|async\s+|readonly\s+)*[a-zA-Z_]\w*\s*\([^)]*\)\s*(:\s*[^={]+)?\{\s*$",
    ".dart": r"^\s*(abstract\s+|sealed\s+|final\s+|base\s+)*(class|mixin|enum|extension|typedef)\b"
             r"|^\s*(static\s+|@override\s+)?(Future|Stream|void|Widget|bool|int|double|String|dynamic|[A-Z]\w*)(<[^>]*>)?\??\s+[a-zA-Z_]\w*\s*[({]"
             r"|^\s*(group|test|testWidgets|setUp|tearDown|setUpAll|tearDownAll)\(",
}
SIGNATURES[".tsx"] = SIGNATURES[".jsx"] = SIGNATURES[".js"] = SIGNATURES[".ts"]

COMMON_WORDS = {
    "this", "that", "with", "from", "into", "when", "then", "true", "false", "null", "none", "self",
    "task", "file", "test", "tests", "spec", "code", "data", "string", "number", "return", "class",
    "should", "must", "each", "after", "before", "where", "only", "also", "without", "every",
}


def read(path):
    with open(path, encoding="utf-8", errors="replace") as f:
        return f.read()


def detect_stack(repo):
    found = []
    for folder, dirs, files in os.walk(repo):
        rel = os.path.relpath(folder, repo)
        depth = 0 if rel == "." else rel.count(os.sep) + 1
        dirs[:] = [d for d in dirs if d not in EXCLUDED and not d.startswith(".")] if depth < 3 else []
        fs = set(files)

        def c(name):
            try:
                return read(os.path.join(folder, name))
            except OSError:
                return ""
        if "Gemfile" in fs and re.search(r"""gem\s+['"]rails['"]""", c("Gemfile")):
            found.append(["rails", rel])
        if "pubspec.yaml" in fs:
            found.append(["flutter", rel])
        if "angular.json" in fs:
            found.append(["angular", rel])
        elif "package.json" in fs:
            try:
                p = json.loads(c("package.json") or "{}")
            except ValueError:
                p = {}
            deps = {**p.get("dependencies", {}), **p.get("devDependencies", {})}
            if "react" in deps:
                found.append(["react", rel])
        py = [x for x in fs if x == "pyproject.toml" or re.match(r"requirements.*\.txt$", x)]
        if any(re.search(r"\bfastapi\b", c(x), re.I) for x in py):
            found.append(["fastapi", rel])
        if "go.mod" in fs:
            found.append(["go", rel])
        if "Cargo.toml" in fs:
            found.append(["rust", rel])
    # A workspace Cargo.toml and its crates: the highest root per stack is enough.
    kept = []
    for name, rel in sorted(found, key=lambda t: (t[1].count(os.sep), t[1])):
        if not any(n == name and (r == "." or rel.startswith(r + os.sep)) for n, r in kept):
            kept.append([name, rel])
    return sorted(kept, key=lambda t: (t[1], t[0]))


def terms_of(text):
    out = []

    def add(t):
        t = t.strip().strip(".,;:()[]{}'\"")
        if len(t) >= 4 and t.lower() not in COMMON_WORDS and t not in out:
            out.append(t)
    for b in re.findall(r"`([^`\n]+)`", text):
        if "/" in b and not b.startswith("/") and " " not in b:
            add(b)
            add(os.path.splitext(os.path.basename(b))[0])
        elif b.startswith("/"):
            add(b.split()[0] if " " not in b else b.split()[-1])
        else:
            for p in re.findall(r"[A-Za-z_][\w]*", b):
                add(p)
    for t in re.findall(r"\b[A-Z][a-z0-9]+(?:[A-Z][a-z0-9]*)+\b", text):
        add(t)
    for t in re.findall(r"\b[a-z][a-z0-9]*(?:_[a-z0-9]+)+\b", text):
        add(t)
    for t in re.findall(r"(?<![\w.])/[a-z][\w{}:-]*(?:/[\w{}:-]+)+", text):
        add(t)
    return out[:30]


def all_files(repo):
    try:
        r = subprocess.run(["rg", "--files", "--hidden", "-g", "!.git"], cwd=repo,
                           capture_output=True, text=True, timeout=60, stdin=subprocess.DEVNULL)
        files = r.stdout.splitlines()
    except (OSError, subprocess.TimeoutExpired):
        files = []
    return [f for f in files if useful(repo, f)]


def useful(repo, rel):
    parts = rel.split("/")
    if any(p in EXCLUDED for p in parts[:-1]) or LOCK.search(rel):
        return False
    # superpowers plans and specs cite every term of the brief: they would always end up on top. Dot
    # folders (.claude, .github, ...) are tool configuration, not code.
    if rel.startswith("docs/superpowers/") or any(p.startswith(".") for p in parts[:-1]):
        return False
    p = os.path.join(repo, rel)
    try:
        if os.path.getsize(p) > MAX_BYTES:
            return False
        with open(p, "rb") as f:
            return b"\0" not in f.read(8192)
    except OSError:
        return False


def stem(rel):
    """The name stem that ties a file to its neighbours: report.rb, reports_controller.rb,
    reports_spec.rb and reports.rb (factory) all give 'report'."""
    name = os.path.basename(rel)
    if name in ("mod.rs", "index.ts", "index.tsx", "index.js", "__init__.py"):
        name = os.path.basename(os.path.dirname(rel))
    name = name.split(".")[0] if not name.startswith(".") else name
    name = re.sub(r"^test_", "", name)
    name = re.sub(r"(_controller|_serializer|_spec|_test|_policy|_service|_repository|_provider)$", "", name)
    name = name.lower()
    return name[:-1] if name.endswith("s") and len(name) > 4 else name


def stack_of(rel, stack):
    """The stack with the longest root that contains the file."""
    best = None
    for name, r in stack:
        if r == "." or rel == r or rel.startswith(r + "/"):
            if best is None or len(r) > len(best[1]) or best[1] == ".":
                best = (name, r)
    return best


def candidates(repo, stack, terms, cited, limit=40, files=None):
    files = files if files is not None else all_files(repo)
    valid = set(files)
    score = {}
    for t in terms:
        try:
            # The "." path is explicit: without it rg reads stdin when it is not a terminal
            # (inside task-cycle.sh stdin is an open pipe and rg would wait forever).
            r = subprocess.run(["rg", "-l", "-F", "--hidden", "-g", "!.git", "--", t, "."], cwd=repo,
                               capture_output=True, text=True, timeout=60, stdin=subprocess.DEVNULL)
        except (OSError, subprocess.TimeoutExpired):
            continue
        for f in r.stdout.splitlines():
            f = f[2:] if f.startswith("./") else f
            if f in valid:
                score[f] = score.get(f, 0) + 1
    for c in cited:
        c = c.lstrip("./")
        if c in valid:
            score[c] = score.get(c, 0) + 3
    # Neighbours: same stem and stack, extensions of the stack.
    by_stem = {}
    for f in files:
        s = stack_of(f, stack)
        if s and f.endswith(NEIGHBOURS.get(s[0], ())):
            by_stem.setdefault((s, stem(f)), []).append(f)
    for f in sorted(score, key=lambda x: -score[x])[:limit]:
        s = stack_of(f, stack)
        if not s:
            continue
        for v in by_stem.get((s, stem(f)), []):
            if v != f:
                score[v] = score.get(v, 0) + 1
    # Documentation (.md) cites the terms without being the code to change: it weighs half.
    for f in score:
        if f.endswith(".md"):
            score[f] /= 2
    return sorted(score, key=lambda x: (-score[x], x))[:limit]


def signatures(path):
    rx = SIGNATURES.get(os.path.splitext(path)[1])
    if not rx:
        return []
    r = re.compile(rx)
    out = []
    try:
        for i, line in enumerate(read(path).splitlines(), 1):
            if r.search(line):
                out.append((i, line.strip()[:160]))
    except OSError:
        pass
    return out


def file_map(repo, files, budget=6000):
    lines, chars = [], 0
    for f in files:
        text = "\n".join([f] + [f"  {n}: {t}" for n, t in signatures(os.path.join(repo, f))])
        if chars + len(text) > budget * 4:
            if chars == 0:
                lines.append(text[: budget * 4])
            break
        lines.append(text)
        chars += len(text) + 1
    return "\n".join(lines)


def libraries(repo, stack, text):
    gem_dirs, node = [], []
    for name, rel in stack:
        base = os.path.join(repo, rel)
        if name == "rails" and os.path.exists(os.path.join(base, "Gemfile.lock")):
            gems = set(re.findall(r"^    ([\w.-]+) \(", read(os.path.join(base, "Gemfile.lock")), re.M))
            for g in sorted(gems):
                if re.search(r"(?<![\w-])" + re.escape(g) + r"(?![\w-])", text):
                    try:
                        r = subprocess.run(["bundle", "show", g], cwd=base, capture_output=True,
                                           text=True, timeout=60, stdin=subprocess.DEVNULL)
                        p = (r.stdout.strip().splitlines() or [""])[-1]
                        if r.returncode == 0 and p.startswith("/") and p not in gem_dirs:
                            gem_dirs.append(p)
                    except (OSError, subprocess.TimeoutExpired):
                        pass
        if name in ("react", "angular") and os.path.exists(os.path.join(base, "package.json")):
            try:
                p = json.loads(read(os.path.join(base, "package.json")))
            except ValueError:
                p = {}
            for pkg in sorted({**p.get("dependencies", {}), **p.get("devDependencies", {})}):
                if re.search(r"(?<![\w@/-])" + re.escape(pkg) + r"(?![\w-])", text):
                    d = os.path.join(rel, "node_modules", pkg) if rel != "." else os.path.join("node_modules", pkg)
                    if os.path.isdir(os.path.join(repo, d)) and d not in node:
                        node.append(d)
    return {"gem_dirs": gem_dirs, "node": node}


def cited_in(text):
    return re.findall(r"`([^`\s]+/[^`\s]+\.[\w]+)`", text)


def package(repo, brief_text, interfaces_text=""):
    stack = detect_stack(repo)
    terms = terms_of(brief_text)
    for t in terms_of(interfaces_text):
        if t not in terms and len(terms) < 30:
            terms.append(t)
    cand = candidates(repo, stack, terms, cited_in(brief_text))
    return {"stack": stack, "terms": terms, "candidates": cand,
            "map": file_map(repo, cand), "libraries": libraries(repo, stack, brief_text)}


def main(argv):
    if len(argv) < 3:
        sys.exit(__doc__)
    repo, brief = argv[1], argv[2]
    interfaces = ""
    if "--interfaces" in argv:
        p = argv[argv.index("--interfaces") + 1]
        interfaces = read(p) if os.path.exists(p) else ""
    print(json.dumps(package(repo, read(brief), interfaces), ensure_ascii=False))


if __name__ == "__main__":
    main(sys.argv)
