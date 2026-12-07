#!/usr/bin/env python3
"""Wiring sensor for the devkit itself.

Every capability here is a file pointing at another file: a marketplace entry at a
plugin dir, a hook entry at a shell script, a skill at a reference, an agent name in
a dispatch instruction. None of those links is executed at authoring time, so a
rename breaks them silently and the failure only shows up mid-delivery. This walks
them all and exits non-zero on the first broken one.

Run: python3 .github/scripts/validate-wiring.py
"""
import json
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
errors = []
checked = {"manifest": 0, "hook": 0, "link": 0, "agent": 0, "skill": 0, "routing": 0, "desc": 0, "contract": 0, "orphan": 0,
           "neutral": 0, "tools": 0, "bash32": 0}


def err(kind, where, msg):
    errors.append(f"[{kind}] {where}: {msg}")


def rel(p):
    return os.path.relpath(p, ROOT)


def read(p):
    with open(p, encoding="utf-8") as f:
        return f.read()


# ── 1. marketplace ↔ plugin manifests ────────────────────────────────────────
market_path = os.path.join(ROOT, ".claude-plugin", "marketplace.json")
market = json.loads(read(market_path))
declared = {}
for entry in market.get("plugins", []):
    checked["manifest"] += 1
    name, source = entry.get("name"), entry.get("source", "")
    pdir = os.path.normpath(os.path.join(ROOT, source))
    if not os.path.isdir(pdir):
        err("manifest", "marketplace.json", f"plugin '{name}' source '{source}' is not a directory")
        continue
    manifest = os.path.join(pdir, ".claude-plugin", "plugin.json")
    if not os.path.isfile(manifest):
        err("manifest", rel(pdir), "missing .claude-plugin/plugin.json")
        continue
    pj = json.loads(read(manifest))
    if pj.get("name") != name:
        err("manifest", rel(manifest), f"name '{pj.get('name')}' != marketplace name '{name}'")
    declared[name] = pdir

# every plugin dir on disk must be declared — an undeclared one ships to nobody
for d in sorted(os.listdir(os.path.join(ROOT, "plugins"))):
    pdir = os.path.join(ROOT, "plugins", d)
    if os.path.isdir(pdir) and d not in declared:
        err("manifest", f"plugins/{d}", "directory exists but is not listed in marketplace.json")

# ── 2. hooks.json entries point at real scripts ──────────────────────────────
for name, pdir in declared.items():
    pj = json.loads(read(os.path.join(pdir, ".claude-plugin", "plugin.json")))
    hooks_rel = pj.get("hooks")
    if not hooks_rel:
        continue
    hooks_path = os.path.normpath(os.path.join(pdir, hooks_rel))
    if not os.path.isfile(hooks_path):
        err("hook", rel(os.path.join(pdir, ".claude-plugin", "plugin.json")),
            f"hooks '{hooks_rel}' does not exist")
        continue
    blob = read(hooks_path)
    for script in re.findall(r"\$\{CLAUDE_PLUGIN_ROOT\}/([^\"\\\s]+)", blob):
        checked["hook"] += 1
        target = os.path.join(pdir, script)
        if not os.path.isfile(target):
            err("hook", rel(hooks_path), f"references missing script '{script}'")
        elif not os.access(target, os.X_OK):
            err("hook", rel(target), "hook script is not executable (chmod +x)")

# scripts present but wired to nothing are dead weight
for name, pdir in declared.items():
    hdir = os.path.join(pdir, "hooks")
    if not os.path.isdir(hdir):
        continue
    hooks_json = os.path.join(hdir, "hooks.json")
    blob = read(hooks_json) if os.path.isfile(hooks_json) else ""
    # An agent's frontmatter hooks may wire a script for that agent alone.
    adir = os.path.join(pdir, "agents")
    if os.path.isdir(adir):
        blob += "".join(read(os.path.join(adir, a)) for a in os.listdir(adir) if a.endswith(".md"))
    for f in sorted(os.listdir(hdir)):
        if not f.endswith(".sh") or f == "hook-lib.sh":
            continue
        if f not in blob:
            err("hook", rel(os.path.join(hdir, f)), "script is not referenced by hooks.json (orphan)")

