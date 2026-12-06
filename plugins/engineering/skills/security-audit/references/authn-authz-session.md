# Authentication, sessions and authorization

## Authentication
- Passwords: minimum 8 (prefer 12+), accept 64+, no forced composition rules, checked against a
  breached-password list (NIST SP 800-63B). Stored with Argon2id (or bcrypt cost ≥ 12).
- Credential stuffing: rate limit per account and per IP, progressive delay, a challenge after
  repeated failures, new-device detection.
- Login, signup and recovery responses never reveal whether an account exists.
- Account recovery: single-use random token, expires in minutes, invalidated on use and on password
  change; the old channel is notified when email, phone or password changes.
- Changing email, phone or password requires recent re-authentication.
- MFA offered to users and **mandatory** for any admin, back-office or support access to user data.
  Prefer passkeys/WebAuthn or TOTP; SMS only as a last resort.
- OAuth/OIDC: validate `state` and `nonce`, PKCE for public and mobile clients, validate the ID
  token's `iss` and `aud`.

## Sessions and tokens
- Session cookie: `Secure`, `HttpOnly`, `SameSite=Lax` or `Strict`, `__Host-` prefix; id regenerated
  at login; idle and absolute expiry; logout invalidates server-side.
- Access tokens short-lived (≤ 15 min); refresh tokens rotate with reuse detection.
- Never a token in a URL (proxy logs, history, `Referer`); avoid `localStorage` when an HttpOnly
  cookie works.
- Mobile: tokens in Keychain/Keystore, never in plain preferences.

## Authorization
- One explicit model (RBAC/ABAC) defined in one place, enforced in middleware/policy, deny by default.
- Object-level check on every read and write of user data; the owner id comes from the
  token/session, never from the body or path.
- Multi-tenant: the tenant filter is enforced in the data layer (row-level security, a repository
  that injects it), not remembered per query.
- Admin functions: separate routes, role checked server-side.
- Back-office/support: full user records shown masked by default; "reveal" requires a reason and is
  audited; no free bulk search by personal identifier for roles that do not need it.
- Service to service: workload identity (cloud IAM role, mTLS, OIDC service tokens), least privilege
  per service, no shared credentials between services.
- Roles with access to personal data are reviewable — the code can list who holds which role.

## Tests to demand
Cross-user access → 403/404 per endpoint with user data; insufficient role → 403; expired token,
invalid signature, swapped `alg` → 401.
