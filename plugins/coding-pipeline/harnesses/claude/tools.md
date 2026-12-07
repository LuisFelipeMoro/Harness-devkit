# Claude Code harness — tool mapping

| Item | Value |
|---|---|
| Skills dir | `~/.claude/skills` (owned per file by the install) |
| Hooks | `~/.claude/hooks/`, wired into `~/.claude/settings.json` (devkit-owned entries only) |
| Standards | `~/.claude/devkit/STANDARDS.md`, loaded by the one `@` include line in `~/.claude/CLAUDE.md` |

Claude Code's tool names are the canonical names the hook graph uses, so no rename map is declared here.
