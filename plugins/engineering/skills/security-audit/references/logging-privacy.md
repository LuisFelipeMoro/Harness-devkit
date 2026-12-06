# Logging, audit trail, alerting and data privacy

Two different things, both required: **technical logs** (debug, errors, performance) carry **no
personal data**; the **audit trail** (who did what to which data, when, from where) is mandatory for
personal data, append-only, and never contains the data's value.

## Data classes and minimisation
- Classify each field the change touches: public · internal · personal · sensitive personal
  (health, biometrics, children's data, identity documents, precise location) · payment (card data
  falls under PCI DSS — never store PAN/CVV; tokenize with the provider) · secret.
- Collect the minimum: every personal field has a stated purpose and a legal basis under the
  applicable privacy law (GDPR, LGPD, CCPA or local equivalent). The safest data is data you never
  stored — a token, a reference, the last 4 digits.
- Retention defined and enforced by a disposal job; deletion/anonymisation requests reach every
  copy (DB, cache, search index, data lake, backups policy, third parties).
- Never in a URL, file name, visible cache key, analytics event, error message or non-production
  environment. Test fixtures synthetic only.

## Technical logs without personal data
- Log internal ids (user id, order id, correlation/trace id) — never names, emails, phones,
  addresses, documents, card data, tokens, passwords, cookies or the `Authorization` header.
- Forbidden: full request/response bodies, full headers, whole entities (`log.info(user)`), query
  strings with parameters, exceptions that embed the payload.
- **Central redaction** in the logger (structlog processor, pino `redact`, Logback masking layout,
  Serilog destructuring policy, `slog.ReplaceAttr`) with a key list plus regexes as a safety net.
  Entities holding personal data override `toString`/`__repr__`/`String()` to mask.
- APM/tracing/error tracking: body, header and SQL-parameter capture off, scrubbing on (Sentry:
  `send_default_pii=False` plus `before_send`).
- Session replay and heatmap tools mask every input by default.
- Neutralise CR/LF in logged input (log injection).
- Logs have retention, restricted access and encryption at rest — a log store is a database.

## Audit trail
Record: admin/support reads of user data and every "reveal"; create/update/delete of personal data;
consent changes; bulk exports; role and permission changes; login, failed login, MFA, password reset;
handling of data-subject requests.
Fields: UTC time, actor id and type (human/service), action, resource type + id, affected subject
id, result, origin (IP, user agent), reason/ticket, correlation id — **no personal values**.
Storage: append-only and out of reach of the audited (object lock, separate account/role).

## Alerts that reach an owner
- Spikes in failed logins or password resets per account or IP (stuffing).
- Anomalous volume of personal-data reads per user or service (exfiltration), especially back-office.
- Runs of 403/404 across different ids (enumeration/IDOR probing).
- Bulk exports, anomalous key `Decrypt`, secret access outside the usual pattern.
- IAM/permission changes, logging disabled, a bucket turned public.

## Masking for display

| Data | Shown as |
|---|---|
| Email | `j***@e*****.com` |
| Phone | `***-***-4321` |
| Card | `**** **** **** 1234` |
| Government id | last 2–4 characters only |
| Name | first name + initial |
| Address | city/region |
