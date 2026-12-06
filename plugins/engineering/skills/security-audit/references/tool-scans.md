# Step 2 — Scanner sensors

Scanners find candidates; the review adjudicates them. Run every row whose trigger matches the
target, from the repo root, with stdin closed (`</dev/null`). Record the exact command, its exit
code and the count of confirmed vs dismissed hits in the report's Tools table.

- Tool not on `PATH` → `UNMEASURED — not installed` in the table, plus the install hint. Never
  install a tool without the user's OK, never report a missing tool as clean.
- A flag rejected by the installed version → run `<tool> --help`, adapt, and record the command
  that actually ran.
- Diff target → scope each tool to the changed files or the commit range where it supports it;
  secrets always scan the range, because a secret deleted in a later commit is still leaked.
- Never send code to a hosted scanning service, and never run DAST against an environment the user
  did not name. Prod is never a DAST target.
- Redact on output: secret scanners run with their redact flag; the report quotes the rule and the
  location, never the value.

## Always

| Concern | Tool | Command |
|---|---|---|
| Candidate patterns (injection, XSS, SSRF, weak crypto, secrets in logs, debug flags) | devkit sensor | `bash coding-pipeline/scripts/verify/security-scan.sh --diff <base>` (diff) or `… security-scan.sh <path>` |
| Secrets in tree and history | gitleaks | `gitleaks git --redact --no-banner --log-opts="<base>..HEAD"` (diff) · `gitleaks dir --redact --no-banner <path>` |
| Secrets, verified-live check | trufflehog (alternative) | `trufflehog git file://. --since-commit <base> --only-verified --no-update` |
| SAST, multi-language | semgrep | `semgrep scan --config p/default --config p/secrets --metrics=off --error <path>` |

## By stack — dependency vulnerabilities (SCA)

| Stack | Command |
|---|---|
| Any lockfile (cross-ecosystem) | `osv-scanner scan source -r .` |
| Go | `govulncheck ./...` |
| Node | `npm audit --audit-level high` (or `pnpm audit --audit-level high`) |
| Python | `pip-audit` (`-r requirements.txt`, or inside the project venv) |
| Rust | `cargo audit` |
| PHP | `composer audit` |
| Java/Kotlin | `osv-scanner` on the lockfile, or the OWASP dependency-check plugin the build already has |

## By surface

| Trigger | Tool | Command |
|---|---|---|
| `.github/workflows/` touched | zizmor | `zizmor --min-severity medium .github/workflows/` |
| `.github/workflows/` touched | actionlint | `actionlint` |
| Dockerfile, IaC, Kubernetes manifests, Helm | trivy | `trivy config --severity HIGH,CRITICAL --exit-code 1 .` |
| Same, policy depth | checkov (alternative) | `checkov -d . --quiet --compact` |
| A built image to ship | trivy | `trivy image --severity HIGH,CRITICAL --ignore-unfixed --exit-code 1 <image>` |
| Release artifact | syft | `syft <image-or-dir> -o cyclonedx-json` — an SBOM, kept with the artifact |
| `--go-live`, the user named a staging URL | OWASP ZAP baseline | `docker run --rm -t ghcr.io/zaproxy/zaproxy:stable zap-baseline.py -t <staging-url>` |

## Routing a result

- Confirmed hit → a finding at the severity in SKILL.md § Severity, with the scanner's rule id as
  part of the evidence.
- Dismissed hit → one line under the Tools table: location, rule, why it is not reachable or not
  attacker-controlled.
- A committed secret → CRITICAL, even if later deleted; the fix is rotate, then remove, then add the
  pattern to the pre-commit secret scan.
- Exit codes other than 0/1 (crash, network error, unparseable output) → `UNMEASURED — <reason>`.

## Recommend wiring, do not wire

When a sensor is missing from the project's own pipeline, list it as a MEDIUM finding with the
place it belongs: secret scan in pre-commit and CI (plus the forge's push protection), SAST and SCA
on every PR and on a schedule, IaC/workflow scans on the PRs that touch those files, image scan
before push to the registry.
