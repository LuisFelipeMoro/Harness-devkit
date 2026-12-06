# Supply chain and CI/CD (OWASP A03:2025, SLSA, NIST SSDF)

## Dependencies
- Lockfile committed; CI installs from it exactly (`npm ci`, `pip install --require-hashes`,
  `go mod download` with `go.sum`, `composer install --no-dev`, `cargo build --locked`).
- A new dependency must earn its place: needed at all? maintained? license compatible? the real
  package and not a typosquat — or a name an AI assistant hallucinated ("slopsquatting")? install
  scripts (`postinstall`)? A package under ~30 days old, or one whose maintainer just changed,
  warrants caution.
- Install scripts disabled where possible (`npm ci --ignore-scripts` plus an allowlist).
- Internal packages from a private registry or proxy, with reserved namespaces against dependency
  confusion.
- SCA on every PR and on a schedule; end-of-life runtimes and frameworks are HIGH with a migration plan.
- SBOM (CycloneDX or SPDX) per build, stored with the artifact — it answers "are we affected?" in
  minutes at the next ecosystem-wide CVE.

## Source forge
- SSO + MFA enforced on the organisation; repos private by default.
- Protected default branch: PR required, approval, required status checks, no force push, no silent
  admin bypass.
- Secret scanning with push protection, dependency alerts, code scanning on.
- CODEOWNERS for sensitive paths and for the workflow directory.
- Automation uses fine-grained, expiring tokens or an app identity — never a person's classic token.

## GitHub Actions (or equivalent CI)
- Third-party actions pinned by **full commit SHA** — a tag can be moved by whoever compromises the
  action's repo.
- Top-level `permissions: contents: read`; elevate only in the job that needs it.
- **Never** `pull_request_target` (or any privileged trigger) that checks out PR code — that runs
  untrusted code with secrets and a write token. CRITICAL.
- Untrusted expressions (`${{ github.event.pull_request.title }}`, branch names, comments) go through
  `env:` before reaching `run:` — otherwise it is script injection.
- Cloud access through OIDC with a trust policy bound to repo + branch/environment; no static cloud
  keys; production deploys behind an environment with required reviewers.
- `timeout-minutes` on every job; self-hosted runners only for trusted private repos, ephemeral.
- Artifacts and caches carry neither secrets nor user data.
- Jobs holding secrets never run for fork PRs.

## Infrastructure as code
- Plan/change set reviewed in the PR; scanned (trivy config, checkov).
- Remote state encrypted with locking and restricted access — state holds secrets; `.tfstate` never
  committed. `sensitive = true` hides output only, not state.
- Third-party modules pinned to a version from a trusted source.
- Findings: `0.0.0.0/0` on a sensitive port, IAM `*` actions or resources, encryption off, public
  buckets, IMDSv1.

## Artifacts and release
- Built reproducibly in CI, never on a laptop; artifacts and images signed with provenance (cosign,
  GitHub artifact attestations; SLSA level 2+ as the target).
- Production deploys only an artifact built from the approved default branch.
- Images only from approved registries, enforced by cluster admission policy.

## Pre-commit to recommend
A secret scanner (gitleaks) pinned by version, plus the project's own linters — and the same scans
in CI, because a local hook can be skipped.