# ── 3. in-repo markdown links resolve ────────────────────────────────────────
MD_LINK = re.compile(r"\[[^\]]*\]\((?!https?://|#|mailto:)([^)\s]+)\)")
# A path may be written cross-plugin (`coding-pipeline/scripts/x.py`): it resolves against that
# plugin's root, the same as a plugin-rooted path does against the file's own plugin.
# A command span (`python3 scripts/x.py --flag`, `scripts/verify/y.sh --diff $BASE`) names its
# script first: the path is checked whether the span ends there or runs on into arguments.
BACKTICK_PATH = re.compile(r"`(?:(?:python3|bash|sh) )?((?:\.\./)*(?:[a-z0-9-]+/)?(?:references|agents|skills|hooks|scripts|git-hooks|harnesses)/[A-Za-z0-9._/<>-]+\.(?:md|sh|py|json|yml|yaml|toml))(?=`| )")

for dirpath, dirnames, filenames in os.walk(os.path.join(ROOT, "plugins")):
    dirnames[:] = [d for d in dirnames if d != ".git"]
    for fn in filenames:
        if not fn.endswith(".md"):
            continue
        path = os.path.join(dirpath, fn)
        text = read(path)
        plugin_dir = next((p for p in declared.values() if path.startswith(p + os.sep)), None)
        for raw in MD_LINK.findall(text):
            checked["link"] += 1
            target = os.path.normpath(os.path.join(dirpath, raw.split("#")[0]))
            if not os.path.exists(target):
                err("link", rel(path), f"broken markdown link -> {raw}")
        if plugin_dir:
            for raw in set(BACKTICK_PATH.findall(text)):
                checked["link"] += 1
                if "<" in raw or ">" in raw:   # placeholder such as languages/<language>.md
                    continue
                head = raw.split("/", 1)[0]
                if head in declared:   # cross-plugin: `coding-pipeline/scripts/…`
                    if not os.path.exists(os.path.join(declared[head], raw.split("/", 1)[1])):
                        err("link", rel(path), f"cross-plugin path reference does not resolve -> {raw}")
                    continue
                # a plugin-rooted path like `references/x.md`, or one relative to this file
                if os.path.exists(os.path.normpath(os.path.join(plugin_dir, raw))):
                    continue
                if os.path.exists(os.path.normpath(os.path.join(dirpath, raw))):
                    continue
                # a path written relative to the owning skill's root (skills/<name>/)
                parts = path.split(os.sep)
                if "skills" in parts:
                    skill_root = os.sep.join(parts[: parts.index("skills") + 2])
                    if os.path.exists(os.path.normpath(os.path.join(skill_root, raw))):
                        continue
                err("link", rel(path), f"path reference does not resolve -> {raw}")

# ── 4. namespaced agent and skill references exist ───────────────────────────
agents = {n: {os.path.splitext(f)[0] for f in os.listdir(os.path.join(p, "agents"))
              if f.endswith(".md")}
          for n, p in declared.items() if os.path.isdir(os.path.join(p, "agents"))}
skills = {n: {d for d in os.listdir(os.path.join(p, "skills"))
              if os.path.isfile(os.path.join(p, "skills", d, "SKILL.md"))}
          for n, p in declared.items() if os.path.isdir(os.path.join(p, "skills"))}

NS = re.compile(r"\b([a-z0-9][a-z0-9_-]*):([a-z0-9][a-z0-9-]*)\b")
for dirpath, dirnames, filenames in os.walk(os.path.join(ROOT, "plugins")):
    for fn in filenames:
        if not fn.endswith(".md"):
            continue
        path = os.path.join(dirpath, fn)
        for plugin, item in set(NS.findall(read(path))):
            if plugin not in declared:
                continue
            known_agents, known_skills = agents.get(plugin, set()), skills.get(plugin, set())
            if item in known_agents:
                checked["agent"] += 1
            elif item in known_skills:
                checked["skill"] += 1
            else:
                err("ref", rel(path), f"'{plugin}:{item}' matches no agent or skill in that plugin")

