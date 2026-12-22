---
name: verify
description: Run the real backend and check a change over HTTP, through nginx, or through the call relay.
---
- **API:** `bin/e2e up` (production build on :4104, few posts). For the feed or anything needing volume, run a second
  `sosbharat-api:e2e` container (e2e env, `PORT=4100`) with `DATABASE_URL` on the dev DB container's `sosbharat_bench`
  (200,000 posts), on the dev DB's Docker network. Delete what you add there.
- **Sign in:** `POST /auth/otp {phone, device_uid}`, `GET /dev/otp/{phone}` (phone URL-encoded), then `POST /auth/verify
  {phone, code, device: {device_uid, platform, app_version}}`.
- **nginx:** run `nginx:alpine` with `--network container:<that API>` and `deploy/nginx/sosbharat.conf` unchanged, plus
  throwaway certificates. Load: `grafana/k6` in the same network.
- **Relay:** run coturn with the arguments from `deploy/docker-compose.prod.yml` minus `--denied-peer-ip` (test peers are
  on private addresses), then `turnutils_uclient -y -c -u x -W <secret> -m <clients> <ip>`.
- **Feed flows worth checking:** page to the end (no repeats), a small town in one ~5 km area, old posts, `q=` search.
