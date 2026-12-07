# Generic harness — tool mapping

| Item | Value |
|---|---|
| Devkit home | `~/.agents/harness-devkit` |
| Skills dir | `~/.agents/skills` (shared) |
| Bootstrap | print only: reference `~/.agents/harness-devkit/STANDARDS.md` from the harness's instructions file |

The installer knows no tool names for this harness, so every action uses its fallback: plain chat
and file reads, which any harness can do. A harness with real tools gets its own adapter instead.

| Action | Generic harness | Fallback (degradable) |
|---|---|---|
| `ask-user` | Ask in chat as a numbered list, at least 3 options with trade-offs and a recommendation, then wait | Chat decision list |
| `dispatch-subagent <name> [tier]` | No subagents: read `~/.agents/harness-devkit/agents/<name>.md` and run its steps inline | Inline persona |
| `resume-subagent` | No subagents: continue inline | Inline |
| `track-tasks` | Checklist in the working file or PR description | Checklist |
| `notify-user` | State the notice in the chat reply | Chat |
| `load-skill` | Read `~/.agents/skills/<name>/SKILL.md` in the session | — |
| `fetch-docs` | The vendor's docs page | — |

`explorer` has no persona file: run the read-only search inline. Tiers `fast`, `standard` and `deep` all use the session's model.