# ── 5. devkit-help "Need | Skill | Group" table resolves, and is complete ──
all_skill_names = set()
for pdir in declared.values():
    sdir = os.path.join(pdir, "skills")
    if os.path.isdir(sdir):
        for d in os.listdir(sdir):
            if os.path.isfile(os.path.join(sdir, d, "SKILL.md")):
                all_skill_names.add(d)

routing_md = os.path.join(ROOT, "plugins", "devtools", "skills", "devkit-help", "SKILL.md")
if os.path.isfile(routing_md):
    text = read(routing_md)
    # A miss is an error, not a silent skip, or this check would scan an empty string and pass
    # while verifying nothing.
    m = re.search(r"^[ \t]*\| Need \| Skill \| Group \|[ \t]*\n(.*?)(?=^[ \t]*[^| \t]|\Z)", text, re.S | re.M)
    if not m:
        err("routing", rel(routing_md), "'Need | Skill | Group' table not found — this check verified nothing")
    table_block = m.group(1) if m else ""
    routed = sorted(set(re.findall(r"`/([a-z0-9][a-z0-9-]*)`", table_block)))
    if m and not routed:
        err("routing", rel(routing_md), "skills table matched but lists no skills — table shape changed")
    for name in routed:
        checked["routing"] += 1
        if name not in all_skill_names:
            err("routing", rel(routing_md), f"listed skill '/{name}' has no matching skills/{name}/SKILL.md")
    if m:
        for name in sorted(all_skill_names - set(routed)):
            err("routing", rel(routing_md), f"skill '{name}' exists but is missing from the devkit-help table")
else:
    err("routing", rel(routing_md), "devkit-help SKILL.md not found — this check verified nothing")

# ── 6. every skill: description, manual-only, never calls another skill ─
# A folded/multi-line YAML description is captured too: continuation lines are indented.
DESC_FIELD = re.compile(r"^description:[ \t]*(.*(?:\n[ \t]+\S.*)*)$", re.M)
# A skill must not tell the model to run another skill. Suggesting one ("Next: /validate-code")
# is allowed — a skill asks at its Next step and never starts another itself.
SKILL_CALL = re.compile(r"Skill\(|\b(?:load|invoke|run)(?: and follow)? (?:the )?`/[a-z0-9-]+` skill", re.I)
# AC24: the pipeline skills are model-invocable behind a question (Next: step asks run now / run later / stop).
# Every other skill is started by the user only. Both halves are enforced here.
PIPELINE_SKILLS = frozenset({"map", "planning", "code", "validate-code", "bugfix", "review-code"})
MANUAL_FLAG = re.compile(r"^disable-model-invocation:[ \t]*true[ \t]*$", re.M)
for name, pdir in declared.items():
    sdir = os.path.join(pdir, "skills")
    if not os.path.isdir(sdir):
        continue
    for d in sorted(os.listdir(sdir)):
        skill_md = os.path.join(sdir, d, "SKILL.md")
        if not os.path.isfile(skill_md):
            continue
        checked["desc"] += 1
        text = read(skill_md)
        fm = re.match(r"\A---\n(.*?)\n---", text, re.S)
        if not fm:
            err("desc", rel(skill_md), "missing frontmatter")
            continue
        dm = DESC_FIELD.search(fm.group(1))
        if not dm or not dm.group(1).strip().strip("'\""):
            err("desc", rel(skill_md), "missing description field")
        flagged = MANUAL_FLAG.search(fm.group(1)) is not None
        if d in PIPELINE_SKILLS:
            if flagged:
                err("desc", rel(skill_md), "pipeline skill is model-invocable (asks first); remove disable-model-invocation")
        elif not flagged:
            err("desc", rel(skill_md), "frontmatter lacks 'disable-model-invocation: true' (skills are manual)")
        if SKILL_CALL.search(text):
            err("desc", rel(skill_md), "tells the model to invoke another skill — skills never call skills; suggest it instead")

