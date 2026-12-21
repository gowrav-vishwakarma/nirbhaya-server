# Security: threat model and controls

SOS Bharat handles people in danger: their location, their emergency contacts, live audio/video.
The main risks are (1) someone tracking or impersonating a user, (2) an SOS that silently fails,
(3) leaking who is where, and (4) abuse (spam, fake SOS, brute force). This document lists the
controls in the v3 API and where they live.

Report vulnerabilities privately to the maintainers; do not open public issues.

## Assets and actors

| Asset | Why it matters |
|---|---|
| Live and historical SOS location, recordings | physical safety of the person in danger |
| Phone numbers, emergency contacts, volunteer places (often a home) | stalking, harassment |
| Sessions (access/refresh tokens), admin accounts | full account / platform takeover |
| Push tokens, SMS gateway credit | spam, cost |

Actors: anonymous internet clients, signed-in users (honest or abusive), alerted
contacts/volunteers, admins with limited roles, a compromised admin browser, a stolen phone.

## Authentication

- **OTP login.** 6 digits from `:crypto.strong_rand_bytes` (rejection-sampled, no modulo bias),
  valid 5 minutes, stored only as HMAC-SHA256 with a server pepper (`OTP_PEPPER`), compared with
  `Plug.Crypto.secure_compare`. 5 wrong attempts burn the code. Sending is limited to 3 per
  15 min per phone and 10 per hour per IP; verifying to 10 per 15 min per phone.
  Review/test accounts come from `system_config.review_accounts` and send no SMS.
- **Tokens.** Access JWTs (HS256 pinned, `iss`/`aud`/`exp`/`nbf` checked) last 15 minutes. User
  and admin tokens use different keys and audiences, so neither works in place of the other.
  Refresh tokens are 256-bit random values stored as HMAC-SHA256 (`REFRESH_TOKEN_PEPPER`); each
  use rotates the token, and reusing an old one revokes the whole token family (theft detection).
- **Blocked users** are refused at sign-in, in the token plug on every request and at socket
  connect; blocking revokes sessions and disconnects live sockets.
- **Admins.** bcrypt passwords (≥ 12 characters), 5 failures → 15 minute lockout, rate limit per
  IP+email, optional TOTP (secret encrypted with AES-256-GCM, `TOTP_ENCRYPTION_KEY`). New admins
  get a one-time 72-hour setup link instead of a password. The admin refresh token is only in an
  httpOnly, Secure, SameSite=Strict cookie scoped to `/api/v1/admin/auth`; refresh/logout also
  check the `Origin` header against `ADMIN_ORIGINS`.

## Authorization

- One module decides everything: `SosBharat.Policy.authorize(action, actor, resource)`. Every
  controller action and channel join/`handle_in` goes through it; tests prove user A can't read or
  change B's contacts, places, SOS events, alerts, posts, orders, calls, uploads or join B's
  channels. Resources of other users answer 404 (not 403) so ids can't be probed.
- **Local commerce:** only the owner edits a shop, its sections and items. Orders are visible to
  the buyer and the shop owner only. The shop sees the buyer's phone and delivery address only
  after accepting. Prices are always recomputed on the server from the current catalog. Orders
  are idempotent (`Idempotency-Key`) and limited to 10 per buyer per hour and 3 open per shop.
- **SOS visibility:** only the owner, their emergency contacts and people alerted for that event.
  Only the owner moves the location, cancels or resolves; contacts may escalate.
- **LiveKit tokens** are scoped to one room (`sos-<id>`), last 2 hours, and only the owner may
  publish camera/microphone; accepted responders and contacts may publish audio only; admins
  watching get hidden, subscribe-only tokens (audited). Tokens are refused once the SOS is closed.
- **Admin permissions** are explicit strings per role (`sos.read`, `users.block`, …); every admin
  write and every SOS watch is written to `audit_log`.

## Abuse limits

Rate limits (Hammer, per user or IP): SOS creation 5/hour (idempotent retries don't count, and
`Idempotency-Key` makes retries safe), posts, comments, likes, uploads, calls, contacts, plus a
general write limit. Daily post/like/comment quotas per user (IST day) are enforced in the same
transaction as the write. Under-13 users can't use the community.

