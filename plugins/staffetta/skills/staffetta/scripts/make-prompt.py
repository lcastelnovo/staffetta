#!/usr/bin/env python3
"""Writes a staffetta subagent's prompt to a file and prints its path.

Usage (from the plan's worktree, after start-plan.sh):
  make-prompt.py preflight
  make-prompt.py preparer <N>
  make-prompt.py local-preparer <N>   (the local model prepares the task: STAFFETTA_PREPARER=local)
  make-prompt.py implementer <N> [--findings <file>] [--after-local]
  make-prompt.py review <N>           (task review, or re-review if the task was already reviewed;
                                       with N = final the final review of the branch)

The coordinator passes the Agent tool only "Read <path> and follow the instructions": brief,
constraints, interfaces, report and diff stay in files and never enter its context.
The implementer and review prompts are the subagent-driven-development templates, filled in,
with this skill's delivery rules at the end (detail in files, a 3-4 line answer).
"""
import glob
import os
import re
import subprocess
import sys

SKILL = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def git(*args, cwd):
    return subprocess.run(["git", "-C", cwd, *args], check=True, capture_output=True, text=True).stdout.strip()


def find_sdd():
    if os.environ.get("SDD_DIR"):
        return os.environ["SDD_DIR"]
    dirs = []
    for base in (os.environ.get("CLAUDE_CONFIG_DIR") or os.path.expanduser("~/.claude"), os.path.expanduser("~/.claude")):
        dirs += glob.glob(os.path.join(base, "plugins/cache/*/superpowers/*/skills/subagent-driven-development"))
    if not dirs:
        sys.exit("subagent-driven-development skill not found (install superpowers, or set SDD_DIR)")
    version = lambda d: [int(x) if x.isdigit() else 0 for x in re.split(r"[.]", d.split("/superpowers/")[1].split("/")[0])]
    return max(dirs, key=version)


WT = git("rev-parse", "--show-toplevel", cwd=os.environ.get("STAFFETTA_WT") or os.getcwd())
POINTER = os.path.join(WT, ".superpowers/sdd/staffetta-active")
if not os.path.exists(POINTER):
    sys.exit("no active plan: run start-plan.sh <plan> first")
WS = open(POINTER).read().strip()
PLAN = open(os.path.join(WS, "plan-path")).read().strip()
PLAN = PLAN if os.path.isabs(PLAN) else os.path.join(WT, PLAN)
SDD = find_sdd()
PROMPTS = os.path.join(SKILL, "prompts")


def ws(name):
    return os.path.join(WS, name)


def read(path):
    return open(path, encoding="utf-8").read()


def state(n):
    d, f = {}, ws(f"task-{n}.state")
    if os.path.exists(f):
        for line in read(f).splitlines():
            if "=" in line:
                k, v = line.split("=", 1)
                d[k] = v
    return d


def state_set(n, key, value):
    d = state(n)
    d[key] = value
    with open(ws(f"task-{n}.state"), "w") as f:
        f.writelines(f"{k}={v}\n" for k, v in d.items())


def block(template):
    """The prompt inside an SDD template: the lines after `prompt: |`, up to the end of the block."""
    lines, inside, out = read(template).splitlines(), False, []
    for r in lines:
        if not inside:
            inside = re.match(r"^\s+prompt: \|\s*$", r) is not None
            continue
        if r.startswith("```"):
            break
        out.append(r[4:] if r.startswith("    ") else r.lstrip())
    if not out:
        sys.exit(f"template without a prompt block: {template}")
    return "\n".join(out).strip() + "\n"


def fill(text, values):
    for k, v in values.items():
        if k not in text:
            sys.exit(f"placeholder {k} missing from the template: the SDD template changed, update make-prompt.py")
        text = text.replace(k, v)
    return text


def title(brief):
    for r in read(brief).splitlines():
        if r.startswith("#"):
            return re.sub(r"^#+\s*(Task\s+\S+:\s*)?", "", r).strip()
    return os.path.basename(brief)


def write(name, text):
    path = ws(name)
    with open(path, "w", encoding="utf-8") as f:
        f.write(text)
    print(path)


def rulings():
    """The ledger's `Ruling:` lines: the coordinator's decisions, binding on preparer and reviewer too."""
    f = ws("progress.md")
    lines = [r for r in read(f).splitlines() if "Ruling:" in r] if os.path.exists(f) else []
    return "\n".join(lines)


def constraints():
    return ws("constraints.md") if os.path.exists(ws("constraints.md")) else None


# ---------------------------------------------------------------- roles