# ── 7. contract: naming conventions and the rules that must not drift ───────
# Data-driven contract: (path, must_contain: list[str], must_not: list[str])
CONTRACT = [
    # agent scope guards: $TMPDIR for probes/scratch, break-run.sh for
    # falsification, never revert/"clean up" a change the agent did not make
    ("plugins/coding-pipeline/agents/coder.md",
     ["$TMPDIR", "break-run.sh", "never revert"], []),
    ("plugins/coding-pipeline/agents/qa.md",
     ["$TMPDIR", "break-run.sh", "never revert"], []),
    ("plugins/coding-pipeline/agents/stress.md",
     ["$TMPDIR", "break-run.sh", "never revert"], []),

    # falsification reruns one test, never the suite: the narrowest selector per runner,
    # in the coder's Phase 3 and in the Final proof dispatch that runs it
    ("plugins/coding-pipeline/agents/coder.md",
     ["narrowest selector", "test-verify.sh <part>"], []),
    ("plugins/coding-pipeline/skills/code/references/loop.md",
     ["narrowest selector", "test-verify.sh <part>"], []),

    # PROGRESS.md is local memory: git-ignored, never committed state
    ("plugins/coding-pipeline/references/progress-file.md",
     ["git-ignored"], ["committed state"]),
    ("plugins/devtools/skills/handoff/SKILL.md",
     ["git-ignored"], ["committed state"]),

    # README describes what the release ships and never tells the operator to commit PROGRESS.md
    ("README.md",
     ["release-exclude", "/planning", "/validate-code"], ["commit PROGRESS.md"]),

    # standards file: manual skills table, fan-out rules, no roster machinery
    ("plugins/coding-pipeline/STANDARDS.md",
     ["## Skills", "A skill never runs another skill itself", "`/devkit-help`",
      "`AGENTS.md`", "`.claude/rules/`", "Security Defaults and quality gates stay the floor",
      "a second reviewer of the same diff finds what the first did",
      "Front-load reasoning into planning", "`references/harness-metrics.md`",
      "`references/delivery-and-worktree.md` § Run modes",
      "**Read-only fan-out**", "**Never spawn 4+ writers**", "Freeze the shared contract",
      "the gate chain stays in the foreground", "`references/branching.md`",
      "`references/agent-teams.md`", "aliases resolve to the newest model in each family",
      "Load on demand", "scripts/estimate-run.py", "Per-language standards"],
     []),

    # the dispatch shape moved out of CLAUDE.md: each pipeline skill states its own
    ("plugins/coding-pipeline/skills/planning/SKILL.md", ["Dispatches"], []),
    ("plugins/coding-pipeline/skills/code/SKILL.md", ["Dispatches"], []),
    ("plugins/coding-pipeline/skills/validate-code/SKILL.md", ["Dispatches"], []),
    ("plugins/coding-pipeline/skills/bugfix/SKILL.md", ["Dispatches"], []),
    ("plugins/coding-pipeline/skills/map/SKILL.md", ["Dispatches"], []),
    ("plugins/pr-workflow/skills/review-code/SKILL.md", ["Dispatches"], []),
    # owners of the other rules the slim CLAUDE.md points to
    ("plugins/devtools/skills/devkit-help/SKILL.md", ["| Need | Skill | Group |"], []),
    ("plugins/coding-pipeline/references/harness-metrics.md", ["Scope creep", "Test honesty", "never targets"], []),
    ("plugins/coding-pipeline/skills/code/references/loop.md",
     ["fresh, narrowly-scoped coder dispatch"], []),
    ("plugins/coding-pipeline/skills/map/references/map-procedure.md",
     ["`AGENTS.md`", "`.claude/rules/`"], []),

    ("plugins/coding-pipeline/references/thresholds.md",
     ["| Writer subagents per turn | 3 (never 4+)", "| Read-only subagents per turn | 6",
      "every one counts toward the session dispatch budget", "≤ 150 words or one table"],
     ["| Subagents per turn | 3 (never 4+) |"]),

    ("plugins/coding-pipeline/references/branching.md",
     ["feat/{slug}", "fix/{slug}", "Never commit to `main`"], ["worktree add"]),

    ("plugins/coding-pipeline/references/delivery-and-worktree.md",
     ["never dispatch parallel coders into the same tree", "Read-only", "git worktree add", "branching.md"], []),

    ("plugins/coding-pipeline/hooks/dispatch-budget.sh",
     ["caps writers at three per *turn*"], ["caps three per *turn*"]),

    # hooks suggest the manual skills, never instruct the model to act
    ("plugins/coding-pipeline/hooks/pr-review-responder.sh",
     ["/pr-fix"], ["ACTION REQUIRED", "gh pr comment"]),
    ("plugins/coding-pipeline/hooks/delivery-gate.sh",
     ["/validate-code"], ["code-review-gate"]),

    # installers never enable agent teams; no team hooks
    ("install.sh", [], ["AGENT_TEAMS"]),
    ("plugins/coding-pipeline/scripts/install-global.sh", [], ["AGENT_TEAMS"]),
    ("plugins/coding-pipeline/hooks/hooks.json", [], ["TeammateIdle", "TaskCompleted", "TaskCreated"]),

    # Go refresh
    ("plugins/coding-pipeline/references/go-modern-idioms.md",
     ["| Idiom | Min Go |",
      "Apply a row only when the module's `go` directive is at least its Min Go",
      "`wg.Go(f)`", "`errors.AsType[T]`", "JetBrains/go-modern-guidelines"],
     ["json/v2"]),
    ("plugins/coding-pipeline/references/languages/go.md",
     ["[`../go-modern-idioms.md`](../go-modern-idioms.md)",
      "spell it `any`, never `interface{}`",
      "From `go 1.25` start `WaitGroup` goroutines with `wg.Go(f)`",
      "only below `go 1.22`"],
     ["never `interface{}` / `any` in a signature",
      "never at the end of the function; `defer wg.Done()` goes inside the goroutine closure",
      "in leaf tests, with the loop variable captured"]),
    ("plugins/coding-pipeline/references/quality-gate-reference.md",
     ["| Modernize *(advisory)* | `rtk proxy go fix -diff ./...` |",
      "never fails the gate", "`-diff` never rewrites a file"],
     ["(and Stress in parallel)", "go run golang.org/x/tools"]),
    ("plugins/coding-pipeline/references/language-rules-reference.md", [], ["go-modern-idioms"]),

    # latency method and advisory-gate rules
    ("plugins/engineering/skills/performance-profiling/references/optimize-and-benchmark.md",
     ["SetMaxOpenConns", "MaxIdleConnsPerHost", "named invalidation owner",
      "errgroup.WithContext", "off the request path", "Cursor pagination",
      "EXPLAIN ANALYZE", "sync.Pool", "-gcflags=\"-m\""], []),
    ("plugins/engineering/skills/performance-profiling/references/latency-budget.md",
     ["## Trace first", "## Fix by layer", "/observability",
      "sets no millisecond thresholds", "](optimize-and-benchmark.md)"],
     ["20ms", "30ms", "50ms", "15ms", "50 ms", "20 ms"]),
    ("plugins/engineering/skills/performance-profiling/SKILL.md",
     ["`references/latency-budget.md` (trace first, then fix by layer)",
      "references/optimize-and-benchmark.md"], []),
    ("plugins/coding-pipeline/agents/qa.md",
     ["advisory rows never cap the score", "- **Go advisory**: "], []),

    # judges: the implementer's rationale is a claim; the code decides severity and verdict
    ("plugins/coding-pipeline/agents/reviewer.md", ["a claim, not evidence"], []),
    ("plugins/coding-pipeline/agents/qa.md", ["a claim, not evidence"], []),

    # browser verification: safe defaults pinned, and every loader names the reference
    ("plugins/coding-pipeline/references/browser-verification.md",
     ["--isolated", "--no-usage-statistics", "--no-performance-crux", "not a security boundary"], []),
    ("plugins/coding-pipeline/agents/coder-frontend.md", ["browser-verification.md"], []),
    ("plugins/coding-pipeline/agents/bug-investigator.md", ["browser-verification.md"], []),
    ("plugins/engineering/skills/performance-profiling/SKILL.md", ["browser-verification.md"], []),
    ("plugins/engineering/skills/security-audit/references/go-live-checklist.md",
     ["browser-verification.md"], []),

    # the renamed skill is pointed to by its new name; the plan template speaks OWASP Top 10:2025
    ("plugins/coding-pipeline/STANDARDS.md", ["/security-audit"], []),
    ("README.md", ["/security-audit"], []),
    ("plugins/devtools/skills/devkit-help/SKILL.md", ["/security-audit"], []),
    ("plugins/pr-workflow/skills/review-code/SKILL.md", ["/security-audit"], []),
    ("plugins/coding-pipeline/references/plan-template.md",
     ["A03 | Software Supply Chain Failures", "A10 | Mishandling of Exceptional Conditions"], []),

    # autopilot: the sentinel, the push gate and the stage names are documented where a reader looks
    ("plugins/coding-pipeline/references/headless-runs.md",
     ["SECURITY_VERDICT", "--confirm-push", "awaiting_push", "--resume-from pr"], []),
    ("plugins/engineering/skills/security-audit/SKILL.md", ["SECURITY_VERDICT:"], []),
    ("plugins/coding-pipeline/skills/planning/SKILL.md", ["drive.py"], []),
    ("plugins/coding-pipeline/skills/code/SKILL.md", ["drive.py"], []),
    ("README.md", ["drive.py", "--confirm-push"], []),

    ("CHANGELOG.md",
     ["**JetBrains/go-modern-guidelines** (Apache-2.0)",
      "**danicat/skills** (Apache-2.0)", "paraphrased (no text copied)"],
     []),
]

