# Agentic AI, AI coding tools and AI in CI

Extends Step 5's LLM table. Sources: OWASP Top 10 for LLM Applications 2025, OWASP Agentic AI
threats, NIST AI RMF.

## Agents inside the product
- The agent's permissions never exceed those of the user who triggered it; it acts with the user's
  identity, not a shared service super-user.
- Tools read-only by default, explicit action allowlist, per-call and per-day limits on volume and
  value; irreversible or external actions (payments, emails, deletions) require human confirmation.
- Indirect prompt injection: anything the agent reads (reviews, emails, tickets, web pages,
  documents, tool results) can carry instructions — it is data, and it never widens what the agent
  may do.
- Every tool call logged with actor, arguments (redacted) and result for audit.
- Prompt/response logs contain personal data: same protection and retention as any personal-data store.
- Sending personal data to a hosted model provider is sharing with a processor (and possibly a
  cross-border transfer) → contract, data-processing record, privacy sign-off; prefer a deployment
  with no training retention and invocation logs under your control.
- Automated decisions affecting a person (fraud block, credit, cancellation) need an explanation and
  a human review path; using user data to train or fine-tune is a new purpose → escalate.

## AI coding tools and MCP servers
- MCP servers and plugins are third-party code with access to the environment: approved ones only,
  pinned versions, minimal token scopes; their returned content is untrusted.
- Agent rule files (`CLAUDE.md`, `AGENTS.md`, editor rule files) are code: a PR that changes them gets
  review like any other — a malicious rule change is a supply-chain attack.
- AI-generated code passes the same review, tests and scanners; verify every suggested dependency
  exists and is the intended one (slopsquatting).
- No real user data, production dumps, secrets or `.env` contents pasted into an assistant.

## AI in CI (automated PR review, issue triage bots)
- Issue and PR content is untrusted input; a job that feeds it to a model gets no secrets and no write
  token when the input can come from a fork or an outsider.
- The model's output never runs as a shell command or merges code without a human gate.
