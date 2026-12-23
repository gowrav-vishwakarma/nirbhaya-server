# Handover: continuing on another computer

Read this first when picking up the work somewhere else, then [status.md](status.md) for what is
done and what is next. Both files are kept up to date at the end of every working session and
pushed with the code.

## Last session

- **When:** 2026-12-22.
- **Done:** item 1 of [status.md](status.md) "Next": posts and photos tested with the real app and
  server; admin fixes (responder opens the right user, Back returns to where you were).
- **Done:** item 2, storage: admin switches between server disk and S3, files are moved, photos
  load from either (`frontend-v3/e2e/storage.spec.mjs`, `admin-v3/test/e2e/storage.spec.ts`).
- **Done:** item 3, shops and orders (`frontend-v3/e2e/shops.spec.mjs`); shop owner and rating
  screens added to the 15-device sweep (`frontend-v3/test/widget/devices_test.dart`).
- **Done:** item 4, check-in and safe trip (`frontend-v3/e2e/care.spec.mjs`). Messages (`showToast`)
  now let taps through, so they can't block a button such as Send SOS.
- **Done:** item 5, contacts, profile, places, volunteering (`frontend-v3/e2e/account.spec.mjs`). The
  router now refreshes only when sign-in state changes: before, saving could undo a closing screen.
- **Done:** item 6, first part: news and search (`frontend-v3/e2e/news.spec.mjs`, `search.spec.mjs`). Search was
  rebuilt for how people type; add words in `backend-v3/priv/search_words.txt` and queries in
  `search_real_life_test.exs`. After pulling, run `bin/mix ecto.migrate` and `bin/e2e up`.
- **Done:** item 6, second part: community moderators and the alerts list (`frontend-v3/e2e/moderation.spec.mjs`,
  `alerts.spec.mjs`). New: `GET /sos-alerts/{id}`, `status=past`, realtime `account_update`. Run `bin/e2e up` after pulling.
