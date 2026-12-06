# Security review — Scope Map sub-agent call

## Step 1 dispatch template

```text
Agent(
  subagent_type: "Explore",
  model: "haiku",
  prompt: "Map [target]. Read-only: do not edit, create or delete files; run no command that
  changes state. Return, each with file:line:
  1. Entry points (HTTP/GraphQL/gRPC endpoints, CLI, queue consumers, webhooks, file uploads, cron jobs)
  2. Auth/authz boundary files (middleware, guards, policies, tenant filters)
  3. External integrations (APIs, DBs, caches, queues, email/SMS, LLM providers, third-party SaaS)
  4. Personal or sensitive data fields (names, emails, phones, addresses, documents, card/bank data)
     and where each is stored, logged, sent or cached
  5. Secret usage sites (env vars, vault, credential handling)
  6. Hardcoded API keys/passwords/tokens/connection strings/private keys (grep-based scan) — report
     the location and the kind only, never the value
  7. Whether .env.example contains real values
  8. CI/CD workflows, Dockerfiles, Kubernetes manifests, Terraform/CloudFormation files
  9. Whether AI/LLM components are present (SDK imports, prompts, vector stores, agent tools)
  Raw observations only — no PASS/FAIL judgment, no fixes."
)
```

How the returned map routes the review:
- AI/LLM components present → Step 5 (LLM Top 10).
- An HTTP/GraphQL/gRPC entry point → Step 4 (API Top 10).
- Item 8 non-empty → Step 7 (infrastructure and runtime).
- Item 4 non-empty → Rigor High candidate in Step 0, and Step 6 in full.
