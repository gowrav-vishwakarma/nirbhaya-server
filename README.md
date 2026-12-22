# SOS Bharat API (v3)

Elixir/Phoenix 1.8 JSON API, Phoenix Channels and background jobs for the SOS Bharat app
(`frontend-v3`, Flutter) and the admin panel (`admin-v3`). PostgreSQL 17 + PostGIS, Oban
(open-source edition), self-hosted LiveKit for SOS audio/video, coturn for 1:1 calls.

- Contract with the apps: [priv/openapi.json](priv/openapi.json) has every endpoint and answer (served at
  `GET /api/v1/openapi.json`, readable at `/api/v1/docs` in dev); [docs/api.md](docs/api.md) has the rules and reasons
- Architecture and decisions: [docs/architecture.md](docs/architecture.md)
- What v2 did: [docs/legacy-inventory.md](docs/legacy-inventory.md)
- Threat model and security controls: [SECURITY.md](SECURITY.md)

## Run it locally

You need Docker only. `bin/mix` runs `mix` inside an Elixir image (host networking).

```sh
docker compose -f infra/docker-compose.yml up -d    # Postgres+PostGIS :55440, LiveKit :7880, coturn :3478
bin/mix setup                                        # deps, create + migrate DB, seeds
DEV_ADMIN_PASSWORD='choose-a-dev-password' bin/mix run priv/repo/seeds.exs   # optional: set the dev admin password
PORT=4100 bin/mix phx.server                         # http://localhost:4100
```

Dev data (seeds, dev only):

| What | Value |
|---|---|
| App users | `+919999900001` … `+919999900005` (Jaipur), OTP `123456` (fixed in dev, no SMS) |
| Admin | `admin@sosbharat.local`, password printed by the seed (or `DEV_ADMIN_PASSWORD`) |
| API base | `http://localhost:4100/api/v1` |
| App socket | `ws://localhost:4100/socket/websocket?token=<access_token>&vsn=2.0.0` |
| Admin socket | `ws://localhost:4100/admin-socket/websocket?token=<admin access_token>&vsn=2.0.0` |
| LiveKit | `ws://localhost:7880` (key `devkey`) |
| Admin web origin allowed (CORS with credentials) | `http://localhost:9100` |

In dev the SMS provider logs OTPs, pushes are logged, and uploads go to `priv/uploads`
(signed `PUT /media-upload/...`, served from `/media/...`).

## Tests and checks

```sh
MIX_ENV=test bin/mix test          # ExUnit: contexts, controllers, channels, SOS lifecycle (Oban.Testing), PostGIS
MIX_ENV=test bin/mix precommit     # compile --warnings-as-errors, unused deps, format, credo,
                                   # sobelow --config, deps.audit, hex.audit, tests
```

Integrations are behaviours mocked with Mox in tests: `SmsProvider`, `PushProvider`, `Storage`,
`LiveKit.RoomService`, `NewsSource`.

## Performance

Hot queries are checked two ways:

- `test/sos_bharat/performance/explain_test.exs` runs EXPLAIN (with `enable_seqscan = off`) on every hot query
  over a small seeded data set. It asserts that there is no Seq Scan on posts, catalog_items, shops, places,
  sos_alerts, users, orders or sos_events, and that the expected index is used.
- A benchmark against a separate database, `sosbharat_bench`. It never touches dev, and refuses `MIX_ENV=prod`:

```sh
bin/mix sos.bench_seed            # creates/migrates sosbharat_bench and seeds 50k users, 100k places, 5k shops,
                                  # 200k items, 200k posts, 5k SOS, 100k alerts, 50k orders (--reset to reseed)
bin/mix sos.bench --runs 200      # p50/p95 per query (10 warm-up runs each)
```

Results on 2026-12-21 (dev machine, PostgreSQL 17 in Docker, 200 runs, caches off):

| query | p50 ms | p95 ms |
|---|---:|---:|
| feed (1000 km, ranked), after 2026-12-22 | 9.7 | 11.5 |
| feed search q=water * | 47.8 | 66.8 |
| shops nearby (20 km) | 1.1 | 1.7 |
| search nearby (5 km) * | 14.5 | 76.9 |
| search nearby (25 km) * | 52.7 | 80.0 |
| search suggest * | 31.4 | 47.6 |
| SOS volunteer lookup (1 km) | 1.4 | 2.2 |
| SOS volunteer lookup (3 km) | 3.8 | 6.9 |
| alerts list | 0.1 | 0.2 |
| orders inbox (shop) | 0.4 | 0.7 |
| orders (buyer) | 0.3 | 0.3 |
| leaderboard city | 80.0 | 92.2 |
| leaderboard nearby (5 km) | 19.1 | 27.5 |
| leaderboard country (SQL; shared 5-min cache) | 182.8 | 231.9 |
| neighbourhood stats | 0.6 | 1.0 |
| admin users q=name | 0.4 | 0.5 |
| admin users q=phone | 0.1 | 0.3 |
| admin SOS list (active) | 0.4 | 0.5 |

\* measured again on 2026-12-22 after the search rebuild, while other programs kept the computer busy (load 26).

