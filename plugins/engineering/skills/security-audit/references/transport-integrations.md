# Transport, headers and integrations

## Transport
- TLS 1.2+ (prefer 1.3) on **every** hop: client→edge, edge→app, app→DB, app→cache, app→queue,
  app→third party, service→service. "Internal network" is not an exemption.
- Certificate verification always on. Findings: `verify=False`, `InsecureSkipVerify: true`,
  `rejectUnauthorized: false`, `NODE_TLS_REJECT_UNAUTHORIZED=0`, trust-all managers,
  `CURLOPT_SSL_VERIFYPEER=0`.
- Databases with `sslmode=verify-full` (Postgres) / `ssl-mode=VERIFY_IDENTITY` (MySQL); caches with
  in-transit encryption.
- mTLS or workload identity for sensitive service-to-service and B2B links.
- HSTS `max-age` ≥ 1 year with `includeSubDomains`; HTTP redirects to HTTPS; no mixed content.

## Response headers (web)
`Strict-Transport-Security`, `Content-Security-Policy` (no `unsafe-inline` where avoidable, with
`frame-ancestors`), `X-Content-Type-Options: nosniff`, `Referrer-Policy: strict-origin-when-cross-origin`,
`Permissions-Policy`, `Cache-Control: no-store` on responses carrying personal data.

## CORS
Explicit origin allowlist; never reflect an arbitrary `Origin`; never `*` with credentials; minimal
methods and headers.

## Personal data in URLs — forbidden
Paths and query strings land in load-balancer/CDN/WAF logs, browser history, `Referer` and analytics.
Move identifiers, emails and tokens into a POST body or an opaque id:
`GET /customers?email=…` → `POST /customers/search {email}`.

## Webhooks
- **Receiving**: HMAC signature in constant time, short timestamp window (anti-replay), idempotency by
  event id, provider IP allowlist when published, no data in the URL.
- **Sending**: signed, minimal payload (an id the partner fetches with auth), TLS verified, timeout,
  retry with backoff.
- Third-party responses are untrusted input: validate schema and size.

## Queues and events
- Thin events: ids rather than full personal records; encrypt a field when personal data is required.
- Topics/queues encrypted, access policy per producer/consumer, DLQ with the same protection and short
  retention.
- The event schema marks which fields are personal; a new consumer of such an event is reviewed.

## Messages to users (email, SMS, push)
No full personal or payment data in the body — link to the authenticated area. Action links
(reset, confirm, download) use single-use, short-lived tokens. SPF, DKIM and DMARC (`p=reject` as
the target) on sending domains.

## Files and exports
- Upload: type from content (magic bytes), size cap, malware scan where relevant, stored outside the
  web root under a random name, served through short-lived pre-signed URLs.
- Exports with personal data: generated on demand, encrypted, short-lived URL, audited, never attached
  to email or chat.
- XML: external entities and DTDs disabled (XXE).

## Mobile
Certificate pinning on critical APIs (with a rotation plan), no personal data in device logs,
Keychain/Keystore storage, screenshot blocking on sensitive screens when the risk justifies it.
