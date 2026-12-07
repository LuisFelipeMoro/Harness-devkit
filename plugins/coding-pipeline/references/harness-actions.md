# Harness actions — neutral vocabulary

Skills, agent bodies and references name what they need by action id, never by a harness's tool
name. Each harness maps every id to its real tool (or a stated fallback) in
`harnesses/<key>/tools.md`. A new harness adds one mapping table; the content does not change.

Write an action in prose as the verb plus its id, e.g. "**ask the user** (`ask-user`)" or
"dispatch `plan-reviewer` (tier `standard`)".

## Actions

| Id | Meaning | Degradation rule |
|---|---|---|
| `ask-user` | Put a decision to the user and wait for the answer. A decision question carries at least 3 options with trade-offs and a recommendation. | No question tool: list the options in chat and stop until the user replies. Never pick a default silently. |
| `dispatch-subagent <name> [tier]` | Run the named persona in a separate context, at the given model tier. The subagent returns its report as its result. | No subagent facility: run the persona's steps inline, in the same context, and say so in the report. |
| `resume-subagent` | Continue a previously dispatched subagent with its prior context. | No resume: start a new subagent and put the prior output in its prompt. |
| `track-tasks` | Keep a visible to-do list of the steps of a multi-step run and mark them as they complete. | No task tool: keep a checklist in the working file or the PR description and tick it as steps finish. |
| `notify-user` | Tell the user something that needs attention while they are not watching: a long external wait, a CI result, a blocked step. | No notification tool: state the notice in the chat reply. |
| `load-skill` | Load a named skill's instructions into the current run before following them. | No skill loader: read the skill's `SKILL.md` file directly. |
| `fetch-docs` | Retrieve current documentation for a library, framework, SDK or API before writing code against it. | Use the harness's documentation tool or the vendor's docs page. Never rely on remembered API shapes. |

## Model tiers

| Tier | Use |
|---|---|
| `fast` | Mechanical work with a fixed spec: formatting, mapping, lookups, a coder following a frozen row. |
| `standard` | Judgment against a spec: planning, review, validation, audit. This is the default when a tier is not named. |
| `deep` | A hard design call that `standard` could not settle. Escalate one tier only with a stated reason. |

Each harness maps the tiers to its own models in `harnesses/<key>/tools.md`. A harness with no
equivalent model for a tier uses the nearest available model and says so.