Targets: search p95 < 80 ms, feed < 100 ms, volunteer lookup < 30 ms. The country and city leaderboards are shared by
every caller and cached for 5 minutes (one computation per scope per 5 minutes), so their SQL time is not on the
request path.

## The API contract

`priv/openapi.json` is kept true by tests, not by discipline:

- **Server:** every controller test compares each answer with the file (`test/support/api_contract.ex`). A missing,
  renamed, extra or wrongly typed field fails, and so does an endpoint that is not in the file or has no test.
- **App:** `flutter test test/contract` feeds the fullest and emptiest answers the file allows to the app's own parsers,
  and fails when the app asks for a field the server doesn't send.
- **App and admin on the real server:** the browser tests check every answer and every field sent
  (`test/contract/browser.mjs`).

Changed an answer on purpose? Run `MIX_ENV=test bin/mix test`, then `MIX_ENV=test bin/mix sos.openapi`, read the diff of
`priv/openapi.json`, and run the test again. The tool only adds; take removed fields out by hand.

## Configuration

Everything is read at boot from environment variables in `config/runtime.exs`; every variable is
listed and explained in [.env.example](.env.example). Dev and test need none. In production the
app refuses to start if a required variable is missing or a secret is shorter than 32 bytes.
`bin/mix` passes a local `.env` file into the container when present.

## Layout

```
lib/sos_bharat/            contexts: accounts, safety (+ sos), media, notifications, community,
                           news, rewards, admin, policy (all authorization)
lib/sos_bharat_web/        router, controllers (thin), plugs, channels, views (JSON shapes),
                           problem+json errors
priv/openapi.json          the API contract; every test checks the server against it
priv/repo/migrations       schema (PostGIS, constraints, GiST/GIN indexes)
infra/                     dev docker compose (db, livekit, coturn) and the dev Elixir image
deploy/                    production: docker compose, nginx, systemd, LiveKit config
rel/overlays/bin           release scripts: server, migrate
```

## Deploy on a VPS

A 2 vCPU / 4 GB VPS runs everything. TLS and websockets go through nginx on the host.

**Docker compose** (API + Postgres/PostGIS + LiveKit + coturn):

```sh
cp .env.example .env     # fill in production values (openssl rand -base64 48 for secrets)
# put the same LiveKit key/secret in deploy/livekit.prod.yaml
docker compose -f deploy/docker-compose.prod.yml up -d --build
docker compose -f deploy/docker-compose.prod.yml run --rm api bin/migrate
docker compose -f deploy/docker-compose.prod.yml run --rm api bin/sos_bharat eval "SosBharat.Release.seed()"
docker compose -f deploy/docker-compose.prod.yml run --rm api \
  bin/sos_bharat eval 'SosBharat.Release.create_admin("you@example.com", "Your Name")'   # prints a setup link
sudo cp deploy/nginx/sosbharat.conf /etc/nginx/sites-available/ && sudo certbot --nginx -d api.sosbharat.com -d rtc.sosbharat.com -d sosbharat.com -d www.sosbharat.com
# the app in the browser: tool/build_web in the app's repo, then copy build/web to /var/www/sosbharat
```

The API container listens on `127.0.0.1:4100` only, runs as a non-root user with a read-only
root filesystem. Open UDP 50000–60000 and TCP 7881 for LiveKit, 3478 UDP/TCP and 40000–49999 UDP
for coturn.

**systemd** (no Docker): `MIX_ENV=prod mix release`, copy `_build/prod/rel/sos_bharat` to
`/opt/sosbharat`, environment in `/etc/sosbharat/api.env`, then
`deploy/systemd/sosbharat-api.service`.

Health: `GET /health/live` (process up) and `GET /health/ready` (database reachable).
Logs are JSON in production (LoggerJSON) with request ids.

## Dependencies and licences

All open source and free; no paid services are required.

| Package | Licence | Use |
|---|---|---|
| phoenix, phoenix_ecto, ecto_sql, postgrex, jason, bandit, telemetry_*, dns_cluster | MIT / Apache-2.0 | web framework, DB, JSON, HTTP server |
| req | Apache-2.0 | HTTP client (FCM, LiveKit Twirp, SMS gateway, S3 SigV4) |
| geo_postgis | MIT | PostGIS types |
| oban (OSS edition) | Apache-2.0 | jobs: SOS escalation, push fan-out, news, purges |
| open_api_spex | MPL-2.0 | Swagger UI |
| hammer | MIT | rate limiting (ETS, no Redis) |
| joken | Apache-2.0 | JWT (app/admin tokens, LiveKit tokens, FCM OAuth) |
| bcrypt_elixir | Apache-2.0 | admin passwords |
| nimble_totp | Apache-2.0 | admin two-factor codes |
| logger_json | MIT | JSON logs |
| mox, credo, sobelow, mix_audit (dev/test) | Apache-2.0 / MIT | tests and static checks |

Services: PostgreSQL + PostGIS (PostgreSQL / GPL-2.0), LiveKit server (Apache-2.0, self-hosted),
coturn (BSD-3-Clause), nginx (BSD-2-Clause), FCM (free), OpenStreetMap tiles (ODbL, usage policy
applies: self-host tiles at scale), the existing SMS gateway.