def preflight():
    t = read(os.path.join(PROMPTS, "preflight.md"))
    t = t.replace("{{FOLDER}}", WT).replace("{{PLAN}}", PLAN).replace("{{WS}}", WS)
    t = t.replace("{{CONSTRAINTS}}", ws("constraints.md") if constraints() else
                  f"missing: write {ws('constraints.md')} yourself (see below)")
    write("preflight-prompt.md", t)


def preparer(n):
    t = read(os.path.join(PROMPTS, "preparer.md"))
    values = {
        "{{FOLDER}}": WT, "{{PLAN}}": PLAN, "{{TASK}}": str(n),
        "{{BRIEF}}": ws(f"task-{n}-brief.md"), "{{CONTEXT_OUT}}": ws(f"task-{n}-context.md"),
        "{{CONSTRAINTS}}": constraints() or "(the plan has no Global Constraints)",
        "{{INTERFACES}}": ws("interfaces.md"), "{{ENVIRONMENT}}": ws("plan.env"),
        "{{CHECKS}}": ws(f"task-{n}-checks.sh"), "{{LAUNCH_ENV}}": ws(f"task-{n}-launch.env"),
        "{{RULINGS}}": rulings() or "none", "{{PREFLIGHT}}": ws("preflight.md"),
        "{{COMMIT_OUT}}": ws(f"task-{n}-commit.txt"),
    }
    write(f"task-{n}-preparer-prompt.md", fill(t, values))


EXTENSION = re.compile(r"\.[A-Za-z]{1,5}$")


def cited_paths(text):
    """The file paths cited in the brief: words with a `/` or an extension, no URLs."""
    seen = []
    for word in re.split(r"\s+", text):
        p = word.strip("`'\"()[]<>*").rstrip(".,;:!?)`'\"")
        p = p.strip("`'\"")
        if not p or "://" in p or p.startswith(("#", "-", "@")):
            continue
        if "/" not in p and len(p.rsplit(".", 1)[0]) < 2:  # e.g, i.e
            continue
        if ("/" in p or EXTENSION.search(p)) and re.fullmatch(r"[\w./@+-]+", p) and re.search(r"[A-Za-z]", p):
            if p not in seen:
                seen.append(p)
    return seen


def local_preparer(n):
    t = read(os.path.join(PROMPTS, "local-preparer.md"))
    brief = read(ws(f"task-{n}-brief.md")).strip()
    checks = ws(f"task-{n}-checks.sh")
    paths = "\n".join(
        f"- {p}: {'exists' if os.path.exists(os.path.join(WT, p)) else 'does not exist'}"
        for p in cited_paths(brief)) or "(the brief cites no paths)"
    values = {
        "{{FOLDER}}": WT, "{{PLAN}}": PLAN, "{{TASK}}": str(n),
        "{{CONTEXT_OUT}}": ws(f"task-{n}-context.md"), "{{INTERFACES}}": ws("interfaces.md"),
        "{{ENVIRONMENT}}": ws("plan.env"), "{{CHECKS}}": checks,
        "{{LAUNCH_ENV}}": ws(f"task-{n}-launch.env"), "{{COMMIT_OUT}}": ws(f"task-{n}-commit.txt"),
        "{{PREFLIGHT}}": ws("preflight.md"), "{{RULINGS}}": rulings() or "none",
        "{{BRIEF_TEXT}}": brief,
        "{{CONSTRAINTS_TEXT}}": read(constraints()).strip() if constraints() else "(the plan has no Global Constraints)",
        "{{CHECKS_TEXT}}": read(checks).strip() if os.path.exists(checks) else "(missing: write it yourself)",
        "{{PATHS}}": paths, "{{GIT_LOG}}": git("log", "--oneline", "-15", cwd=WT),
    }
    # The contents (brief, constraints) may contain double braces: they are filled in last.
    contents = ("{{BRIEF_TEXT}}", "{{CONSTRAINTS_TEXT}}", "{{CHECKS_TEXT}}", "{{RULINGS}}", "{{GIT_LOG}}")
    t = fill(t, {k: v for k, v in values.items() if k not in contents})
    t = fill(t, {k: values[k] for k in contents})
    write(f"task-{n}-local-preparer-prompt.md", t)


