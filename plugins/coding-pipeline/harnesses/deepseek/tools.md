# DeepSeek Harness (DSH) tool mapping

Action ids are the neutral verbs of the action vocabulary (references/harness-actions.md). Hook matchers are
written in Claude tool names; the DSH bridge lower-cases the tool names it reports, so the installer maps them
(`harness.json` `tool_names`).
Bridge behaviour (read from `@deepseek-ai/dsh-hooks-claude-code` 0.0.1-rc.5): exit 2 blocks with stderr; PostToolUse
`additionalContext` JSON reaches the model; PreToolUse `additionalContext` is ignored; plain stdout is not delivered.

| Item | Value |
|---|---|
| Devkit home | `~/.agents/harness-devkit` |
| Skills dir | `~/.agents/skills` (shared) |
| Bootstrap | managed block in `~/.dsh/AGENTS.md` (standards and this table) |

| Action | DSH | Fallback (degradable) |
|---|---|---|
| `ask-user` | No question tool named in the DSH tool set: ask in chat as a numbered list, at least 3 options with trade-offs and a recommendation, then wait | Chat decision list |
| `dispatch-subagent <name> [tier]` | Call `subagent` with the prompt prefixed by the contents of `~/.agents/harness-devkit/agents/<name>.md`; no per-file agent registration exists in DSH | Run the persona's steps inline |
| `resume-subagent` | Not exposed by the `subagent` tool | Start a new subagent with the prior output in its prompt |
| `track-tasks` | `todo_write` | Checklist in PROGRESS.md |
| `notify-user` | `send_message` | State the notice in the chat reply |
| `load-skill` | `skill` | Read `~/.agents/skills/<name>/SKILL.md` directly |
| `fetch-docs` | Context7 MCP when configured, otherwise the vendor's docs page | — |

`explorer` has no persona file: call `subagent` with a read-only search prompt, or search inline.

Model tiers: DSH names no per-persona model in the installer. `fast`, `standard` and `deep` use the DSH
profile's own model selection; a tier the profile does not map uses the profile default and says so in the report.
Subagent tool allowlists (`tools:` frontmatter) are informational under DSH, not enforced.
