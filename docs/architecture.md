# SOS Bharat v3: architecture

Status: draft, 2026-12-21. Applies to `backend-v3` (server) and `frontend-v3` (app).
The old system (NestJS + MySQL, Vue/Quasar/Capacitor) is documented in
[legacy-inventory.md](legacy-inventory.md). The HTTP/WebSocket contract between the two v3
projects is [api.md](api.md).

## Goals

1. Same features as v2, then more. The schema is cleaned up (snake_case, proper foreign keys and
   constraints, PostGIS types, duplicate tables merged). There are no production users, so **no v2 data is
   carried over** and no backward compatibility is kept: v3 starts with an empty database (decided 2026-12-21).
2. Run comfortably on one small VPS (2 vCPU / 2–4 GB) for the first tens of thousands of users.
3. Much better SOS audio/video than Jitsi: starts in under 2 seconds, survives weak 4G,
   costs the person in danger as little battery and data as possible, and keeps evidence.
4. A clean, professional app on Android, iOS and the web from one codebase.
5. Every feature ships with tests; the UI is checked with screenshots before release.

## Hard rule: free and open source only

The project has no funding. Every component must be open source (self-hosted) or free with no
paid tier we depend on. Before adding any dependency or service, check its licence and pricing.

- LiveKit: self-hosted server (Apache 2.0) only, never LiveKit Cloud. Oban: open-source edition only, never Oban Pro.
- Maps: OpenStreetMap via `flutter_map` (no Google Maps). Tile source configurable (self-hosted tiles later).
- Push: FCM (free) for Android/iOS; standard VAPID web push for the web.
- Storage: S3 API behind a behaviour; local disk or SeaweedFS (Apache 2.0) when no S3 is configured.
- OTP: keep the **existing SMS gateway** (decided 2026-12-21), behind an `SmsProvider` behaviour; dev/test log the code instead of sending.
- No Smartlook or paid analytics; self-hosted PostHog/Umami later if needed.
- News: mediastack free tier plus free RSS feeds.

## Stack

| Layer | Choice | Why |
|---|---|---|
| App | **Flutter** (Android, iOS, web) | One UI codebase, native performance, same as BizChat so the team shares knowledge and packages. |
| App state / routing | Riverpod, go_router | Testable, no global singletons, deep links for notifications. |
| Server | **Elixir / Phoenix 1.8** (Bandit) | The BEAM holds hundreds of thousands of idle WebSockets in a few hundred MB, isolates failures per process, and has PubSub/Presence built in: exactly what SOS fan-out, live location and call signalling need. Same as BizChat's server. |
| Database | **PostgreSQL 17 + PostGIS** | "Who is within 5 km of this SOS" and "nearest posts" are GiST-indexed `ST_DWithin` queries on `geography(Point)`, far better than MySQL's spatial support. One database, no Redis. |
| Background jobs | **Oban** (in Postgres) | SOS escalation timers, push fan-out, news fetching, scheduled deletions: retried and survive restarts, no extra service. |
| Media: SOS broadcast, group calls | **LiveKit** (self-hosted SFU, one Go binary) | The person in danger uploads **once**; the SFU forwards to every contact and volunteer. Simulcast and adaptive bitrate for weak networks, official Flutter SDK, built-in TURN on 443, and Egress can record the stream to S3 as evidence. |
| Media: 1:1 calls (volunteer ↔ person, contact ↔ person) | **WebRTC peer-to-peer** (flutter_webrtc), signalled over a Phoenix Channel, **coturn** relay only when direct fails | Costs the server nothing when phones connect directly (most cases). Same design as BizChat calls. |
| Files | S3 API (DigitalOcean Spaces today, SeaweedFS self-hosted, or local disk) via presigned URLs | The app uploads directly; the server never streams file bytes. |
| Push | FCM (Android, iOS via APNs, web) | As today. |
| SMS / OTP | Existing SMS gateway behind a behaviour; dev logs the code | As today. |