def implementer(n, findings=None, after_local=False):
    final = n == "final"
    brief = ws(f"task-{n}-brief.md")
    report = ws(f"task-{n}-report.md")
    checks = ws(f"task-{n}-checks.sh")
    t = block(os.path.join(SDD, "implementer-prompt.md"))
    name = "fix wave of the final review" if final else title(brief)
    if final:
        context = (f"This is the single fix wave after the final whole-branch review of the plan {PLAN}. "
                   f"Your requirements are the findings listed below, not a task brief.")
        brief_txt = ws("task-final-findings.md")
    else:
        brief_txt = brief
        context = "\n".join(filter(None, [
            f"This task is one step of the plan {PLAN}; other tasks are done by others. Do not read the whole plan.",
            f"Global constraints (verbatim from the plan): {constraints()}" if constraints() else None,
            f"Interfaces created by earlier tasks: {ws('interfaces.md')} (if the file exists).",
            f"Environment for tests (variables, test DB): {ws('plan.env')} — these variables are already "
            f"exported when the coordinator runs the checks.",
        ]))
    t = fill(t, {"Task N: [task name]": f"Task {n}: {name}", "[BRIEF_FILE]": brief_txt,
                 "[Scene-setting: where this fits, dependencies, architectural context]": context,
                 "[directory]": WT, "[REPORT_FILE]": report})
    extra = [
        "\n## Rules of this plan (they override the ones above)\n",
        f"- Do NOT commit (step 4 of \"Your Job\" does not apply). After your report the coordinator re-runs "
        f"the check commands in {checks} with a script and commits for you. Leave your changes in "
        f"the working tree, and do not leave scratch, debug or backup files behind.",
        "- Nobody answers questions while you work. If something essential is missing, stop with "
        "NEEDS_CONTEXT or BLOCKED and say exactly what is missing.",
        f"- Before reporting, run `bash {checks}` from the repository root and make it pass. If a command "
        f"in it is wrong for this repository, fix the file and say so in the report. If the file does not "
        f"exist, write it with the task's check commands (one per line, no `VAR=...` prefixes).",
        f"- Write the commit message for your change to {ws(f'task-{n}-commit.txt')}: one line in the style "
        f"of the repository's recent commits (`git log --oneline -15`), unless the file already exists.",
        f"- Your final message replaces the one in \"Report Format\": at most 3 lines of at most 200 "
        f"characters — `Status: ...`, `Tests: <one line>`, `Concerns: <one line, or none>`. Everything else "
        f"goes in {report}.",
    ]
    if after_local:
        extra.append(f"- A local model attempted this task and failed; you own it now. Its report is in {report} "
                     f"(read it to learn what it tried) and its work is still in the working tree. Append your "
                     f"report at the end of that file instead of overwriting it.")
    if findings:
        extra.append(f"- Fix these points, verbatim from the review or from the failed checks: {findings}. "
                     f"Append a fix report (what you changed, covering tests, command and output) to {report}.")
    write(f"task-{n}-implementer-prompt.md", t + "\n".join(extra) + "\n")