# Frontmatter tools: scoped to the first `---` block, which a substring match cannot do.
# Entries are split on commas outside parentheses so `Agent(a, b)` stays one entry.
def frontmatter_tools(path):
    lines = read(os.path.join(ROOT, path)).split("\n")
    if not lines or lines[0] != "---":
        return None
    for line in lines[1:]:
        if line == "---":
            break
        if line.startswith("tools:"):
            entries, depth, current = [], 0, ""
            for ch in line[len("tools:"):]:
                if ch == "(":
                    depth += 1
                elif ch == ")":
                    depth -= 1
                if ch == "," and depth == 0:
                    entries.append(current.strip())
                    current = ""
                else:
                    current += ch
            entries.append(current.strip())
            return [e for e in entries if e]
    return None

def tools_check(name, path, required=(), forbidden=()):
    checked["contract"] += 1
    if not os.path.isfile(os.path.join(ROOT, path)):
        err("contract", path, f"FAIL: {name} — file missing")
        return
    tools = frontmatter_tools(path)
    if tools is None:
        errors.append(f"[contract] FAIL: {name} — {path}: no tools: line")
        return
    for t in forbidden:
        if any(e == t or e.startswith(t + "(") for e in tools):
            errors.append(f"[contract] FAIL: {name} — {path}: tools: contains {t}")
    for r in required:
        if not any(e.startswith(r) for e in tools):
            errors.append(f"[contract] FAIL: {name} — {path}: tools: lacks {r}")