Ruled out: Jitsi (heavy: Prosody + Jicofo + JVB, Java, ~1.5 GB+, and an iframe/native SDK we can't style);
pure P2P for SOS broadcast (the victim's phone would upload one stream per viewer);
mediasoup (no official Flutter client); Rust server (leaner per request, but slower to build and
the media load is in LiveKit anyway); Redis (Postgres + BEAM cover it).

## Media design (the main improvement)

```
                         ┌──────────── LiveKit SFU (room "sos-<id>") ───────────┐
Person in danger ──1×up──►  forwards simulcast layers  ──► contacts, volunteers  │
 (camera+mic or mic only)│  Egress ──► S3 recording (evidence, if enabled)       │
                         └───────────────────────────────────────────────────────┘
Volunteer ◄──── WebRTC P2P (coturn relay if needed) ────► Person in danger   (1:1 "talk" call)
          ◄──── Phoenix Channel "call:<id>" carries offer/answer/ICE ────►
```

- **SOS broadcast**: when an SOS is raised the server creates LiveKit room `sos-<eventId>` and
  returns a publish token to the person in danger. The app publishes audio immediately
  (audio-first: works on 2G-grade links) and video if enabled (`streamAudioVideoOnSos`), with
  simulcast (180p/360p/540p) and `adaptiveStream`/`dynacast` so viewers pull only what they can show.
  Contacts and accepted volunteers get subscribe-only tokens (they may unmute to talk back if the
  person allows it). The room closes when the SOS is resolved or cancelled.
- **Evidence recording**: if `startAudioVideoRecordOnSos` is set, the server starts a LiveKit
  Egress (room composite, audio+video) to S3 and stores the object key on the SOS event. As a
  fallback the app also records locally and uploads in chunks with presigned URLs (works even if
  the live stream fails).
- **1:1 calls**: direct P2P WebRTC with ICE servers from `GET /api/calls/ice` (time-limited
  coturn credentials, shared-secret scheme). Signalling over the `call:<callId>` channel.
- **Live location**: the person in danger's location streams over the `sos:<eventId>` channel
  every few seconds (not over WebRTC), so responders see movement even with no media.

Server footprint for a small VPS: Phoenix ~150 MB, Postgres ~300 MB, LiveKit ~100 MB + bandwidth,
coturn ~20 MB. A 360p SOS stream is ~400 kbit/s per viewer from the SFU.

## Extensibility: SOS trigger sources and device integrations

The app must be ready for more ways to raise an SOS: a Bluetooth panic button (long press),
a smartwatch, a volume-button pattern, shake, a voice phrase, a home-screen widget, a
notification action. The SOS flow itself must not change when a new source is added.

**App side** (`lib/core/sos_triggers/`):

```dart
abstract class SosTriggerSource {
  String get id;              // "app_button", "ble_button", "volume_keys", "shake", "widget"...
  String get displayName;
  Future<bool> isSupported(); // platform/hardware check
  Future<void> start();       // begin listening (may need permissions)
  Future<void> stop();
  Stream<SosTriggerEvent> get events; // emits when the user asks for help
}
```

- A `SosTriggerRegistry` holds every source; the user enables/disables each in Settings
  (persisted locally and mirrored to the server as device settings).
- Every source emits into one `SosController.trigger(source:, kind:)`; the controller owns the
  countdown, cancel window, location capture, API call and media start. Sources never call the API.
- `kind` is `immediate` (e.g. long press held 3 s) or `with_countdown`; a silent mode (no
  sound/flash on the phone) is a per-source option because a visible alarm can endanger the person.
- **BLE buttons** (`ble_button` source, using the open-source `flutter_blue_plus`): pair from
  Settings → Devices; a device profile maps a GATT characteristic/notification pattern
  (single, double, long press) to an action. Profiles are data (JSON), so supporting a new
  button model means adding a profile, not code. Android keeps listening through a foreground
  service while an SOS-capable device is paired.
- Only `app_button` is required for parity; the registry and the BLE source with one generic
  profile ship in v3.0, the rest are follow-ups.

**Server side**: `sos_events.trigger_source` (string) and `trigger_device_id` record how each SOS
was raised; `user_devices` stores paired accessories (type, name, identifier, profile, last seen).
Other integrations (SMS gateway, push, storage, news sources, maps tiles) are each behind an
Elixir behaviour with a config-selected implementation, so adding one is a new module plus config.

## Everything runtime-configurable: apps only know the API URL

Infrastructure changes often during development (buckets and CDNs are created and deleted to save cost), and store
releases are slow. So:

- **App and admin are built with exactly one setting: the API base URL** (keep a stable domain such as
  `api.sosbharat.com` and move servers behind DNS). Everything else comes from `GET /api/v1/config` at start-up,
  cached on the device with an ETag and refreshed in the background:
  socket URL, media CDN base, LiveKit URL, ICE/TURN, map tile URL and attribution, SOS timings, feature flags,
  app versions/store links, web-push (VAPID/Firebase web) config. Native Firebase files (`google-services.json`,
  `GoogleService-Info.plist`) are the only exception: the platform needs them at build time, and the Firebase project doesn't change.
- **No absolute media URLs are stored in the database.** Only storage keys are stored (`posts/123/abc.webp`). Every API response
  builds full URLs at response time from the *current* storage settings, so a new CDN applies instantly to every app.
- **Storage settings are runtime settings**, editable in admin (System → Storage):
  - fields: provider (`local` disk on the VPS, served by nginx at `/media`; or `s3`-compatible: DigitalOcean Spaces,
    SeaweedFS, MinIO, R2…), endpoint, region, bucket, key prefix, access key, secret key, public/CDN base URL
  - secrets are stored encrypted (AES-GCM with a key from env `SETTINGS_ENCRYPTION_KEY`)
  - env vars are only the first-boot defaults
  - a "Test connection" action uploads, reads and deletes a probe file before saving
  - changes apply without restart and are audit-logged.
- **Moving or deleting a bucket without losing media**: `mix sos.media.migrate --to <profile>` (and an admin button
  that runs it as an Oban job with progress) copies every referenced key from the current storage to the new one, then
  switches. When an object is missing (e.g. the old bucket was already deleted), the API returns
  `null` for that image, so the app shows a neutral placeholder instead of a broken image.
- **What a bucket needs**: public read on the photo folders only (`avatar`, `post`, `catalog`, `shop`, under the prefix if one is
  set), never on `sos_recording`; CORS allowing `PUT` and `GET` from the web app's address. Example policy:
  `infra/minio-policy.json`. SOS recordings need S3 storage; with `local` they are not made.
- **The cheapest option**: `local` storage on the same VPS disk (with nginx caching headers), which needs no paid
  bucket at all. Switch to S3 or a CDN later from admin, with migration.
- The admin web app reads socket, tile and CDN settings from `/config` too, and its Content-Security-Policy allows
  `img-src 'self' https: data: blob:` so a new CDN domain needs no rebuild.

## API standards (new design, not a copy of v2)

v3 keeps v2's **features and business rules**, not its URLs or payloads. The generic v2 CRUD
layer (qnatk: the client sending model names, filters and includes) is **dropped**: clients
only get purpose-built endpoints, so the server decides what is readable and writable.

- **REST, versioned**: everything under `/api/v1`. Plural resource nouns
  (`/api/v1/sos-events/{id}/responders`), standard verbs, `snake_case` JSON, ISO-8601 UTC times,
  coordinates as `{ "lat": .., "lng": .. }`.
- **Contract first**: an OpenAPI 3.1 spec generated from the code (`open_api_spex`, Apache 2.0),
  served at `/api/v1/openapi.json`, with Swagger UI in dev. Requests are validated against it.
  The Flutter API models are written to match it, and contract tests check them.
- **Errors**: RFC 9457 `application/problem+json`
  (`type`, `title`, `status`, `detail`, `errors` per field, `code` machine-readable).
- **Pagination**: cursor-based (`?cursor=&limit=`, response `{ data, next_cursor }`), limit ≤ 50.
  No offset paging on feeds.
- **Auth**: OTP sign-in returns a short-lived access JWT (15 min) plus a rotating refresh token
  (30 days, stored hashed, one per device, reuse detection revokes the family). Logout and
  "sign out other devices" revoke refresh tokens. Admin uses a separate audience and its own
  roles/permissions. WebSocket connect uses the access token.
- **Security**:
  - Rate limits per IP and per phone, in Postgres or ETS, no Redis: OTP send 3 per 15 min per phone,
    OTP verify 5 attempts then lockout, plus write-heavy endpoints.
  - OTPs stored hashed with expiry. Every list or read is scoped to the current user.
  - Strict input validation with changesets and length limits.
  - CORS allow-list, security headers, no stack traces in prod.
  - Presigned uploads restricted to content type and maximum size.
  - Every request carries a request id that also appears in the logs.
  - The audit log covers SOS lifecycle and admin actions.
  - Phone numbers are normalised to E.164.
- **Idempotency**: `POST /sos-events` (and other critical writes) accept an `Idempotency-Key`
  header so a retry on a flaky network never raises two SOS events.
- **Performance**:
  - PostGIS `geography` columns with GiST indexes, and `ST_DWithin` for radius queries.
  - Keyset pagination. No N+1 queries: preload or join.
  - Counters (likes, comments) are kept on the row and updated in the same transaction.
  - `ETag`/`If-None-Match` on cacheable GETs (news, config). Gzip responses.
  - Fan-out (push to volunteers) runs in Oban jobs, never in the request.
  - SOS creation answers in under 200 ms. Everything else is asynchronous.
- **Realtime**: Phoenix Channels for live SOS location, status, responders, calls and
  notifications. The client polls only as a fallback.
- **Observability**: Telemetry metrics, structured JSON logs, `/health/live` and `/health/ready`.

## Server layout (`backend-v3`)

Phoenix contexts under `lib/sos_bharat/`, one per domain; web layer under `lib/sos_bharat_web/`.

| Context | Owns |
|---|---|
| `Accounts` | users, OTP, JWT, devices/FCM tokens, profile, referrals/ambassadors, account deletion |
| `Safety` | emergency contacts, volunteer locations, SOS events, responders, escalation, feedback/rating, incidents |
| `Media` | LiveKit tokens/rooms/egress, ICE credentials, presigned uploads |
| `Community` | posts, comments, replies, likes, shares, daily limits, nearby feed, business catalog |
| `News` | news articles, translations, categories, fetch job |
| `Rewards` | points rules, points ledger, leaderboard, certificates |
| `Notifications` | in-app notifications, push sending (FCM) |
| `Admin` | admins, roles/permissions, system config, suggestions |

Realtime: `UserSocket` (JWT) with channels `user:<id>` (personal events), `sos:<eventId>`
(live location, status, responders), `call:<callId>` (P2P signalling).

## App layout (`frontend-v3`)

```
lib/
  app/          app widget, router, theme (design tokens), localisation setup
  core/         api client (dio), auth/session storage, socket, location, push, media services
  features/<x>/ data/ (repository, models), application/ (providers), presentation/ (screens, widgets)
  shared/       reusable widgets (buttons, cards, empty/error/loading states, avatars)
test/           unit + widget + golden tests
integration_test/  end-to-end flows against a running backend-v3
```

Languages: English, Hindi, Gujarati (as v2).

## Admin (`admin-v3`)

A separate web app at `/home/gowrav/Development/sosbharat/admin-v3`, replacing `frontend-admin`.

- **Vue 3 + Quasar 2 + TypeScript (Vite), web only.** The team already knows this stack, and Quasar's
  data tables, forms and layout suit an internal console. Flutter is kept for the public app,
  where native features matter; for an admin console the web is enough.
- The admin app talks only to `/api/v1/admin/*`, using a separate token audience and per-role permission strings.
- Its API client is generated from `/api/v1/openapi.json` (openapi-typescript, MIT), so the admin types match the server.
- Screens:
  - live SOS monitor (map with active events, responders, escalation level)
  - users (search, block, limits, ambassador)
  - post moderation (reports, hide, priority)
  - news (CRUD and translations, sources)
  - point rules and leaderboard
  - system config (SOS timings, radius, versions, review accounts, RSS feeds)
  - admins and roles
  - audit log, stats dashboard
- Built after the backend's admin API exists. It uses the same quality bar: unit and component tests (Vitest),
  end-to-end tests (Playwright), and a UI review.

## Quality bar

- Backend: ExUnit tests for every context function and controller (happy path + auth + validation);
  geo queries tested against real PostGIS; `mix format`, `mix credo`, warnings as errors.
- App: unit tests for repositories/providers, widget tests for every screen, golden tests for
  the main screens in light/dark and in Hindi, integration tests for login → SOS → resolve.
- UI/UX review: the web build is driven with Playwright at phone size; screenshots of every
  screen are reviewed for spacing, contrast (WCAG AA), tap targets (≥48 dp), empty/error/loading
  states and text overflow in Hindi/Gujarati.
