# OpenCode tool mapping

Action ids are the neutral verbs of the action vocabulary (references/harness-actions.md). OpenCode has no
`AskUserQuestion`, `Agent` or `TaskCreate` tools under those names; each row names what OpenCode does instead.
Hook matchers are written in Claude tool names; the plugin maps OpenCode tool names to them before matching, and `filePath` arguments to `file_path`.
A hook advisory (`additionalContext` JSON) is appended to the tool result text, because that text is what the model reads next. This holds for hosts that load the `HarnessDevkitPlugin` export; the `{id, setup}` plugin shape receives no result text, so it delivers none.

| Action | OpenCode | Fallback (degradable) |
|---|---|---|
| `ask-user` | `question` tool: at least 3 options with trade-offs and a recommendation | Numbered chat list, then wait |
| `dispatch-subagent <name> [tier]` | V1: `task` tool with `subagent_type: <name>`. V2: `subagent` tool with `agent: "<name>"`. The persona is `~/.config/opencode/agents/<name>.md` | Run the persona's steps inline |
| `resume-subagent` | Not exposed by OpenCode subagent tasks | Start a new subagent with the prior output in its prompt |
| `track-tasks` | V1: `todowrite`. V2 has no todo tool | Checklist in the working file or PR description |
| `notify-user` | No notification tool | State the notice in the chat reply |
| `load-skill` | Read `~/.agents/skills/<name>/SKILL.md` in the session | — |
| `fetch-docs` | Context7 MCP when configured, otherwise the vendor's docs page | — |

`explorer` is the built-in read-only `explore` subagent: `task` with `subagent_type: explore`.

Model tiers: `fast` → `haiku`, `standard` → `sonnet`, `deep` → `opus`. The provider model ids come from
`harness.json` `model_tiers`. Agent `permission` entries are derived from the persona `tools:` line: no Edit,
Write or MultiEdit denies `edit`; no Bash denies `shell`.
