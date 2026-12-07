# Generic harness — tool mapping

| Item | Value |
|---|---|
| Devkit home | `~/.agents/harness-devkit` |
| Skills dir | `~/.agents/skills` (shared) |
| Bootstrap | print only: reference `~/.agents/harness-devkit/STANDARDS.md` from the harness's instructions file |

No tool mapping is declared: this harness has no tool-call surface the installer can name. A harness
that needs one adds its own `tools.md` table, one row per action id.