# Every pipeline agent declares a tools: allowlist; validators cannot write, so
# implementer != validator is mechanical.
for agent in ["qa", "reviewer", "stress", "verdict", "plan-reviewer",
              "coder", "coder-backend", "coder-frontend", "bug-investigator"]:
    tools_check("contract_agent_tools_allowlist", f"plugins/coding-pipeline/agents/{agent}.md")
for agent in ["qa", "reviewer", "stress", "verdict", "plan-reviewer"]:
    tools_check("contract_validators_cannot_edit",
        f"plugins/coding-pipeline/agents/{agent}.md", forbidden=("Edit", "Write"))

for path, must_contain, must_not in CONTRACT:
    checked["contract"] += 1
    full = os.path.join(ROOT, path)
    if not os.path.isfile(full):
        err("contract", path, "file missing")
        continue
    text = read(full)
    for phrase in must_contain:
        if phrase not in text:
            err("contract", path, f"must contain '{phrase}'")
    for phrase in must_not:
        if phrase in text:
            err("contract", path, f"must not contain '{phrase}'")

# every agent except rote-* declares when it loads references (load-on-demand table)
adir = os.path.join(ROOT, "plugins", "coding-pipeline", "agents")
for fn in sorted(os.listdir(adir)):
    if fn.endswith(".md") and not fn.startswith("rote-"):
        checked["contract"] += 1
        if "load on demand" not in read(os.path.join(adir, fn)).lower():
            err("contract", f"plugins/coding-pipeline/agents/{fn}", "must contain 'load on demand' (references table)")

