# Cryptography, tokenization and secrets

Never invent cryptography: use the language's high-level library (libsodium, Tink, Python
`cryptography`, JCA with AES-GCM) and the cloud KMS. Algorithms are a team standard, not a per-PR
choice.

## What to use for what

| Need | Use | Finding if you see |
|---|---|---|
| User password | Argon2id (or bcrypt cost ≥ 12, scrypt), library-managed salt | MD5, SHA-1, plain SHA-256, no salt, reversible encryption |
| Encrypt a sensitive field (document, bank account) | AES-256-GCM via envelope encryption with a KMS data key | ECB, fixed IV, key in code, Base64 presented as encryption |
| Look up by an encrypted value | separate index column: HMAC-SHA-256 with a vault-held pepper, input normalised first | unkeyed hash — low-entropy identifiers fall to a dictionary |
| Pseudonymise for analytics | HMAC with a per-purpose key, or a random token with a protected mapping table | plain hash of email or identifier |
| Webhook/message integrity | HMAC-SHA-256, constant-time compare, timestamp window against replay | `==` comparison, no timestamp |
| Random token (reset, invite, API key) | CSPRNG (`secrets`, `crypto.randomBytes`, `crypto/rand`, `SecureRandom`), ≥ 128 bits | `Math.random`, `random`, `math/rand`, UUIDv1, timestamps |
| JWT | asymmetric (ES256/EdDSA/RS256), fixed `alg`, validate `exp`/`iss`/`aud`, short life | `alg: none`, weak HS256 secret, personal data in the payload (it is only Base64) |
| TLS | 1.2+ (prefer 1.3), AEAD suites, certificate verified | `verify=False`, `InsecureSkipVerify`, `rejectUnauthorized: false`, TLS 1.0/1.1 |

## Encryption at rest — layers
1. **Storage** (always): databases, volumes, object storage, queues, caches, backups and snapshots
   encrypted with KMS. Protects against leaked media, not against someone who can query.
2. **Field level** (high-risk personal data): protects against a DB dump, broad read access, an
   analytics replica.
3. **Do not store** (best): tokenize with the provider (cards), or keep a reference to another system.

## Keys
- One KMS key per application or data domain; key policy separates who encrypts from who administers;
  automatic rotation on.
- Production and non-production keys separate; data encrypted under a prod key never goes to staging.
- Key usage logged; alert on anomalous `Decrypt` volume.
- Deleting a key is crypto-shredding: useful for disposal, catastrophic by mistake.

## Secrets
- Only in a vault (cloud secrets manager, parameter store with a KMS key, HashiCorp Vault), injected
  at runtime by the workload's identity — never in code, Dockerfile, plain IaC, a committed
  compose file or an image layer.
- `.env` ignored by git; `.env.example` with no values.
- Rotation defined: database credentials by the secrets manager, third-party keys by a documented
  procedure; human credentials never in an app.
- **Leaked (commit, log, ticket, chat)? Rotate first, then clean up.** History rewrite does not undo
  a clone.
- Secrets never printed in logs, errors, CI output or the agent's reply.
