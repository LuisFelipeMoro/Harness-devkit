# Claude Code harness — tool mapping

| Item | Value |
|---|---|
| Skills dir | `~/.claude/skills` (owned per file by the install) |
| Hooks | `~/.claude/hooks/`, wired into `~/.claude/settings.json` (devkit-owned entries only) |
| Standards | `~/.claude/devkit/STANDARDS.md`, loaded by the one `@` include line in `~/.claude/CLAUDE.md` |

Claude Code's tool names are the canonical names the hook graph uses, so no rename map is declared here.

## Action mapping

Action ids and their definitions are in `references/harness-actions.md`. The first row of this table is the
devkit home; the rows below map each action id to the Claude Code primitive that performs it.

| Item | Value |
|---|---|
| Devkit home | `~/.claude` (flat install: skills, agents, references and hooks live under this directory) |

| Action | Claude Code primitive | Fallback (degradable) |
|---|---|---|
| `ask-user` | `AskUserQuestion` | Decision list in chat |
| `dispatch-subagent <name> [tier]` | `Agent` with `subagent_type` set to `<name>` and `model` set from the tier | Run the persona's steps inline |
| `resume-subagent` | `SendMessage` to the subagent's id | Start a new subagent with the prior output in its prompt |
| `track-tasks` | `TaskCreate` / `TaskUpdate` | Checklist in the working file or PR description |
| `notify-user` | `PushNotification` | State the notice in the chat reply |
| `load-skill` | `Skill` tool | Read the skill's `SKILL.md` directly |
| `fetch-docs` | context7 MCP (`resolve-library-id`, `query-docs`) | The vendor's docs page |

`explorer` is the built-in read-only search agent: `Agent` with `subagent_type: "Explore"`.

Model tiers: `fast` → `haiku`, `standard` → `sonnet`, `deep` → `opus`. These match the `model_tiers` map in `harness.json`.