# handoff's own copy of progress-file.md is optional, but if present must stay "git-ignored".
hp = "plugins/devtools/skills/handoff/references/progress-file.md"
if os.path.isfile(os.path.join(ROOT, hp)):
    checked["contract"] += 1
    ht = read(os.path.join(ROOT, hp))
    if "git-ignored" not in ht or "committed state" in ht:
        err("contract", hp, "must say 'git-ignored' and never 'committed state'")

# ── 8. orphan Markdown: every reference file is named by another shipped file ──
# Readers are shipped files only: anything under plugins/ plus the root README, AGENTS and
# CLAUDE. CHANGELOG, .github/ and docs/ do not load a reference for an agent, so they do not count.
ref_files, readers = [], {}
for dirpath, _, filenames in os.walk(os.path.join(ROOT, "plugins")):
    for fn in filenames:
        path = os.path.join(dirpath, fn)
        sub = rel(path).split(os.sep)[2:]   # plugins/<plugin>/<sub...>
        is_ref = fn.endswith(".md") and (sub[:1] == ["references"]
                                         or (sub[:1] == ["skills"] and sub[2:3] == ["references"]))
        if is_ref:
            ref_files.append(path)
        if fn.endswith((".md", ".sh", ".py", ".json")):
            readers[path] = read(path)
for fn in ("README.md", "AGENTS.md", "CLAUDE.md"):
    path = os.path.join(ROOT, fn)
    if os.path.isfile(path):
        readers[path] = read(path)
for ref in ref_files:
    checked["orphan"] += 1
    name = os.path.basename(ref)
    named = re.compile(r"(?<![\w.-])" + re.escape(name) + r"(?![\w-])")
    if not any(p != ref and named.search(text) for p, text in readers.items()):
        err("orphan", rel(ref), f"{name} is named by no other shipped file (README, CLAUDE.md, a SKILL.md, an agent, a reference, a hook or a script)")

# ── 9. neutral prose: shipped instructions name actions, not Claude primitives (AC11) ──
# Skills, references, agent bodies and STANDARDS.md speak the action vocabulary of
# references/harness-actions.md. The adapters (harnesses/**), hooks and scripts name harness
# primitives on purpose, so they sit outside this scan, and so does the action mapping itself.
CLAUDE_ONLY = re.compile(r"\b(AskUserQuestion|TaskCreate|TaskUpdate|SendMessage|PushNotification"
                         r"|CLAUDE_PLUGIN_ROOT|subagent_type)\b|\bAgent\(|\bclaude -p\b")
NEUTRAL_ALLOWED = {os.path.join(ROOT, "plugins", "coding-pipeline", "references", "harness-actions.md")}


def neutral_scope(path):
    parts = rel(path).split(os.sep)   # plugins/<plugin>/<sub...>
    if len(parts) < 3 or parts[0] != "plugins" or not path.endswith(".md"):
        return False
    sub = parts[2:]
    return sub[:1] in (["skills"], ["references"], ["agents"]) or sub == ["STANDARDS.md"]


