# Environments, runtime and infrastructure

## Environment separation
- Dev, staging and production in separate cloud accounts/projects (at minimum separate networks and
  roles), with distinct credentials, keys, secrets and domains.
- No network or IAM path from non-prod into prod; prod never trusts tokens issued for non-prod.
- **Real user data does not leave production.** Staging, previews, analytics sandboxes and laptops use
  synthetic or properly anonymised data.
- Internet-facing staging is a target too: WAF or allowlist plus authentication, no reused prod
  credentials.
- Ephemeral/preview environments: synthetic data, short life, automatic teardown.
- Production changes only through the deploy pipeline; manual access is a logged exception.

## Hardening baseline
- Minimal, current images and machine images with no unneeded services; CIS benchmarks as reference.
- Configuration as code with drift detection.
- Synchronised clocks — logs without trustworthy time are not evidence.
- Framework defaults reviewed: debug off, status/admin/actuator/Swagger guarded, directory listing off.

## Containers
- Minimal base (distroless/alpine/slim) pinned by **digest**; multi-stage build; non-root `USER`;
  no shell or tooling at runtime where possible; image scan blocking fixable CRITICALs; signed.
- No secrets in any layer, `ARG` or `ENV`.

## Kubernetes
- `securityContext`: `runAsNonRoot: true`, `allowPrivilegeEscalation: false`,
  `readOnlyRootFilesystem: true`, `capabilities.drop: [ALL]`, `seccompProfile: RuntimeDefault`.
  Findings: `privileged`, `hostNetwork`, `hostPID`, sensitive `hostPath`.
- Pod Security Admission `restricted` on app namespaces; an admission policy (Kyverno, OPA
  Gatekeeper) enforcing the above and approved registries.
- Requests/limits set; default-deny NetworkPolicies per namespace with explicit allows.
- Workload identity per service account; pods blocked from the node metadata service.
- Secrets from the external secrets manager (CSI driver / External Secrets); cluster secrets
  encrypted with KMS.
- Control plane endpoint private or CIDR-restricted, audit logs on, RBAC minimal, supported version.

## Cloud
- Public exposure only behind a WAF; no sensitive port open to `0.0.0.0/0`; no SSH — use the
  provider's session manager.
- IMDSv2 required (or the provider's equivalent metadata hardening).
- Object storage private with public-access block; databases not publicly reachable; deletion
  protection on data stores and critical stacks.
- Least-privilege IAM per workload; no `*` on actions or resources; no long-lived access keys.
- Threat detection and audit logging on (CloudTrail/GuardDuty or equivalents), with alerts owned.

## Human access
- SSO + MFA everywhere (cloud, forge, CI, observability, databases, clusters, BI).
- Production access just-in-time, time-boxed, approved and logged; reading user data needs a reason.
- Database access through an audited path (IAM auth, managed bastion with recording) — never a
  shared password.
- Access revoked the same day on leave or role change; periodic access review for prod and personal data.

## Resilience
Backups encrypted, immutable (object/vault lock) in a separate account, with restores tested; RPO/RTO
defined for critical apps; retain/snapshot deletion policy on data resources.