- **Rule:** a feature counts as tested only on the real API; tests on the fake server are an extra.
- **Hidden for now:** "Near you today" on the SOS tab (the user's decision, privacy). All code is kept:
  `showNearYou` in `near_you_strip.dart` shows it again.
- **Done:** item 7, server size test ([server-size.md](server-size.md), `bin/sizetest`) and a faster feed. After pulling
  run `bin/mix ecto.migrate` and `bin/e2e up`.
- **Done:** checked on the running server afterwards: the feed keeps a small town's older posts, nginx answers 429 when
  limiting. How to check a change this way: `.claude/skills/verify/SKILL.md`.
- **Done:** item 8, the API contract: `priv/openapi.json`, checked by every test. Changed an answer? See "The API contract"
  in the backend README. After pulling run `flutter pub get` and `bin/e2e up`.
- **Done:** item 9, installable web app: "The web app" in the app's README. Build it with `tool/build_web`. After pulling run
  `flutter pub get`. A real alert through Firebase reached a browser with the app closed (2026-12-22).
- **Done:** SOS siren for helpers (our own sound: `res/raw/sosalert.ogg`, `ios/Runner/sosalert.caf`); the person in danger never
  gets a sound. A tapped alert now opens without waiting for the network. To test alerts in an emulator it needs over 500 MB
  free, or Google holds them back.
- **Next:** item 10, release (ask before starting).
- **Before switching computers:** run `git status` and `git log origin/v3..v3` in all three
  projects; anything shown is only on that computer until it is pushed.

## Waiting for the user's decision

- Login codes: `RATE_OTP_PER_IP` is 10 an hour per internet address and could block sign-ups on shared mobile networks.
  Suggested: 100 ("not now", 2026-12-22). Must be settled before going live.
- A shop's logo and cover can't be added in the app (the server has them).
- Shops are found only under Community > Filters > Shops. Should they be easier to reach?
- Someone who accepted being an emergency contact can't step back in the app (the server allows it).
- Server to rent: one with 2 cores and 4 GB is suggested for the start, a separate live-video server later by settings
  only ([server-size.md](server-size.md)). Check price and region before buying.
- Siren on a silenced phone: works with the app open, but not on Android 16 with the app closed. It could, if our app showed the
  alert itself instead of Firebase, but some phones then stop it to save battery. Wanted?
- Web address: the nginx file serves the web app at sosbharat.com, because shared links point there. The v2 site there would
  be replaced. OK, or another address?
- The app asks for a few things the server doesn't send, so they never show: a place name on posts, my own status on an
  alert I accepted. Add them to the server, or drop them from the app? (list: `fine` in
  `frontend-v3/test/contract/app_vs_openapi_test.dart`)

## The three projects

All on GitHub, branch **`v3`** (the old v2 code is on other branches; never force-push).

| Folder | What | Run |
|---|---|---|
| `backend-v3` | Elixir/Phoenix API, PostgreSQL + PostGIS | see its README |
| `frontend-v3` | Flutter app (Android, iOS, web/PWA) | see below |
| `admin-v3` | Vue 3 + Quasar admin | see below |

Put them side by side in one folder (e.g. `~/Development/sosbharat/`). Some scripts find each
other by that layout (`frontend-v3/e2e/run` looks for `../../backend-v3`).

## Set up a new computer

Needs: Docker, git, Node 24, Flutter 3.47 (stable), Google Chrome. Elixir is not needed: the
backend runs `mix` inside Docker (`bin/mix`).

```sh
git clone -b v3 git@github.com:gowrav-vishwakarma/nirbhaya-server.git backend-v3
git clone -b v3 git@github.com:gowrav-vishwakarma/sosbharat-app-v2.git frontend-v3
git clone -b v3 git@github.com:gowrav-vishwakarma/sos-admin.git admin-v3

# Backend, dev server on :4100 (dev data: phones +919999900001..05, OTP 123456)
cd backend-v3
docker compose -f infra/docker-compose.yml up -d
bin/mix setup
PORT=4100 bin/mix phx.server

# Admin on :9100
cd ../admin-v3 && npm ci
VITE_API_BASE_URL=http://localhost:4100/api/v1 npm run dev

# App in the browser on :9101
cd ../frontend-v3 && flutter pub get
flutter run -d web-server --web-port 9101 --dart-define=API_BASE_URL=http://localhost:4100/api/v1
```

Dev and tests need **no secrets**: they use built-in dev values, log SMS and push, and store
images on disk.

## Secrets (never in git)

| What | Where it lives | Needed for |
|---|---|---|
| `backend-v3/.env` (Firebase server key, `FIREBASE_WEB_*` for alerts in the browser: copy the values to the other computer, SMS gateway, S3, news API, settings key) | the computer it was made on + the backup folder | real push, real SMS, real S3. Not needed for dev or tests |
| Play Store upload keystore + its passwords | `_private-backup-2026-12-21/frontend-app-v2/secrets/` (**only copy**) | signing Android releases |

- Carry them between computers yourself (USB stick or a password manager), never by git, chat
  or email. Keep a second copy of the keystore off both computers.
- Never delete `_private-backup-2026-12-21`.
- `google-services.json` and `GoogleService-Info.plist` are in the app repo on purpose (Firebase
  app config, not secrets).

## Tests

| What | Command | Time |
|---|---|---|
| Backend | `cd backend-v3 && MIX_ENV=test bin/mix test` | ~10 s |
| App (fake server) | `cd frontend-v3 && flutter test` | ~1 min |
| Admin | `cd admin-v3 && npx vitest run` | ~30 s |
| App against the API file | `cd frontend-v3 && flutter test test/contract` (part of `flutter test`; needs `backend-v3` next to it) | ~10 s |
| App + real test server | `cd frontend-v3 && e2e/run` (`--headed` to watch, `SKIP_BUILD=1` to skip builds) | ~8 min |
| Admin + real test server | see `admin-v3/README.md` (`E2E_TARGET=real`) | ~2 min |

The real test server is a separate Docker stack: `backend-v3/bin/e2e up | reset | down`
(API :4104, DB :55441, MinIO :59000, fixed test passwords only). `bin/e2e reset` gives clean test data; do it
when tests that scroll the feed get slow from leftovers.

Ports in use: 4100 dev API, 9100 admin, 9101 app, 4104 test API, 9104 test app, 59000 test MinIO, 55440/55441
databases, 7880 LiveKit, 3478 coturn.

## How we work

- One step at a time from [status.md](status.md), in the main session, shown as we go.
- Free/open-source only; no new phone permissions; PWA-ready always; quiet design.
- Commit and push only when asked; check staged files for secrets first.
- End of every session: update "Last session" above and [status.md](status.md), then push.