## Privacy

- `GET /volunteers/nearby` returns only bearing, rounded distance, profession and points: never
  ids or coordinates.
- Post locations are rounded to ~100 m and removed entirely when `show_location` is false.
- SOS location trails are deleted `retention.sos_location_days` (default 90) days after the SOS
  closes; the event keeps no coordinates afterwards.
- Account deletion: 30-day grace period, then an Oban job deletes the user's rows and uploaded
  files. Admin deletion uses the same job immediately.
- Logs: `filter_parameters` masks phone, code, otp, token(s), password, push_token, totp_code,
  secret; phones in log lines are masked (`+91******3210`); OTP codes are only printed by the
  dev SMS provider in dev. Production logs are JSON.

## Input handling

- All SQL goes through Ecto with bound parameters; the few raw queries (feed ranking,
  leaderboard, volunteer search, daily quotas) are constant strings with `$n` parameters. No
  `String.to_atom` on input.
- Request bodies are limited to 1 MB (JSON only); websocket frames to 64 KB; call signalling
  messages to 16 KB; channel location pushes to 2 per second.
- Uploads: purpose-specific content-type allow-list and size limit; with S3 the content type and
  exact length are part of the presigned signature; `/uploads/{id}/complete` checks the object
  exists; an upload can only be used by its owner for its purpose. Local dev storage uses
  HMAC-signed URLs and refuses paths outside its directory.
- RSS parsing disables XML entity expansion (no XXE / billion laughs).
- Errors are RFC 9457 problem+json and never include stack traces.

## Transport and deployment

- Production forces HTTPS (HSTS, `x-forwarded-proto` from nginx), security headers on every
  response (nosniff, frame deny, referrer policy, CSP for served media), CORS allow-lists
  (credentials only for `ADMIN_ORIGINS`), websocket `check_origin` limited to the API host and the
  configured origins.
- The client IP comes from `X-Real-IP` only when `TRUST_PROXY=true` (nginx is the sole entry).
- Boot fails in production if any secret is missing, shorter than 32 bytes, a dev default, or
  if the user and admin JWT keys are equal.
- The release runs as a non-root user; the Docker service has a read-only root filesystem and
  `no-new-privileges`; the API binds to loopback behind nginx. coturn refuses relaying to private
  networks.

## Checks in CI / pre-commit

`mix precommit`: `compile --warnings-as-errors`, `deps.unlock --check-unused`, `format
--check-formatted`, `credo`, `sobelow --config`, `deps.audit` (mix_audit), `hex.audit`, tests.

Sobelow findings marked with `# sobelow_skip` were reviewed:

| Where | Finding | Why it is safe |
|---|---|---|
| `Community.use_quota/2`, `Safety.volunteers_nearby/2`, `Rewards.shared_leaderboard/2` (scope filter chosen from a fixed map), `Bench.seed/1`, `Bench.cases/0` (bench-only, constant SQL and seed constants) | SQL.Query | constant SQL, values bound as parameters |
| `MediaController.show/upload`, `Storage.Local.delete/1` | Traversal, ContentType | dev-only local storage: keys pass `Storage.Local.path/1` (stays inside the upload dir), writes need a valid HMAC signature, media served with CSP `default-src 'none'` and nosniff |
| `Release.seed/0`, `E2E.seed/0` | RCE.CodeModule | evaluates the release's own `priv/repo/seeds.exs`, a fixed path |
| endpoint sockets | Config.CSWH (ignored) | `check_origin` is set in `config/runtime.exs` for production |

## Known gaps / next steps

- No device attestation (Play Integrity / App Attest) yet; OTP + rate limits only.
- SMS gateway is called over HTTP because its HTTPS endpoint serves an incomplete certificate
  chain; switch `SMS_BASE_URL` to HTTPS when the provider fixes it.
- Rate limits are per node (ETS). With more than one API node, move them to Postgres or add sticky
  routing.
