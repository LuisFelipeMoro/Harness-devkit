# OWASP API Security Top 10:2023 and ASVS 5.0

## ASVS level the target must meet

ASVS is the verifiable-requirements list behind the Top 10. State the level in the report:
- **L1** — any application.
- **L2** — any application that handles personal data. The default for a production service.
- **L3** — payment, identity, health or other high-value / high-risk data.

## API table

| ID | Check |
|---|---|
| API1 Broken Object Level Authorization | Every object read or write filtered by owner/tenant taken from the session: `WHERE id = :id AND owner_id = :current_user`. Opaque ids slow enumeration but never replace the check. |
| API2 Broken Authentication | Tokens expire; `alg`, `iss`, `aud`, `exp` validated against fixed values; no token in a URL. |
| API3 Broken Object Property Level Authorization | Explicit output DTO per use case (never serialize the entity — leaks password hashes, internal flags, other people's data); input DTO allowlists writable fields (no `role`, `is_admin`, `price`, `owner_id` from the client). |
| API4 Unrestricted Resource Consumption | Rate limit per user/IP/key; pagination with a hard maximum; payload, upload and batch size limits; timeouts on downstream calls. |
| API5 Broken Function Level Authorization | Admin functions on separate routes with a server-side role check; hiding a button is not a control. |
| API6 Unrestricted Access to Sensitive Business Flows | Anti-automation on flows with value: signup, checkout, coupons, inventory reservation, lookups by personal identifier. |
| API7 Server-Side Request Forgery | Outbound destinations allowlisted; private ranges and cloud metadata (`169.254.169.254`) blocked after DNS resolution; redirects not followed off the allowlist. |
| API8 Security Misconfiguration | CORS allowlist, only the HTTP methods used, security headers, generic errors. |
| API9 Improper Inventory Management | Every API and version catalogued (owner, environment, data exposed); old versions and debug endpoints switched off. |
| API10 Unsafe Consumption of APIs | Third-party responses validated (schema, size) and treated as untrusted; TLS verified; timeout and retry with backoff. |

## Over-exposure in responses — the most common personal-data leak

- Never return a database entity directly; listings return only what the screen needs, masked.
- GraphQL: field-level authorization, depth and complexity limits, introspection off in production.
- Validation and error messages never echo the personal data they received.

## Tests to demand

For every endpoint that serves user data: user A requesting B's resource → 403/404. Insufficient
role on an admin route → 403. Expired token, bad signature, swapped `alg` → 401. A missing test is a
finding against the test suite, not only a suggestion.
