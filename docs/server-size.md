# Which server for the MVP (measured 2026-12-22)

The whole server (API, PostgreSQL, LiveKit, coturn, nginx with TLS) ran in one Docker box limited like a droplet,
with 50,000 users, 200,000 posts and 5,000 shops in the database. The test users ran outside the box. This
computer's cores are faster than a droplet's, so each core gave only half its time; that factor is an estimate.
Run it again with `bin/sizetest` (needs `bin/e2e up` for the server image and `bin/mix sos.bench_seed` for the data).

"People" = the app open at the same moment: a live socket each, and one request every 10 s. "x 5" = 5 watchers
each, at the highest video quality. CPU is the share of the whole server.

## Before the feed change

| Server | Load | CPU | Feed p95 | SOS requests p95 |
|---|---|---:|---:|---:|
| 2 cores, 2 GB | 200 people | 90% | 659 ms | 634 ms |
| 2 cores, 2 GB | 200 people + 10 broadcasts x 5 + 2 group calls of 5 + 5 relayed calls | 97% | 783 ms | 770 ms |
| 4 cores, 4 GB | 600 people | 95% | 426 ms | 307 ms |

The feed read every post within 15 km. Now it reads the newest of each ~5 km area (`posts_active_area_index`):
44 ms -> 9 ms. PostgreSQL parallel workers are off for the app (they took both cores for one short query).

Added after these load tests: when that finds fewer than 400 local posts, up to 400 per area are read, so a small town
keeps its older posts. Benchmark after it: 9.7 ms p50 (8.9 before); the load tests were not repeated.

## After

| Server | Load | CPU | Memory | Feed p95 | SOS requests p95 |
|---|---|---:|---:|---:|---:|
| 2 cores, 2 GB | 200 people | 17% | 0.7 GB | 14 ms | 100 ms |
| 2 cores, 2 GB | 500 people | 33% | 0.75 GB | 12 ms | 112 ms |
| 2 cores, 2 GB | 800 people | 51% | 0.8 GB | 119 ms | 123 ms |
| 2 cores, 2 GB | 400 people + 20 broadcasts x 5 + 2 groups of 5 + 5 relayed calls | 58% | 1.1 GB | 15 ms | 181 ms |
| 2 cores 2 GB + live server 1 core 2 GB | the same | 31% + 38% | 1.0 + 0.5 GB | 13 ms | 116 ms |
| 4 cores, 4 GB | 1,500 people | 52% | 0.9 GB | 12 ms | 75 ms |
| 4 cores, 4 GB | 400 people + the same live load | 34% | 1.1 GB | 12 ms | 93 ms |

## Live video only (the feed change does not matter here)

| Server | Load | CPU | Memory | Out |
|---|---|---:|---:|---:|
| 2 cores, 2 GB | 60 broadcasts x 5 | 59% | 1.5 GB | 475 Mbit/s |
| 2 cores, 2 GB | 1 broadcast x 45 | 6% | | 71 Mbit/s |
| 2 cores, 2 GB | 4 group calls of 5 | 11% | | 57 Mbit/s |
| 2 cores, 2 GB | 10 relayed 1:1 calls | 5% | | 21 Mbit/s |
| 4 cores, 4 GB | 100 broadcasts x 5 | 57% | 2.4 GB | 795 Mbit/s |
| live server, 1 core, 2 GB | 60 broadcasts x 5 | 78% | 1.0 GB | 467 Mbit/s |

No video stream was missing. LiveKit takes about 15 MB per broadcast and is slow to give it back, so memory is its
limit. A live server with 1 GB sat at its memory limit with 60 broadcasts: use 2 GB. A watcher uses about 0.7 GB of traffic an hour.

## Not covered

Real phones and mobile networks, real push and SMS, photos from the server's disk, SOS recording (LiveKit egress is a
heavy separate program; off), and hours of load (each test ran about a minute). CPU for network packets is partly
counted outside the box, so real live-video CPU will be higher.

## Fixed because of this test

- `deploy/docker-compose.prod.yml`: coturn had 41 relay ports, about 20 relayed calls at once. Now 10,000 (40000-49999 UDP).
- `deploy/nginx/sosbharat.conf`: 30 requests/s per address became 300. Mobile networks put many people behind one address.
  Above that nginx answers 429 ("too many requests"), which the apps understand, not 503.

## To decide before going live

- `RATE_OTP_PER_IP` (default 10 login codes an hour per address) has the same problem: many people signing in over one
  mobile network would be refused. It also protects the SMS budget, so raise it with care (3 per phone number stays).
