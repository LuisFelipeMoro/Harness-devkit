---
name: devkit-help
description: Show what the devkit has — every skill grouped by job, the typical flows, and what is enforced — read from its own table, which `validate-wiring.py` keeps equal to the real skill set; or one skill's usage, contract and next step. Usage: /devkit-help [skill | flows], e.g. "/devkit-help validate-code".
disable-model-invocation: true
---

**Input**: nothing, a skill name (with or without the leading `/`), or `flows`.
**Output**: printed only — the grouped skill list, the flows, or one skill's summary.
**Boundary**: read-only, Bash and Read only, zero dispatches; never starts the skill it describes and loads no reference file. The skill list is the table in step 2, read from this file every time and never written from memory: a skill that is not in the table is not listed, and one in the table is never hidden.

## Steps

1. **Pick the mode.** No argument → step 2. `flows` → step 3 only. Anything else → step 4.
2. **Skills.** Print each row of the table below (`/skill` — its Need cell) under its Group, groups in the table's order, a group printed only when it has a row. Then step 3, then one line: what is enforced (spec-first tests proven by falsification, CD1–CD9, quality gates, security defaults, the 80% context ceiling) lives in the installed standards, `~/.claude/devkit/STANDARDS.md` (`plugins/coding-pipeline/STANDARDS.md` in the repo).

   | Need | Skill | Group |
   |------|-------|-------|
   | Reviewed plan, optionally from your notes | `/planning` | Plan & build |
   | Codebase map for an area | `/map` | Plan & build |
   | Implement a plan or an inline task (spec-first) | `/code` | Plan & build |
   | Validate the diff: gates, qa, stress, verdict | `/validate-code` | Check |
   | Review a diff or PR on two axes (Standards · Spec); optionally post | `/review-code` | Check |
   | Security audit | `/security-audit` | Check |
   | Commit, push and open a PR (after your OK) | `/pr` | Ship & PR |
   | Triage and fix PR comments (`--list` is read-only) | `/pr-fix` | Ship & PR |
   | Cut a release | `/release-management` | Ship & PR |
   | Reproduce and fix a bug | `/bugfix` | Fix |
   | Performance investigation | `/performance-profiling` | Fix |
   | Dependency audit and upgrade | `/deps` | Fix |
   | Stress-test a plan/design | `/grill-me` | Design & docs |
   | Architectural health review | `/improve-codebase-architecture` | Design & docs |
   | Business rules mapping | `/business-analysis` | Design & docs |
   | Technical contract mapping | `/technical-analysis` | Design & docs |
   | Write a DB migration | `/database-migration` | Design & docs |
   | Add logging / metrics / tracing | `/observability` | Design & docs |
   | End-of-session handoff doc | `/handoff` | Session |
   | Session retrospective: improve the agent environment | `/retro` | Session |
   | Run an existing integration flow | `/rote` | Integrations |
   | Create a NEW integration adapter | `/rote-adapter` | Integrations |
   | Create a new skill | `/write-a-skill` | Meta |
   | What the devkit has: skills, flows, one skill's usage | `/devkit-help` | Meta |

3. **Flows.** Print:
   ```
   Feature:      /planning → /code → /validate-code → /review-code → /pr → /pr-fix
   Bug:          /bugfix → /validate-code → /review-code → /pr
   Small change: /code "..." → /validate-code
   ```
   and that a skill only suggests the next one: Claude asks before running a pipeline skill (`/map`, `/planning`, `/code`, `/validate-code`, `/review-code`, `/bugfix`), and every other skill is started by the user.
4. **One skill.** Strip a leading `/`. Read `~/.claude/skills/<name>/SKILL.md`, falling back to `plugins/*/skills/<name>/SKILL.md` in the repo. Not found → say so, list the table's skill names from step 2, and stop. Print only: its `description` (with the `Usage:` example), its `**Input**`, `**Output**` and `**Boundary**` lines, and its `Next:` line (or `Next: none` when it has none). Never its steps or any reference file.

Next: start any skill the list names, e.g. `/planning` or `/code "..."`.
