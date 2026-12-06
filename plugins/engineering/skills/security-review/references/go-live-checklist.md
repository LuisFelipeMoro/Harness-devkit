# Go-live checklist (`--go-live`)

**B** = blocking: the service does not ship without it, unless a written risk acceptance names an
owner and a date. **R** = recommended. Mark each ✅ / ❌ (becomes a finding) / N/A with evidence —
a `file:line`, a scan result, or "not verifiable from the repo" (goes under Could not verify).

## Governance
- [ ] B — Technical and business owners named; criticality classified
- [ ] B — Threat model reviewed (Rigor High) — data flows, trust boundaries, abuse cases
- [ ] B — Data-processing record updated when personal data is handled; privacy impact assessment if required
- [ ] B — Third parties receiving data reviewed and under contract
- [ ] R — Security decisions recorded as ADRs; a SECURITY.md (disclosure contact) in the repo

## Code and tests
- [ ] B — Zero open CRITICAL/HIGH from SAST, SCA, secret scan, IaC and workflow scans
- [ ] B — Cross-user authorization tests passing for every endpoint with user data
- [ ] B — DAST against staging for internet-facing apps; browser-side checks (cookies, tokens in URLs, third-party requests, console leaks) follow `coding-pipeline/references/browser-verification.md` against localhost or named staging only
- [ ] B — Penetration test for a new critical, payment, identity or sensitive-data app
- [ ] R — SBOM generated and stored with the artifact

## Identity and access
- [ ] B — Authentication and sessions per `authn-authz-session.md`; MFA on admin access
- [ ] B — Least-privilege IAM/RBAC reviewed; no static cloud keys
- [ ] B — Human production access via SSO, just-in-time, logged

## Data
- [ ] B — Encryption in transit (TLS 1.2+, verified) and at rest (KMS) on every store
- [ ] B — Field-level encryption for sensitive data, or it is not stored
- [ ] B — No personal data in logs, traces or analytics — verified in staging with synthetic data
- [ ] B — Retention configured and the disposal job running
- [ ] B — Data-subject requests (access, deletion) cover this service
- [ ] B — No real production data in non-production

## Environment
- [ ] B — Public exposure only behind a WAF; no sensitive port open to the internet; no SSH
- [ ] B — Secrets in the secrets manager with rotation defined
- [ ] B — Metadata service hardened (IMDSv2), containers non-root, images scanned and pinned by digest
- [ ] B — Security headers and a restrictive CORS policy
- [ ] B — Backups encrypted and a restore tested (services with data)
- [ ] R — Rate limiting / anti-automation on login, signup, recovery, coupons, lookups by identifier

## Detection and response
- [ ] B — Audit trail for personal-data access active and immutable
- [ ] B — Security alerts with an owner (failed logins, mass access denials, exports, anomalous 5xx)
- [ ] B — Runbook: kill switch for the feature, secret rotation, incident contact
- [ ] R — Security dashboard for the service

Sign-off: technical owner · business owner · security owner (Rigor High) · privacy owner (when an
impact assessment exists).