def review(n):
    final = n == "final"
    s = state(n)
    if final and "BASE" not in s:
        base = read(ws("plan-base")).strip()
        state_set(n, "BASE", base)
        head = read(ws("head")).strip() if os.path.exists(ws("head")) else git("rev-parse", "HEAD", cwd=WT)
        state_set(n, "HEAD", head)
        out = subprocess.run(["bash", os.path.join(SDD, "scripts/review-package"), "-C", WT, PLAN, base, head],
                             check=True, capture_output=True, text=True).stdout
        state_set(n, "PACKAGE", re.match(r"wrote (.*): ", out).group(1))
        s = state(n)
    rnd = s.get("ROUND", "0")
    reviewed = s.get("REVIEWED")
    review_out = ws(f"task-{n}-review-{rnd}.md")
    finding = ws(f"task-{n}-findings.md")
    minor, interfaces = ws("minor.md"), ws("interfaces.md")
    head, package = s["HEAD"], s["PACKAGE"]
    vinc = read(constraints()).strip() if constraints() else "(the plan has no Global Constraints section)"
    if rulings():
        vinc += ("\n\nRulings of the coordinator, binding like the constraints above (a ruling about this "
                 "task that the diff does not apply is a spec gap):\n" + rulings())

    if reviewed:  # re-review of the fix round
        if not os.path.exists(finding):
            sys.exit(f"re-review without findings: missing {finding}")
        t = fill(block(os.path.join(SDD, "re-review-prompt.md")), {
            "[BRIEF_FILE]": ws(f"task-{n}-brief.md") if not final else f"the plan {PLAN}",
            "[FINDINGS]": read(finding).strip(), "[REPORT_FILE]": ws(f"task-{n}-report.md"),
            "[FIX_BASE_SHA]": reviewed, "[HEAD_SHA]": head, "[DIFF_FILE]": package})
        delivery = (
            f"\n## Delivery (overrides \"Output Format\" above for where things go)\n\n"
            f"Write your full report, in the format above, to {review_out}. Then overwrite {finding} with only "
            f"the findings still NOT ADDRESSED plus any new Critical/Important breakage in the fix diff, verbatim "
            f"with file:line; if nothing is open, the file is the single line `none`. Append out-of-scope "
            f"observations to {minor} as `Task {n} (out of scope): <file:line> <one line>`.\n\n"
            f"Your final message is NOT the report: it is only these 3 lines, each under 200 characters:\n"
            f"Findings: <x> addressed, <y> open\nNew breakage: none | Critical <n>, Important <n>\n"
            f"To fix: <one-line summary of {finding}, or none>\n")
    elif final:
        t = block(os.path.join(os.path.dirname(SDD), "requesting-code-review/code-reviewer.md"))
        t = fill(t, {
            "[DESCRIPTION]": f"The whole branch implementing the plan {PLAN}. Deferred minor findings and parked "
                             f"findings from the task reviews: {minor} and the `parked`/`Ruling:` lines of {ws('progress.md')}; "
                             f"triage which of them must be fixed before merge.",
            "[PLAN_OR_REQUIREMENTS]": f"Read the plan {PLAN}, and the spec it names, if any. Global constraints:\n\n{vinc}",
        })
        t = t.replace("[BASE_SHA]", s["BASE"]).replace("[HEAD_SHA]", head)
        t += (f"\nThe review package (commit list, stat summary and full diff with context) is already in "
              f"{package}: read it instead of running the git commands above.\n")
        delivery = (
            f"\n## Delivery (overrides \"Output Format\" above for where things go)\n\n"
            f"Write your full report, in the format above and with the \"Declined to judge\" list, to {review_out}. "
            f"Then write to {finding} only the Critical and Important issues, verbatim with file:line and how to "
            f"fix; if there are none, the file is the single line `none`.\n\n"
            f"Your final message is NOT the report: it is only these 4 lines, each under 200 characters:\n"
            f"Ready to merge: Yes | No | With fixes\nIssues: Critical <n>, Important <n>, Minor <n>\n"
            f"To fix: <one-line summary of {finding}, or none>\nDeclined to judge: <n> (in the report)\n")
    else:
        t = fill(block(os.path.join(SDD, "task-reviewer-prompt.md")), {
            "[BRIEF_FILE]": ws(f"task-{n}-brief.md"), "[GLOBAL_CONSTRAINTS]": vinc,
            "[REPORT_FILE]": ws(f"task-{n}-report.md"), "[BASE_SHA]": s["BASE"], "[HEAD_SHA]": head,
            "[DIFF_FILE]": package})
        delivery = (
            f"\n## Delivery (overrides \"Output Format\" above for where things go)\n\n"
            f"Write your full report, in the format above, to {review_out}. Then:\n"
            f"1. Write to {finding} only what this task must fix: spec ❌ gaps, Critical and Important issues, "
            f"each verbatim from your report with file:line and how to fix. If there are none, the file is the "
            f"single line `none`.\n"
            f"2. Append to {minor} one line per Minor issue: `Task {n}: <file:line> <one line>`.\n"
            f"3. Append to {interfaces} a section `## Task {n}` with the interfaces this diff creates or changes "
            f"that later tasks will use: routes, public methods and signatures, JSON keys, component and column "
            f"names. At most 10 lines, names and shapes only. If there are none: `## Task {n}` and `none`.\n\n"
            f"Your final message is NOT the report: it is only these 4 lines, each under 200 characters:\n"
            f"Spec: ✅ | ❌ <n gaps>\nQuality: Approved | Needs fixes — Critical <n>, Important <n>, Minor <n>\n"
            f"To fix: <one-line summary of {finding}, or none>\n"
            f"Cannot verify: <the ⚠️ items in one line, or none>\n")
    state_set(n, "REVIEWED", head)
    write(f"task-{n}-review-prompt.md", t + delivery)


def main():
    a = sys.argv[1:]
    if not a:
        sys.exit(__doc__)
    role = a[0]
    if role == "preflight":
        return preflight()
    if len(a) < 2:
        sys.exit(__doc__)
    n = a[1]
    if role == "preparer":
        return preparer(n)
    if role == "local-preparer":
        return local_preparer(n)
    if role == "implementer":
        findings = a[a.index("--findings") + 1] if "--findings" in a else None
        return implementer(n, findings, "--after-local" in a)
    if role == "review":
        return review(n)
    sys.exit(__doc__)


if __name__ == "__main__":
    main()