for dirpath, _, filenames in os.walk(os.path.join(ROOT, "plugins")):
    for fn in filenames:
        path = os.path.join(dirpath, fn)
        if not neutral_scope(path) or path in NEUTRAL_ALLOWED:
            continue
        checked["neutral"] += 1
        is_agent = rel(path).split(os.sep)[2:3] == ["agents"]
        in_front = False
        for n, line in enumerate(read(path).splitlines(), 1):
            if n == 1 and line == "---":
                in_front = True
                continue
            if in_front and line == "---":
                in_front = False
                continue
            if is_agent and in_front and re.match(r"(tools|model):", line):   # frontmatter is exempt
                continue
            m = CLAUDE_ONLY.search(line)
            if m:
                err("neutral", f"{rel(path)}:{n}",
                    f"Claude-only primitive '{m.group(0)}' in shipped prose — name its action id "
                    "from references/harness-actions.md instead")

# ── 10. tool mapping complete: every action id has a row in every harness (AC12) ──
ACTIONS_MD = os.path.join(ROOT, "plugins", "coding-pipeline", "references", "harness-actions.md")
HARNESS_DIR = os.path.join(ROOT, "plugins", "coding-pipeline", "harnesses")
actions_text = read(ACTIONS_MD) if os.path.isfile(ACTIONS_MD) else ""
actions_section = actions_text.split("## Actions", 1)[1].split("\n## ", 1)[0] if "## Actions" in actions_text else ""
action_ids = re.findall(r"^\|\s*`([a-z][a-z0-9-]*)[ `]", actions_section, re.M)
if not action_ids:   # fail closed: an empty vocabulary would pass every mapping vacuously
    err("tools", rel(ACTIONS_MD), "no action ids under '## Actions' — the completeness check cannot run")
for hd in sorted(os.listdir(HARNESS_DIR)):
    hpath = os.path.join(HARNESS_DIR, hd)
    if not os.path.isfile(os.path.join(hpath, "harness.json")):   # a harness is what the registry loads
        continue
    tools = os.path.join(hpath, "tools.md")
    if not os.path.isfile(tools):
        err("tools", rel(hpath), "no tools.md — every harness maps every action id")
        continue
    body = read(tools)
    for aid in action_ids:
        checked["tools"] += 1
        if not re.search(r"^\|\s*`" + re.escape(aid) + r"[ `]", body, re.M):
            err("tools", rel(tools), f"action '{aid}' has no row (ids: references/harness-actions.md)")

# ── 11. bash 3.2: install.sh and every shipped shell script runs on macOS /bin/bash ──
BASH32_BANNED = [
    (re.compile(r"\bdeclare\s+-[A-Za-z]*A"), "declare -A (associative array)"),
    (re.compile(r"\bmapfile\b"), "mapfile"),
    (re.compile(r"\breadarray\b"), "readarray"),
    (re.compile(r"\$\{[A-Za-z_][A-Za-z0-9_]*(,,?|\^\^?)\}"), "case conversion ${x,,} / ${x^^}"),
]
INSTALL_SH = os.path.join(ROOT, "install.sh")
shell_files = [INSTALL_SH] if os.path.isfile(INSTALL_SH) else []
if not shell_files:
    err("bash32", "install.sh", "missing — the bash 3.2 check has nothing to read")
for dirpath, _, filenames in os.walk(os.path.join(ROOT, "plugins")):
    shell_files += [os.path.join(dirpath, f) for f in filenames if f.endswith(".sh")]
for path in shell_files:
    checked["bash32"] += 1
    for n, line in enumerate(read(path).splitlines(), 1):
        if line.lstrip().startswith("#"):
            continue
        for pat, what in BASH32_BANNED:
            if pat.search(line):
                err("bash32", f"{rel(path)}:{n}", f"{what} needs bash 4; macOS /bin/bash is 3.2")

print(f"checked: {checked}")
if errors:
    print(f"\n{len(errors)} wiring problem(s):\n")
    for e in errors:
        print("  " + e)
    sys.exit(1)
print("wiring OK")
