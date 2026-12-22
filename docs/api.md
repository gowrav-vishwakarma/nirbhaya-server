# SOS Bharat v3: data model and API contract

Status: v1 draft, 2026-12-21. Source of truth for both `backend-v3` and `frontend-v3`.
Standards (auth, errors, pagination, security) are in [architecture.md](architecture.md#api-standards-new-design-not-a-copy-of-v2).
Behaviour carried over from v2 is in [legacy-inventory.md](legacy-inventory.md); the §7 problems
listed there are fixed, not ported.

Conventions: base `/api/v1`; JSON `snake_case`; ids are integers (kept from v2 for the import);
times ISO-8601 UTC; coordinates `{ "lat": 26.9124, "lng": 75.7873 }`; phones E.164 (`+919876543210`);
lists `{ "data": [...], "next_cursor": "opaque|null" }`; errors `application/problem+json`.
🔒 = access token required. Everything not marked public needs 🔒.

---

## 1. Data model (PostgreSQL 17 + PostGIS)

All tables have `inserted_at`, `updated_at` (utc_datetime_usec) unless noted. `geo` =
`geography(Point,4326)` with a GiST index. Enums are Postgres `text` + check constraint (easier to extend).

### Accounts
- **users**: id, phone (unique, E.164), name, email, avatar_key, age_group
  (`under_13|girl_13_18|boy_13_18|woman_18_35|man_18_35|woman_35_plus|man_35_plus|senior_woman_60_plus|senior_man_60_plus`),
  dob, profession (v2 keys), city, state (both mandatory: state is one of the 36 states/UTs, city one of its
  districts from the LGD list, [moderation.md](moderation.md) §1), pincode, locale (`en|hi|gu`), default_app (`sos|news|community`),
  role (`user|volunteer|ambassador|adviser`), status (`active|blocked|delete_requested`),
  is_volunteer (bool, default true: v2 `availableForCommunity`), auto_notify_nearby (bool, true),
  sos_share_video (bool, true), sos_record (bool, false), sos_silent_default (bool, false),
  available_for_paid_service (bool, false), sos_id (unique, normalised; §6), sos_id_rotated_at, show_full_name (bool,
  false), share_phone_with_contacts (bool, false), referred_by_id → users,
  is_ambassador, ambassador_since, socials (jsonb: instagram, twitter, facebook, linkedin, youtube, telegram),
  daily_post_limit (10), daily_like_limit (100), daily_comment_limit (100), points (int, cached total),
  verified_at, last_seen_at, deletion_reason, deletion_requested_at, delete_after, legacy_id.
- **otp_challenges**: id, phone, code_hash, expires_at (5 min), attempts, consumed_at, ip. (No timestamps update.)
- **devices**: id, user_id, device_uid (client-generated stable id), platform (`android|ios|web`), app_version,
  push_token, push_token_updated_at, last_seen_at. Unique (user_id, device_uid). Many devices per user.
- **refresh_tokens**: id, user_id, device_id, token_hash, family_id, expires_at, revoked_at, replaced_by_id.
- **accessories**: id, user_id, kind (`ble_button|watch|other`), name, identifier (e.g. BLE MAC/UUID),
  profile (jsonb: press-pattern → action), last_seen_at. (SOS trigger devices, see architecture.)

### Safety
- **emergency_contacts**: id, user_id (who may need help), contact_user_id (null until they join),
  name, phone (E.164), relationship, priority (int), status (`pending|accepted|declined`), is_primary,
  added_via (`phone|sos_id`).
  Unique (user_id, phone). A contact who is not on the app yet is stored with contact_user_id null
  and linked when that phone signs up. Alerts go to `pending` and `accepted` contacts; `declined` never.
- **places**: id, user_id, name, geo, cell, kind (`volunteer`). Max 3 volunteer places per user,
  ≥ 500 m apart (server-enforced). Only volunteer places count for SOS proximity, and a shop's location (§5) never
  counts against these rules: a volunteer place may sit exactly at one's own shop. The first volunteer place gives
  the user's `home_cell`.
- **sos_events**: id, user_id, status (`countdown|active|resolved|cancelled`), threat
  (`unspecified|medical|safety|fire|accident|other`), geo (null until a fix), accuracy_m,
  last_location_at, contacts_only (bool), silent (bool), escalation_level (0 none, 1 contacts, 2 volunteers,
  3 wider radius), alert_at (end of cancel window), escalate_at, informed_count, accepted_count,
  trigger_source (`app_button|ble_button|widget|volume_keys|shake|notification|other`), trigger_device_id → accessories,
  media_room (LiveKit room name), recording_key, idempotency_key (unique per user), resolved_at, cancelled_at, note, cell.
- **sos_locations**: id, sos_event_id, geo, accuracy_m, recorded_at. (Live trail; no updated_at.)
- **sos_alerts** (v2 Notifications): id, sos_event_id, recipient_id, kind (`contact|volunteer`),
  status (`sent|seen|accepted|declined|discarded`), place_name, distance_m, seen_at, responded_at.
  Unique (sos_event_id, recipient_id).
- **responders** (accepted alerts become responders): id, sos_event_id, user_id, status
  (`accepted|en_route|arrived|done`), geo (last), eta_s, accepted_at, arrived_at, done_at.
- **sos_feedback**: id, sos_event_id, giver_id, receiver_id, rating (1..5), text. Unique (sos_event_id, receiver_id).

### Media
- **calls**: id, kind (`p2p|sfu`), sos_event_id (nullable), caller_id, callee_id (p2p), room, status
  (`ringing|active|ended|missed|declined`), started_at, ended_at.
- **uploads**: id, user_id, key, purpose (`avatar|post|catalog|shop|sos_recording|news`), content_type, size,
  status (`pending|complete`). Used to validate presigned uploads.

### Community
- **posts**: id, user_id, kind (`post|business|testimonial` + typed kinds `job|help|classified|offer|alert|issue|event|request`),
  title (≤200), body (≤5000), media_keys (text[] ≤4), video_url, geo, cell, state and city (the author's when posted;
  moderators' range, [moderation.md](moderation.md) §1), show_location, tags (text[]),
  business_category, whatsapp, shop_id (business/offer posts → shops), details (jsonb, per kind, default `{}`),
  expires_at (nullable), priority (`low|medium|high`), likes_count, comments_count, shares_count,
  status (`active|hidden|deleted`), deleted_at, search (tsvector, GIN). Partial indexes on active posts: GiST geo,
  (inserted_at DESC, id DESC), (cell, inserted_at), and GIN search for business/offer posts (§7).
- **post_reactions**: id, post_id, user_id, kind (`confirm|upvote|rsvp`), inserted_at. Unique (post_id, user_id, kind).
  For alert confirmations, issue upvotes and event RSVPs (`PUT/DELETE /posts/{id}/rsvp`; the others later).
- **post_likes**: post_id, user_id, inserted_at. PK (post_id, user_id).
- **comments**: id, post_id, user_id, parent_id (null = top level; one level of replies), body (≤1000),
  likes_count, replies_count, status.
- **comment_likes**: comment_id, user_id. PK.
- **daily_usage**: user_id, day (date, Asia/Kolkata), posts, likes, comments. PK (user_id, day).
- Shops, catalog sections/items, orders and shop reviews: see §5.
- **Neighbourhood cells**: posts, places, shops and sos_events have `cell` = `ST_GeoHash(geo::geometry, 6)`, a
  STORED generated column (null when geo is null), indexed. "My neighbourhood" = home cell + its 8 neighbours
  (computed in Elixir, `SosBharat.Geo.Cell`).

### News
- **news**: id, source (`admin|mediastack|rss`), source_url (unique when set), title, body, image_url,
  categories (text[]), is_indian, is_emergency, language, status (`active|archived`), published_at.
- **news_translations**: id, news_id, language, title, body. Unique (news_id, language).

### Rewards, admin, misc
- **point_rules**: id, action (unique), points, frequency (`once|daily|weekly|monthly|always`), active, conditions (jsonb).
- **point_events**: id, user_id, action, points, ref_type, ref_id, day. Frequency enforced by unique partial indexes.
- **referrals**: id, referrer_id, referred_id (unique). One referral per user, ever.
- **activity_days**: user_id, day. PK. (App-open days for the leaderboard.)
- **suggestions**: id, user_id, topic, body. Max 5 per user.
- **system_config**: key (PK), value (jsonb).
- **admins**, **admin_roles**, **admin_role_permissions** (permission strings like `news.write`).
- **audit_log**: id, actor_type (`user|admin|system`), actor_id, action, target_type, target_id, meta (jsonb), ip.
- **vouches**: see §6.4 (table only in v3.0).
- **search_synonyms**: id, term (unique, normalised), canonical (the group key), timestamps. See §7.2.
- SQL helpers: `sb_norm(text)`, `sb_distance_factor(metres)`, `sb_hours_open(hours, at)` (§7). Extension `pg_trgm`.
- **pincodes**: India Post data (pincode, office, district, state, geo).
- **oban_jobs** (Oban).

---

## 2. HTTP API

### 2.1 Public / system
| Method | Path | Notes |
|---|---|---|
| GET | `/health/live`, `/health/ready` | outside `/api/v1` |
| GET | `/api/v1/config` | public. `{ sos: {cancel_seconds:10, volunteer_delay_seconds:180, nearby_radius_m:1000}, media: {livekit_url}, maps: {tile_url, attribution}, media_cdn_url, features: {...}, version: {latest, minimum, force_update, store_urls}, server_time }`. Query `platform`, `app_version`, `device_uid` (tester override). ETag. |
| GET | `/api/v1/business-categories` | public, ETag |
| GET | `/api/v1/places/search?q=` | public; pincode/city lookup from `pincodes` |
| GET | `/api/v1/places/districts?state=` | public; `[{code, name}]` the state's districts (LGD code and official name, sorted by name) for the profile's city picker. Any capitalisation of the state; unknown → `[]`. ETag, cached 1 day. |
| GET | `/api/v1/openapi.json` | public |

### 2.2 Auth
| Method | Path | Body → Response |
|---|---|---|
| POST | `/auth/otp` | public `{phone, device_uid}` → `204`. 6-digit code, 5 min, SMS via existing gateway (DLT template). Rate: 3/15 min/phone, 10/h/IP. Review account: `system_config.review_accounts` `[{phone, code}]` skips SMS. |
| POST | `/auth/verify` | public `{phone, code, device: {device_uid, platform, app_version, push_token?}, referral_code?}` → `{access_token, refresh_token, expires_in, user, is_new_user}`. 5 wrong attempts burn the challenge. Blocked users get 403. |
| POST | `/auth/refresh` | public `{refresh_token}` → new pair (rotation; reuse revokes family). |
| POST | `/auth/logout` | 🔒 revokes this device's refresh tokens, clears its push token. |
| POST | `/auth/logout-others` | 🔒 |

`user` (private view) = all user fields relevant to the owner, plus `profile_complete` (name and age_group set, and city is a district of state),
`community_allowed` (age_group ≠ under_13), `counts: {contacts, volunteer_places}`.

### 2.3 Me (profile, settings, devices)
| Method | Path | Notes |
|---|---|---|
| GET | `/me` | private user view |
| PATCH | `/me` | name, email, age_group, dob, profession, city, state (can be changed, not cleared; 422 unless state is listed and city is one of its districts), pincode, locale, default_app, socials, `referral_code` (only once) |
| PATCH | `/me/settings` | is_volunteer, auto_notify_nearby, sos_share_video, sos_record, sos_silent_default, available_for_paid_service |
| PUT | `/me/avatar` | `{upload_id}` from §2.9 |
| GET | `/me/neighbourhood?lat&lng` | `{cell, cells: [9], stats: {volunteers_active_7d, shops, posts_7d}}`; home cell unless lat/lng given |
| PUT | `/me/devices/current` | `{device_uid, platform, app_version, push_token}` (upsert) |
| GET/POST/DELETE | `/me/accessories`, `/me/accessories/{id}` | paired SOS devices |
| POST | `/me/deletion` | `{reason}` → status delete_requested, delete_after = +30 days (purged by Oban job); DELETE `/me/deletion` cancels |
| POST | `/me/activity` | app-open ping (once per day counts) |
| GET | `/me/referrals` | `{code, link, people_encouraged, places_secured}` |
| GET | `/users/{id}` | public profile: name, avatar, profession, is_ambassador, shop (`{id, slug, name, category}` or null) |

### 2.4 Emergency contacts
| Method | Path | Notes |
|---|---|---|
| GET | `/me/contacts` | my contacts with status and `on_app` |
| POST | `/me/contacts` | `{name, phone, relationship?, is_primary?}`; not own phone; max 10; push "X added you as emergency contact" if on app |
| PATCH/DELETE | `/me/contacts/{id}` | |
| GET | `/me/contact-requests` | people who listed me |
| POST | `/me/contact-requests/{id}/accept` / `.../decline` | |

### 2.5 Places (volunteer locations)
| Method | Path | Notes |
|---|---|---|
| GET | `/me/places` | |
| POST | `/me/places` | `{name, lat, lng}`; max 3, ≥500 m from my others → 422 with `code` |
| PATCH/DELETE | `/me/places/{id}` | |
| GET | `/volunteers/nearby?lat&lng&radius_m` | radius 100–5000; returns anonymised `[{bearing_deg, distance_m, profession, points}]` (never coordinates or ids) |

### 2.6 SOS
| Method | Path | Notes |
|---|---|---|
| POST | `/sos-events` | `Idempotency-Key` header required. `{lat?, lng?, accuracy_m?, threat?, trigger_source, trigger_device_id?, countdown_s? (0..60, default config), silent?, contacts_only? (default true)}` → `201 {sos_event, media: {livekit_url, token, room}}`. Any older open event of mine is cancelled. Status `countdown` with `alert_at = now + countdown_s` (0 → `active` immediately). |
| GET | `/sos-events/current` | my open event or 404 |
| GET | `/sos-events/{id}` | owner, its contacts/alert recipients only. Includes counts, responders (name, status, distance, eta), last location. |
| PATCH | `/sos-events/{id}` | owner: `{threat?, note?}` |
| POST | `/sos-events/{id}/locations` | owner: `{lat,lng,accuracy_m,recorded_at}` (also via channel) |
| POST | `/sos-events/{id}/escalate` | owner or an alerted contact: notify nearby volunteers now |
| POST | `/sos-events/{id}/cancel` | owner: during countdown → no one alerted; after → alerts discarded, recipients told |
| POST | `/sos-events/{id}/resolve` | owner: "I am safe" |
| POST | `/sos-events/{id}/media-token` | owner (publisher) or responder/contact (subscriber, may publish audio) → `{livekit_url, token, room}` |
| GET | `/sos-events/{id}/feedback-targets` | owner after resolve: responders to rate |
| POST | `/sos-events/{id}/feedback` | `{items: [{receiver_id, rating, text?}]}` |
| GET | `/me/sos-events` | my history, cursor |
| GET | `/me/sos-alerts?status=open|past|all` | alerts I received (contact/volunteer) with event summary. `open`: the SOS is active and I haven't declined; `past`: the rest |
| GET | `/sos-alerts/{id}` | one alert of mine, with event summary |
| POST | `/sos-alerts/{id}/seen` / `accept` / `decline` | accept → creates responder, returns media token + event |
| PATCH | `/sos-alerts/{id}/responder` | `{status: en_route|arrived|done, lat?, lng?}` |
| GET | `/me/sos-alerts/unread-count` | |
| GET | `/stats/trust` | public, cached: totals (users, volunteers, places, sos resolved) |

**Server lifecycle (Oban, not the client):**
1. Create → `countdown`. Job `SosAlertContacts` at `alert_at`.
2. At alert_at (if not cancelled): status `active`, alert contacts (`pending|accepted`, push on all their devices,
   high priority SOS channel), escalation_level 1. If `contacts_only=false`, also run step 3 now.
   Schedule `SosEscalate` at `alert_at + volunteer_delay_seconds`.
3. `SosEscalate`: if still active, `accepted_count == 0` and owner `auto_notify_nearby` → alert volunteers:
   users with `is_volunteer`, a `volunteer` place within `nearby_radius_m` (ST_DWithin), not owner, not contacts,
   not already alerted; status active, not blocked. Level 2. If still nobody accepted after another delay,
   level 3 with 3× radius. Each level logs to audit_log.
4. Live location: channel `sos:<id>` and `/locations`; stored in sos_locations and on the event (throttled 1 per 3 s).
5. No location yet at alert time → alert contacts anyway ("location pending"); volunteers wait for the first fix.
6. Resolve/cancel: close LiveKit room, stop egress, notify responders. Events left `active` for 24 h are auto-resolved.
7. Push payloads: `data.type = sos_alert|sos_update|contact_request|post_activity|order|news`, `data.route` deep link.

### 2.7 Calls and media
| Method | Path | Notes |
|---|---|---|
| GET | `/calls/ice` | `{ice_servers: [...], ttl}` coturn HMAC creds (+ public STUN) |
| POST | `/calls` | `{callee_id, sos_event_id?, video: bool}` → `{call}`; only between SOS owner ↔ its contacts/responders, or contacts of each other. Pushes callee. |
| POST | `/calls/{id}/accept` / `decline` / `end` | |

### 2.8 Community
| Method | Path | Notes |
|---|---|---|
| GET | `/posts/feed?lat&lng&q&category&kinds&cursor&limit` | 403 for under-13. Ranking from v2 §4.7 computed in SQL (radius 1000 km default, `ts_rank` for search, ≥3 chars). Cursor = opaque (ref time, score, id, shuffle seed). **Shuffle**: each refresh (no cursor) picks a random seed, and every score is multiplied by 1 ± `feed.shuffle` (config, 0–0.5, default 0.12) using a per-post hash of the seed, so refreshes differ a little while paging within one refresh stays exact. Off for searches (`q`). `kinds` = comma list (default: basic kinds plus every enabled typed kind, events included). Expired posts (`expires_at` past) are left out. Each item has `liked`, `going` (events) and `top_comment` (the most liked top-level comment, newest on a tie; null when none), loaded in one batched query per page. |
| GET | `/posts/{id}` | public (share link) |
| GET | `/users/{id}/posts` | cursor |
| POST | `/posts` | `{kind, title, body, upload_ids[≤4], video_url?, lat, lng, place_id?, show_location, tags?, details?}`; daily_post_limit enforced (429 + `code: daily_limit`). Business kind needs an active shop (§5). Typed kinds need `details` and must be enabled (§3a). |
| PATCH/DELETE | `/posts/{id}` | owner (admin can hide). Photos on PATCH: `media_urls` = the ones to keep, `upload_ids` = new ones after them (≤ 4 together); leave both out to change nothing. `video_url: null` removes the video. |
| PUT/DELETE | `/posts/{id}/like` | idempotent; daily like limit |
| PUT/DELETE | `/posts/{id}/rsvp` | events only: "I'm going". Idempotent → `{going, rsvp_count}`; keeps `details.rsvp_count` in step. 409 `event_full` at `details.capacity`; 422 `event_over` once it ended. `GET /posts/{id}` also returns `going`. |
| GET | `/posts/{id}/likes` | cursor, user summaries |
| GET/POST | `/posts/{id}/comments` | `{body, parent_id?}`; daily comment limit |
| DELETE | `/comments/{id}` | owner or post owner |
| PUT/DELETE | `/comments/{id}/like` | |
| POST | `/posts/{id}/share` | increments shares_count, returns share URL |
| POST | `/posts/{id}/report` | `{reason}` |
| GET | `/me/usage` | today's usage and limits |
| — | shops, catalog, cart and orders | see §5 |

### 2.9 Uploads
| POST | `/uploads` | `{purpose, content_type, size}` → `{upload_id, url, method:'PUT', headers, expires_at}`. Image types jpeg/png/webp ≤ 5 MB; sos_recording audio/video ≤ 200 MB (multipart later). Then POST `/uploads/{id}/complete`. |

### 2.10 News
| GET | `/news?lang&type=all|indian|international&category&cursor` | public, ETag; translated fields when available |
| GET | `/news/{id}?lang` | public |
| GET | `/news/categories` | public |
Ingestion: Oban cron hourly: RSS feeds list in system_config (free) + mediastack (free tier, every 6 h), dedupe by source_url/title.

### 2.11 Rewards
| GET | `/leaderboard?scope=city|state|country|nearby&lat&lng&radius_m` | top 100 + `me` rank. Scoring from v2 §4.9, caps fixed (200 total for activity). Cached 5 min. |
| GET | `/me/points` | total + recent point_events |
| GET | `/me/certificate` | `{name, since, sos_helped, places}` for the client-rendered certificate |
| POST | `/suggestions` | max 5 |

### 2.12 Admin (`/api/v1/admin/*`), used by `admin-v3`

The admin API uses its own token audience `admin` with its own signing key. Access tokens last 15 minutes. Refresh tokens rotate and are held in an httpOnly, Secure, SameSite=Strict cookie on path `/api/v1/admin/auth`. Every endpoint requires a permission string, listed in the last column. The role `super_admin` has all permissions. Every write is recorded in audit_log. Lists use cursor pagination plus a `sort` parameter. Filters are query parameters.

| Method | Path | Permission | Notes |
|---|---|---|---|
| POST | `/admin/auth/login` | public | `{email, password}` → `{access_token, expires_in, admin, permissions[]}`. Rate limited, with lockout. Optional TOTP (`totp_code`) when the admin has turned it on. |
| POST | `/admin/auth/refresh`, `/admin/auth/logout` | — | Use the cookie. |
| GET/PATCH | `/admin/me`, POST `/admin/me/password`, POST `/admin/me/totp` (setup/confirm/disable) | — | |
| GET | `/admin/stats/overview?from&to` | `stats.read` | Totals and daily series: signups, active users, SOS created/resolved/cancelled, median time to first accept, volunteers, places, posts, news. |
| GET | `/admin/sos-events?status&from&to&user_id&cursor` | `sos.read` | List. |
| GET | `/admin/sos-events/{id}` | `sos.read` | Full detail: owner, timeline (audit), location trail, alerts, responders, feedback, recording URL (presigned GET, short expiry). |
| POST | `/admin/sos-events/{id}/resolve` / `cancel` / `escalate` | `sos.manage` | `{reason}` |
| GET | `/admin/sos-events/{id}/media-token` | `sos.watch` | LiveKit subscribe-only token. Every use is audited. |
| — | channel `admin:sos` | `sos.read` | Live feed: `event_created`, `event_updated`, `location`, `responder`. The socket authenticates with the admin access token. |
| GET | `/admin/users?q&status&role&city&state&is_volunteer&is_ambassador&cursor` | `users.read` | `q` matches the phone suffix or the name. |
| GET | `/admin/users/{id}` | `users.read` | Profile, devices (no tokens), contacts, places, SOS history, posts, points, referrals. |
| PATCH | `/admin/users/{id}` | `users.write` | role, is_ambassador, daily_*_limit, name/city fix. |
| POST | `/admin/users/{id}/block` / `unblock` | `users.block` | `{reason}`. Blocking revokes all of the user's sessions. |
| POST | `/admin/users/{id}/logout-all` | `users.write` | |
| DELETE | `/admin/users/{id}` | `users.delete` | `{reason}`. Purges now, using the same job as self-deletion. |
| GET | `/admin/posts?status&reported&kind&user_id&q&cursor` | `posts.read` | Includes report counts. |
| PATCH | `/admin/posts/{id}` | `posts.moderate` | `{status: active\|hidden\|deleted, priority, reason?}` (§9.7) |
| GET | `/admin/reports?status&cursor` | `posts.read` | Post reports. |
| POST | `/admin/reports/{id}/resolve` | `posts.moderate` | `{action: dismiss\|hide_post\|block_user}` |
| GET/POST | `/admin/news` | `news.read` / `news.write` | Lists with the same filters as the public API, plus `source` and `status`. |
| GET/PATCH/DELETE | `/admin/news/{id}` | `news.read` / `news.write` | |
| PUT/DELETE | `/admin/news/{id}/translations/{lang}` | `news.write` | |
| POST | `/admin/news/fetch` | `news.write` | Runs the fetch jobs now. |
| GET/PUT | `/admin/news/sources` | `news.write` | RSS URLs and the mediastack on/off switch and categories. |
| GET/POST/PATCH/DELETE | `/admin/point-rules[/{id}]` | `rewards.write` | |
| GET | `/admin/leaderboard?scope…` | `rewards.read` | |
| GET | `/admin/suggestions?topic&cursor` | `feedback.read` | |
| GET | `/admin/feedback?rating_lte&cursor` | `feedback.read` | SOS ratings. |
| GET/POST/PATCH/DELETE | `/admin/search-synonyms[/{id}]?q&cursor` | `config.write` | §7.2. `{term, canonical}`, both stored normalised (lowercase, punctuation removed); `term` is unique (422 `validation_failed` on a duplicate). Audit: `search_synonym.created|updated|deleted`. |
| GET/PUT | `/admin/config`, `/admin/config/{key}` | `config.read` / `config.write` | Typed keys, each with a schema: sos.cancel_seconds, sos.volunteer_delay_seconds, sos.nearby_radius_m, sos.wider_radius_factor, sos.auto_resolve_hours, retention.sos_location_days, app.version.*, review_accounts, maps.tile_url, feed.shuffle, features.* |
| GET/POST/PATCH/DELETE | `/admin/admins[/{id}]` | `admins.manage` | Creating an admin returns a one-time setup link. |
| GET/POST/PATCH/DELETE | `/admin/roles[/{id}]`, GET `/admin/permissions` | `admins.manage` | |
| GET | `/admin/audit-log?actor_type&actor_id&action&target_type&target_id&from&to&cursor` | `audit.read` | |
| POST | `/admin/notifications/broadcast` | `notify.send` | `{title, body, audience: {all\|city\|state\|user_ids}, route?}`. Pushes are queued in Oban. A dry run returns the audience count. |

Permission strings: `stats.read, sos.read, sos.manage, sos.watch, users.read, users.write, users.block, users.delete,
posts.read, posts.moderate, news.read, news.write, rewards.read, rewards.write, feedback.read, config.read,
config.write, admins.manage, audit.read, notify.send, shops.read, shops.moderate, care.read, care.investigate,
phones.reveal` (search synonyms, post categories and banned phrases use `config.write`; `phones.reveal` arrives with area
scoping). Area scoping: §2.12a.
Seeds: one `super_admin` with email `admin@sosbharat.local` and a password the seed script prints (dev only).

### 2.12a Area-scoped admins (responders, local administration, public representatives), decided 2026-12-21
Each admin has a **scope**: either `global` or **one or more areas**. Area admins see and act only on data inside their area.
This is enforced on the server for every admin endpoint and channel, not just hidden in the UI.

- **Data** (no geo: ranges are LGD district codes and state names, see [moderation.md](moderation.md) §1):
  - `admins.scope` (`global|area`). An admin with scope `area` and no areas sees nothing.
  - Areas are `moderator_grants` rows with `admin_id`: `level` `district` (`state` + `district_code`) or `state`.
    At most 20 per admin. `PATCH /admin/admins/{id}` with `scope` and `areas: [{kind: "district", state, district_code | city}
    | {kind: "state", state}]` replaces them all; an unknown state, or a district not in that state, is 422 and nothing changes.
  - Admin JSON carries `scope` and `areas: [{id, kind, label, state, district_code, city}]` (label "Jaipur, Rajasthan" or "Rajasthan").
  - `users`, `posts` and `sos_events` carry `state` and `district_code` (indexed). Posts copy the author's at creation,
    SOS events the owner's (DB trigger).
- **Which rows are "in the area"** (one `SosBharat.Moderation.Scope.apply(query, resource, admin)` used by every admin query;
  always `district_code IN (...) OR state IN (...)`):

  | Resource | Inside when |
  |---|---|
  | SOS events (live, history, detail, actions, media token) | the owner's district/state when the SOS started |
  | Users | profile district/state. Detail or actions for someone outside return 404. |
  | Posts, comments, reports | the post's district/state (the author's at posting time) |
  | Shops, orders | the shop owner's district/state |
  | Stats, charts, SOS heatmap (`GET /admin/stats/heatmap`, counts per geohash-6 cell) | computed only from rows inside |
  | Broadcast notifications | audience limited to users inside |
  | News, config, storage, roles, permissions, admins, point rules, search synonyms, post categories, banned phrases, leaderboard, care, suggestions | **global admins only** (403 `global_only` for area admins whatever their permissions) |
  | Audit log | area admins see only their own actions |

- **Channel** `admin:sos` only pushes events inside the admin's area. Watching a single SOS checks the area too.
- **Ready-made roles** (seeded, editable like any role):
  - `super_admin`: everything, global.
  - `area_admin` (e.g. a municipal or NGO coordinator): stats.read, sos.read, sos.watch, users.read, users.block, posts.read,
    posts.moderate, shops.read, shops.moderate, feedback.read, notify.send (area only).
  - `area_responder` (an organisation that responds to emergencies in an area, e.g. a local police station, an NGO emergency
    cell or a municipal disaster team): stats.read, sos.read, sos.watch, sos.manage (add note, mark "responders on the way",
    resolve), users.read, posts.read, feedback.read, and **phones.reveal** (see below). The role name is neutral on purpose.
  - `observer` (public representatives, ward councillors, MLA offices): **stats.read only**. They get area dashboards, an SOS count heatmap
    (aggregated to geohash-6 cells, no single events) and response times. No names, phones or individual SOS.
- **Personal data**:
  - Phones are masked for every admin. Revealing one needs the new permission `phones.reveal` plus a typed reason. It is audit-logged,
    and super admins get a daily summary of reveals by area admin.
  - Area admins can't export bulk data.
- **Admin UI**:
  - Admins page: pick role, set scope, and add areas by picking a state and optionally one of its districts
    (`GET /places/districts`), with a list of areas and labels.
  - The top bar shows an "Area: <label>" chip for area admins.
  - Lists, stats, maps and live SOS only show what's inside.
- **Tests**:
  - per resource, a row inside and a row outside the area (inside returns 200; outside returns 404 for detail and is absent from lists)
  - channel filtering
  - global-only endpoints return 403 for area admins
  - the observer gets no personal fields anywhere.

### 2.12b Community moderators (built 2026-12-22, design in [moderation.md](moderation.md))
Community moderators use the app only. Ranks `district_1 < district_2 < state < national`; the range is the grant's
`district_code` (district) or `state`, matched by equality. Rights = the rank's template (`moderation.ranks`) minus the
grant's `removed_rights`. Errors: 403 `moderation_disabled` (kill switch), 403 `not_moderator` (none, suspended or
revoked), 403 `forbidden` (no such right, or acting on a lower rank's action is required), 403 `own_content`,
403 `outranked`, 404 outside the range, 429 `daily_cap`.

**App** (`/api/v1/mod/*`, signed-in user):

| Method | Path | Right | Notes |
|---|---|---|---|
| GET | `/mod/me` | — | `{enabled, moderator, grant{id,rank,level,label,state,district_code,status,suspended_until,reason,rights,removed_rights}, rights, mute_max_hours, cap{limit,used,left}}` |
| GET | `/mod/reports?cursor` | reports.review | Open, not escalated reports on posts in range (not the moderator's own, nor posts already held or gone) |
| POST | `/mod/reports/{id}/resolve` | reports.review / posts.hold | `{action: dismiss|escalate|hold_post, reason?}`. Escalate keeps it open for staff (`escalated_at`); hold sets the post `pending_review`; moderators whose range covers it can still open it. |
| DELETE | `/mod/comments/{id}` | comments.remove | `{reason?}`; comment becomes `hidden` |
| POST | `/mod/posts/{id}/hold` | posts.hold | `{reason?}`; post `pending_review` (staff review queue) |
| POST | `/mod/users/{id}/mute` | users.mute | `{hours (1..rank mute_hours), reason?}`; a muted user can read but not post, comment or like (403 `muted`) |
| POST | `/mod/moderators/{grant_id}/flag` | moderators.flag | `{reason}`; a lower-rank moderator in range, for admins to review |
| GET | `/mod/actions?view=mine|reviewable` | — / actions.reverse | Own actions, or lower ranks' unreversed actions in range |
| POST | `/mod/actions/{id}/reverse` | actions.reverse | `{reason?}`; only actions of a lower rank, never one's own |

Every action returns `{id, action, rank, grant_id, target_type, target_id, state, district_code, reason, meta, moderator, reversed,
reversed_at, reverse_reason, inserted_at}` and is audit-logged as `{:user, id}` `moderation.<action>`.

**Admin** (global admins with `moderators.manage`; 403 `global_only` for area admins):

| Method | Path | Notes |
|---|---|---|
| GET | `/admin/moderators?rank&status&source&state&q` | Community grants with `user{…, points, mod_promotion_blocked}`, `actions_30d`, `reversed_30d`, `flags` |
| POST | `/admin/moderators` | Appoint `{user_id, rank, state?, district_code?, reason?}` (range defaults to the profile; adults only). Re-ranks an existing grant. |
| GET/PATCH | `/admin/moderators/{id}` | PATCH `{action: suspend{until?,reason}|unsuspend|revoke{reason}|restrict{removed_rights}|demote{rank,reason}|narrow{district_code}|reapply}` |
| GET | `/admin/moderators/settings` | Effective ranks, thresholds, auto-suspend, rights catalogue |
| POST | `/admin/moderators/reapply` | `{rank}`: current template to every grant of that rank |
| POST | `/admin/moderators/promotion-block` | `{user_id, blocked}` |
| GET | `/admin/moderation-actions?user_id&grant_id&action` | The action log |
| POST | `/admin/moderation-actions/{id}/reverse` | Staff undo of any action |
| GET | `/admin/moderator-nominations?status` | From the daily job |
| POST | `/admin/moderator-nominations/{id}/approve|decline` | `{note?}` |

`GET /me` carries `muted_until` (null unless muted now). User cards carry the `moderator` badge when
`moderation.show_badge` is on (default off: moderators are anonymous). The `/mod/*` responses have JSON schemas in
`/api/v1/openapi.json`; the app's contract test checks its fake backend and recorded responses against them.

`GET /admin/reports?escalated=true` lists reports sent up by moderators. Config keys: `moderation.enabled`,
`moderation.show_badge`,
`moderation.auto_promote`, `moderation.ranks`, `moderation.thresholds`, `moderation.auto_suspend`,
`moderation.max_reversal_rate`. Daily job `Moderation.Workers.Promote` at 02:00 IST.

---

## 3. Realtime (Phoenix Channels, `/socket/websocket?token=<access>&vsn=2.0.0`)

| Topic | Who may join | Server → client | Client → server |
|---|---|---|---|
| `user:<id>` | that user | `sos_alert`, `alert_update`, `contact_request`, `call_incoming`, `call_update`, `notification` | — |
| `sos:<eventId>` | owner, alerted contacts/volunteers | `status`, `location {lat,lng,accuracy_m,at}`, `counts {informed,accepted}`, `responder {id,name,status,lat,lng,eta_s}`, `escalated {level}` | owner: `location`; responder: `responder_location` |
| `call:<callId>` | caller, callee | `offer`, `answer`, `ice`, `hangup`, `peer_joined`, `media {video}`, `call_update` | same (relayed), except `call_update` |

Presence on `sos:<id>` shows who is watching.

---

## 3a. Implementation notes (backend-v3, 2026-12-21)

Details the server settled while implementing this contract. Clients rely on these.

**Errors.** Every error is `application/problem+json`:
`{type, title, status, code, detail, errors?}`. `code` is stable and machine-readable; `errors`
(field → [messages]) comes with `422 validation_failed`. Codes used:
`unauthorized` (401), `account_blocked` (403), `forbidden` (403), `not_found` (404),
`validation_failed` (422), `otp_invalid` / `otp_expired` (422 on `/auth/verify`),
`place_too_close`, `referral_already_set`, `location_pending`, `business_required`,
`upload_missing`, `bad_cursor` (422), `sos_closed`, `already_resolved`, `not_responder`,
`sos_not_resolved`, `invalid_alert_state` (409), `rate_limited` (429 + `Retry-After` seconds),
`daily_limit` (429), `account_locked` (429, admin login lockout + `Retry-After`),
`totp_required` / `totp_invalid` / `invalid_credentials` (401, admin login), `bad_origin` (403),
`sms_failed` (502). Resources that exist but belong to someone else answer **404** (ids can't be
probed); public resources (posts) answer 403 to non-owners on write.

**Auth.** `POST /auth/otp` → 204; in dev the five seed phones use OTP `123456`.
`/auth/verify` and `/auth/refresh` return `{access_token, refresh_token, expires_in: 900, user,
is_new_user}`. Access tokens are HS256 JWTs with `aud: "sosbharat-app"`; admin tokens use
`aud: "sosbharat-admin"` and a different key.

**SOS create.** `Idempotency-Key` must be 8–128 characters. A retry with the same key returns the
same event with `201` and response header `idempotent-replayed: true` (first call: `false`);
replays don't count against the 5/hour limit. Event fields: `id, user_id, status, threat,
location, accuracy_m, last_location_at, contacts_only, silent, escalation_level, alert_at, escalate_at,
informed_count, accepted_count, trigger_source, trigger_device_id, media_room, note, resolved_at, cancelled_at,
inserted_at`. `POST /sos-events/{id}/locations` → `202 {result: "stored"|"throttled"}` (stored at
most once per 3 s). `threat`: `unspecified|medical|safety|fire|accident|other`.
`trigger_source`: `app_button|ble_button|widget|volume_keys|shake|notification|other`
(`trigger_device_id` must be one of my accessories: this is the hook for BLE panic buttons).
Feedback items: `{receiver_id, rating 1..5, text?}`.

**LiveKit.** `{livekit_url, token, room}`; token TTL 2 h; room `sos-<id>`. Owner publishes camera
+ microphone; contacts/responders may publish microphone only; admin observer tokens are hidden
and subscribe-only.

**Uploads.** `POST /uploads` → `201 {upload_id, key, url, method: "PUT", headers, expires_at}`.
The client must send exactly the returned headers (with S3, `content-type` and
`content-length` are signed). Then `POST /uploads/{id}/complete` → the upload (`status:
"complete"`), or `422 upload_missing`. Purposes and limits: `avatar|post|catalog|shop|news`:
jpeg/png/webp ≤ 5 MB; `sos_recording`: audio/video ≤ 200 MB. With local dev storage the URL is
`PUT {PUBLIC_URL}/media-upload/<key>?…` and files are served from `/media/<key>`.

**Leaderboard.** `GET /leaderboard?scope=country` (default) → `{data: [rows], me: row|null}`,
row = `{rank, user_id, name, avatar_url, city, score, is_me, breakdown: {referrals, referral_places, own_places, active_days, referral_active_days}}`.

**Admin.** Admin socket path is **`/admin-socket`**
(`/admin-socket/websocket?token=<admin access token>&vsn=2.0.0`), topic `admin:sos`.
Admin setup (from the one-time link `ADMIN_APP_URL/#/setup?token=…`): `POST /admin/auth/setup
{token, password}` → 204 (password ≥ 12 chars). `POST /admin/me/totp` `{action: "setup"}` →
`{otpauth_uri, secret}`; `{action: "confirm"|"disable", code}`. `DELETE /admin/users/{id}` →
`202 {status: "purging"}`. `POST /admin/notifications/broadcast` with `dry_run: true` →
`{audience: n, sent: false}`. Post reports: `post_reports` table (one report per user and post),
`posts.reports_count`.

**Data model additions.** `point_events.period` (frequency key; unique per user/action/period),
`sos_events.egress_id` (recording job), `admins.totp_secret_enc / totp_enabled /
failed_logins / locked_until / setup_token_hash / setup_expires_at` (password optional until
setup), `admin_refresh_tokens`, `post_reports`.

**Local commerce (§5), as built.**
- **Shop JSON** (`GET /me/shop`, `PUT /me/shop`, `shop` in `GET /shops/{id_or_slug}`): `id, slug, user_id, name, category,
  description, logo_url, cover_url, whatsapp, phone (owner's phone only if phone_public), phone_public, location {lat,lng},
  place_name, address_text, opening_hours, is_paused, accepting_orders, is_open_now, does_delivery, delivery_range_m,
  delivery_charge, min_order_paise, delivery_eta_text, delivery_note, pickup_available, upi_id, accepts_cash, rating_avg,
  rating_count, orders_count`; `/me/shop` adds `status, inserted_at`.
- **PUT /me/shop** is a partial upsert: `name`, `category` (a value of `/business-categories`) and `lat`/`lng` are
  required on create. Images: `logo_upload_id` / `cover_upload_id` (completed uploads, purpose `shop`). The slug comes
  from the name on create (`-<user id>` added if taken) and does not change later. Rules: accept cash or set `upi_id`
  (`name@bank`); offer delivery or pickup. `delivery_charge` is validated: slabs are 1–10 items with `upto_m` 100–20000;
  paise are integers 0–10,000,000. `opening_hours`: `{mon..sun: [["HH:MM","HH:MM"], …]}`, ≤ 4 ranges a day, `24:00`
  allowed, IST. `{}` = always open; a missing day = closed. `DELETE /me/shop` → 204, or `409 open_orders` while orders
  are open. Without a shop, `/me/shop*` → `404 no_shop`.
- **Sections** `{id, name, position}` (max 30). **Items** `{id, shop_id, section_id, title, description, image_urls,
  price_paise, mrp_paise, unit_label, in_stock, max_per_order, position, status: active|hidden}`. Create/update take
  `upload_ids` (≤ 4, purposes `catalog` or `shop`); `mrp_paise` must be ≥ `price_paise`. Reorder bodies: `{ids: [...]}`,
  answering with the reordered list `{data}`. List endpoints answer `{data: [...]}`. Limits: `422 catalog_limit` (300
  items), `section_limit`. Deleting a section keeps its items (`section_id` → null).
- **Nearby**: lat/lng required (422 otherwise); `radius_m` (default 20000, clamped 500–50000), `limit`, `cursor`.
  The card is `{id, slug, name, category, logo_url, location, place_name, rating_avg, rating_count, does_delivery,
  pickup_available, min_order_paise, delivery_eta_text, distance_m, delivers_here, delivery_quote_preview:
  {charge_paise, free_above_paise} | null, is_open_now}`. `delivery_quote_preview` is the charge at that distance
  before free_above. `open_now=true` filters each page after the distance query, so a page may hold fewer rows than
  `limit`; keep following `next_cursor`.
- **Quote** (public, no auth needed) always answers **200** with `problems`; it never answers 422 for cart problems.
  Problem codes: `item_unavailable`, `qty_over_max`, `price_on_request` (each with `item_id`), `delivery_not_offered`,
  `pickup_not_offered`, `location_required`, `out_of_delivery_range`, `below_min_order`, `shop_closed`. Totals are null
  when any price is unknown; `delivery_charge_paise` is null when delivery isn't possible. The response also echoes
  `fulfilment`. Items: 1–50 lines, `qty` 1–999, each item once, `note` ≤ 200. The body is validated (422).
- **POST /orders**: `Idempotency-Key` is required (8–128 chars). First call → `201`; a replay → **200** with the same
  order and `idempotent-replayed: true`. Body → `{order, upi_link}` (`upi_link` is null unless the payment method is
  upi; it also carries `cu=INR`). `price_on_request` does **not** block an order: it is placed with null totals and the
  shop confirms the price. Errors:
  - 422: `shop_closed`, `item_unavailable` / `qty_over_max` (`errors: {item_ids: [...]}`), `delivery_not_offered`,
    `pickup_not_offered`, `location_required`, `out_of_delivery_range`, `below_min_order`, `own_shop`,
    `payment_not_accepted`, and `validation_failed` (address_text 3–300 for delivery, buyer_note ≤ 500).
  - 429: `too_many_open_orders` (3 open per buyer per shop), `rate_limited` (10 placed orders per buyer per hour;
    failed attempts don't count).
  - 404: unknown or inactive shop.
- **Order JSON** (`reviewed`: the buyer has rated it): `{id, number, status, reviewed, status_history: [{status, at, by: buyer|shop|import}], cancel_reason,
  fulfilment, items, subtotal_paise, delivery_charge_paise, total_paise, payment_method, buyer_note, distance_m,
  delivery_address_text, delivery_location, buyer: {id, name, avatar_url, phone}, shop: {id, slug, name, logo_url,
  whatsapp, phone, location, upi_id}, inserted_at, updated_at}`.
  - The shop gets `delivery_address_text`, `delivery_location` and `buyer.phone` as null until the order has been
    accepted.
  - If the shop was deleted, `shop` is `{id: null, name}`.
  - `GET /orders/{id}` and `POST /orders/{id}/status` add `upi_link` for the buyer.
  - `GET /me/orders?role=shop` lists orders of my shop; `status` may be a comma-separated list.
  - Someone else's order → 404.
- **Transitions**: the shop may go accepted→out_for_delivery or accepted→ready_for_pickup without `preparing`.
  Delivery-only statuses (`out_for_delivery`, `delivered`) and pickup-only statuses (`ready_for_pickup`, `picked_up`)
  must match the order's fulfilment. `cancelled_by_shop` needs `reason` (422) and is allowed from accepted or
  preparing. A forbidden move → `409 invalid_transition`; an unknown status → 422.
  - Push `data`: `{type: "order", order_id, role: "shop"|"buyer", route}`.
  - Channel event `order_update`: `{type, order_id, role, route, status, number}`.
  - The shop also gets a push (channel `orders`) when the buyer cancels.
- **Reviews**: `POST /orders/{id}/review {rating 1..5, text?}` → `201 {id, order_id, shop_id, rating, text,
  inserted_at}`. Responses: `409 order_not_completed` before delivered/picked_up, 403 for the shop owner, 422 for a
  second review. Shop page `reviews`: last 5 `{rating, text, name, inserted_at}`.
- **Stats** `GET /me/shop/stats?from&to` (IST dates, default the last 30 days, ≤ 1 year) → `{from, to, orders,
  by_status: {status: n}, completed, revenue_paise, top_items: [{catalog_item_id, title, qty}]}`.
- **Admin**:
  - `GET /admin/shops?status&category&q&cursor` and `GET /admin/shops/{id}` (with sections, all items and reviews)
    need `shops.read`.
  - `PATCH /admin/shops/{id} {status: active|hidden|blocked, reason?}` needs `shops.moderate` and is audited
    `shop.moderated`. Hidden or blocked shops disappear from the public endpoints.
  - `GET /admin/orders?status&shop_id&buyer_id&cursor` and `GET /admin/orders/{id}` need `shops.read` and show full
    details.
- **Other changes**:
  - `GET /users/{id}` returns `shop: {id, slug, name, category} | null`. `users.business` is gone from `/me`.
  - Business posts need an active shop (otherwise `422 business_required`); the post JSON has `shop_id`.
  - Orders store `seller_id` and `shop_name`, so history survives deleting a shop.

**Volunteering at a shop.** `PUT /me/shop` accepts `also_volunteer_here: true`: a volunteer place named
"<shop name> (shop)" is created at the shop's location in the same transaction, by the normal place rules. If a rule
fails the shop is still saved. The response then carries `volunteer_place: {created: true, place_id}` or
`{created: false, code: "place_limit"|"place_too_close"}` (the key is absent when the flag wasn't sent).
The import and the §5 data migration do the same for v2/v3 business locations of volunteers: the location
becomes the shop's location and, when the rules allow (fewer than 3 volunteer places, none within 500 m), also a
volunteer place "<business or place name> (shop)".

**Neighbourhood.** `cell` is a STORED generated column (`ST_GeoHash(geo::geometry, 6)`, accepted by PG 17 / PostGIS
3.5 since ST_GeoHash is immutable); clients never send it. `/me` and the auth responses include `home_cell` (cell of
the first volunteer place, or null). `GET /me/neighbourhood` uses `lat`/`lng` when given, else the home cell
(`422 home_place_required` when there is none). `volunteers_active_7d` = distinct volunteers (is_volunteer, active,
seen in the last 7 days) with a volunteer place in the 9 cells; `shops` = active shops; `posts_7d` = active posts
created in the last 7 days.

**Nearby search (§7), as built.**
- `GET /search/nearby` (public). `q` 2–80 characters with at least 2 letters/digits after normalising, else 422.
  `radius_m` 100–25000 (default 5000), `limit` ≤ 30 (default 20), `types` a comma list of `item,shop,post`
  (422 otherwise). Extra filter `in_stock=true`. `open_now`, `delivers_to_me` and `in_stock` filter items and shops
  only, so posts are left out when any of them is set.
- Result shapes are exactly §7.1; `type:"shop"` carries the same card as `/shops/nearby`, and `type:"post"` the
  normal post JSON. `distance_m` is an integer; `score` is rounded to 6 decimals.
- `delivers_here` and `delivers_to_me` are computed for the search point (`lat`/`lng`), with or without a token.
- Posts: kinds `business` and `offer` only, active, not expired, with `show_location = true` (a post with a hidden
  location is never ranked by distance).
- Order: score desc, then distance, then type (item, shop, post), then id. `next_cursor` encodes
  `[score, distance_m, type, id]` (opaque); it is keyset, with no OFFSET.
- Matching: full text with prefix matching on words of 3+ characters, OR'ed over the synonym variants of the query
  (a query containing a synonym term also runs with every other term of its group). Trigram word similarity (typos,
  threshold 0.5, set per connection in the Repo `parameters`) applies to queries of 4+ characters only; shorter ones matched too much noise ("gud" → "Gupta").
- Item `search` weights: title A, unit_label B, description C. The section name is not included (it lives in
  another table and can't be in a generated column).
- `GET /search/suggest?q&lat&lng` (public): `{data: [{text, type: "item"|"shop"}]}`, at most 8, distinct names.
  It matches names that start with `q` or have a word that starts with `q`, ranked: starts-with first, then
  similarity, then shorter. `q` needs 1+ letter or digit.

**Performance pass (§7.3), as built.** No response shape changed. Behaviour changes:
- `/shops/nearby` sorts by KNN distance (`geo <-> point`, sphere distance, within 0.3% of the spheroid distance).
  `distance_m` is that value. `q` now matches the normalised name (contains) or the shop's full text (name,
  category, description) instead of `ILIKE` on name/description.
- Feed: ranking is computed over a bounded candidate set, not every post in 1000 km. The set is the union of:
  - the newest 600 matching posts of the last 30 days within the radius;
  - the newest 400 matching posts within 15 km, any age (without `q` or `category`: from the newest 40 of each ~5 km area).

  A busy metro can't crowd out the neighbourhood, and older posts (whose v2 score is near its floor anyway) only
  come from nearby. Same score, same cursor.
- SOS volunteer alerts now pick the **nearest** volunteers (up to the per-level cap). Before, they picked the
  lowest user ids within the radius.
- Leaderboard: country, state and city rankings are computed once per scope and shared by all callers for 5 minutes,
  including each caller's `me` row. `nearby` is still per caller.
- Database connections run with `jit = off` (planning-time JIT cost 100–300 ms on these short queries).

**Typed post kinds.** Post JSON always carries `kind`, `details` (`{}` for basic kinds) and `expires_at`.
- Creating `job|help|classified|offer|alert|issue|event|request` needs the kind in system_config
  `features.post_kinds` (a JSON list, default `[]`; admins set it via `PUT /admin/config/features.post_kinds`), else
  `422 kind_not_enabled`. Existing posts of a kind keep working if it is disabled later.
- `details` errors come as `422 validation_failed` with keys `details.<field>`. Unknown detail keys are dropped.
  Server-side counters can't be set by clients and are kept on edits (`PATCH /posts/{id}` with `details` replaces the
  rest).
- Per kind (`?` = optional):
  - **job**: `category` (domestic_help, driver, delivery, shop_assistant, tutor, cook, security, construction, office,
    skilled_trade, other), `type` (daily_wage, part_time, full_time, gig, internship), `pay_period` (hour, day, week,
    month, fixed, negotiable), `pay_amount_paise` (required unless negotiable), `openings?` 1–1000, `timings?` ≤100,
    `requirements?` ≤1000. Expires after 30 days.
  - **help**: `category` (blood, ride, errand, elderly, childcare, lost_found, pet, other), `urgency` (low, normal,
    high, critical), `blood_group` (A+ … O−; required for blood). Server: `responses_count`.
  - **classified**: `mode` (sell, give, lend), `price_paise?` (must be empty/0 for give).
  - **offer**: `valid_until` (future, ≤ 90 days; becomes `expires_at`), `shop_id` (must be my active shop; stored as
    the post's `shop_id`, not in details).
  - **alert**: `category` (power_cut, water_supply, road_blocked, scam, suspicious_activity, weather, other),
    `expires_in_hours?` 6–24 (default 12; becomes `expires_at`, not stored in details). Server: `confirmations`.
  - **issue**: `category` (pothole, streetlight, garbage, water_logging, drainage, water_supply, stray_animals,
    other), `status?` (open, reported, fixed; default open). Server: `upvotes`.
  - **event**: `starts_at` (future, ≤ 1 year), `ends_at` (after starts_at, ≤ 7 days later; becomes `expires_at`),
    `venue` 2–200, `capacity?`. Server: `rsvp_count`.
  - **request**: `wanted_text` 2–300, `category?` (a business category). Expires after 30 days.
- The feed's default `kinds` is `post,business,testimonial` (testimonials kept so the v3.0 feed doesn't change).
  Expired posts never appear in the feed or feed search; `GET /posts/{id}` and `/users/{id}/posts` still return them.

**Privacy and SOS ID (§6), as built.**
- **Storage**: `users.referral_code` was renamed to `users.sos_id` and is stored normalised (upper case, A–Z/0–9,
  4–16 characters, unique). New codes are 6 characters from `23456789ABCDEFGHJKMNPQRSTUVWXYZ`. Imported and older
  codes keep their characters, so a code may contain 0/1/O/I/L. API responses always use the display form
  `SB-XXXX-YY`. Input may use any case, spaces or dashes, with or without the `SB` prefix.
- **Referrals**: the `referral_code` parameter (on `/auth/verify` and `PATCH /me`) keeps its name but takes an SOS
  ID. `GET /me/referrals` → `code` is the display form.
- **Import**: v2 `referralId` is kept (normalised). If it is missing or invalid, the import uses the v2-style code
  (base36 of 100000000 + id). Duplicates fall back to that code too.
- **`/me`**: adds `sos_id`, `sos_id_rotated_at`, `show_full_name`, `share_phone_with_contacts` (the last two are
  settable via `PATCH /me/settings`); `referral_code` is gone.
- **`POST /me/sos-id/rotate`** → the updated `/me`.
  - A second rotation within 30 days → `429 sos_id_rotate_limit`.
  - The old code stops working at once for lookups, new contacts and referrals.
  - Existing contacts and referral credit are kept, because they link by user id.
- **Lookup limit**: `GET /users/by-sos-id/{code}` and `POST /me/contacts {sos_id}` share one limit, 20 per user per
  24 h (429 `rate_limited`).
  - by-sos-id requires sign-in and answers the user card plus `first_name` and `is_verified_neighbour` (always
    false until v3.1).
  - Unknown code → `404 sos_id_not_found`.
- **Contacts**: `POST /me/contacts` takes `{sos_id}` or `{phone}`, never both (422).
  - Adding by SOS ID needs no `name` (it defaults to the display name).
  - Adding yourself → `422 own_sos_id`.
  - The target's phone is stored for SMS alerts but never returned.
  - Contact JSON adds `added_via: "phone"|"sos_id"`. `phone` is null unless I added the contact by phone or they set
    `share_phone_with_contacts`. `contact_user` = user card + full `name`.
  - Contact requests: `from` = user card + full `name`, no phone. The same applies to the push and the
    `contact_request` channel event (`{id, from: {id, name, display_name, sos_id}}`).
- **UserCard** `{id, sos_id, display_name, avatar_url, badges}` (badges so far: `"ambassador"`). Where it appears:
  - post and comment `user`;
  - likes rows `{user_id, user, liked_at}`;
  - leaderboard rows `user` (plus `name` = display name);
  - SOS responders `user` (plus `name` = first name);
  - feedback targets `user` (plus `name` = first name);
  - shop reviews `user` (plus `name` = display name);
  - order `buyer` (card + `name` + `phone`: full name and phone only once the shop has accepted).
  - `GET /users/{id}` = card + `profession`, `is_ambassador`, `shop`; it has no `name` field any more.
  - Calls: `caller_name` is the display name, plus `caller_sos_id`.
  - SOS channel presence: first name + `sos_id`.
- **Display name**: first name + last-name initial ("Ravi M."), or the full name with `show_full_name`.
  SOS screens (volunteer view of the owner, responders, rating screen) use the first name only.
- **SOS details by viewer**:
  - owner: owner `name` + `phone`;
  - contact (an emergency contact of the owner who hasn't declined): full `name`, and `phone` only if the owner set
    `share_phone_with_contacts`;
  - volunteer: first name, no phone;
  - admin: everything.
  - In all cases `owner` also carries the user card fields.
- **Admin**: every response that shows users' phones writes `audit_log` action `phone.viewed` with
  `meta: {endpoint, user_ids}`: `GET /admin/users`, `GET /admin/users/{id}` (contacts with phones),
  `GET /admin/sos-events/{id}`, `GET /admin/orders`, `GET /admin/orders/{id}`. Admin user summaries include `sos_id`.
- **`vouches` table**: created as specified in §6.4, plus a check that voucher ≠ vouchee. No endpoints yet.
- **Dev seeds**: the demo users have fixed SOS IDs ASHA22, RAVI22, MEERA2, ARJUN2 and KAVITA.

**Raise SOS for someone (§8), as built.**
- **Trust**: `PATCH /me/contacts/{id}` with `can_raise_sos` / `share_last_location` (booleans, else 422).
  - Only the owner of the contact row can change them; anyone else gets 404.
  - Setting either to true on a contact that is not on the app or not `accepted` → `422 contact_not_accepted`.
  - `share_last_location` is forced to false whenever `can_raise_sos` is false.
  - Contact JSON adds `can_raise_sos` and `share_last_location`.
  - Granting or removing trust pushes the contact (`type: trust_changed`, route `/me/trusted-by`) and writes
    `contact.trust_granted` / `contact.trust_revoked`. A change to `share_last_location` alone writes `contact.trust_updated`.
- **`GET /me/trusted-by`** → `{data: [{contact_id, user: UserCard, relationship, home_place_name, has_last_location,
  last_location_age_s, open_sos_event_id}]}`.
  - `relationship` is the label the person gave me.
  - `home_place_name` is the name of their first place.
  - `has_last_location` / `last_location_age_s` are only set when they share it with me and it is under 24 h old.
  - `open_sos_event_id` is their open SOS, if any (whoever raised it), so the app can lead back to it.
  - No phones.
- **`PUT /me/last-location {lat, lng, accuracy_m?}`** → `200 {stored: true|false}`.
  - `false` means throttled: the last fix is under 10 min old.
  - `422 location_sharing_off` when no contact has both `can_raise_sos` and `share_last_location`, and the daily
    check-in is off or doesn't share it (§9.4).
  - Purged by the daily purge job after 7 days without an update, and cleared on a deletion request.
- **`POST /sos-events {for_user_id, …}`** returns the event without `media`:
  - `201 {sos_event, existing: false}` when created;
  - `200 {sos_event, existing: true}` when the person already has an open SOS (theirs or remote). It is returned,
    never superseded;
  - `200` with `idempotent-replayed: true` on a replay.

  Other details:
  - Wrong relationship → 404; `for_user_id` that isn't an integer → 404.
  - `location_source` is required: `home_place` takes an optional `place_id` (default: their first place; 422 if they have
    none), `last_known`, or `map_pick` with `lat`/`lng`.
  - `note` ≤ 500. The event has `trigger_source: "other"`, `status: active` and no countdown.
  - `notify_nearby_now: false` stores `contacts_only = true`, so volunteers come from the normal escalation timer.
  - Rate limits → `429 remote_sos_limit`; an existing open SOS is returned before limits are checked.
- **Fan-out**:
  - The raiser is never alerted for their own remote SOS. Volunteers who are the person's contacts are skipped, as before.
  - Contact push text: "SOS for Kamla D., raised by Rohit D. (son): <note>. They may not be able to answer." (neutral
    pronoun).
  - Volunteer push text adds "Raised by a family member; they may not be able to answer."
  - Alert inbox `sos_event` adds `raised_remotely`.
  - The person gets a realtime `sos_raised_for_you` on `user:<id>` and an SOS-priority push (`type: sos_raised_for_you`,
    route `/sos-events/{id}/owner-check`).
- **The person**:
  - `POST /sos-events/{id}/owner-ok` (owner only) → the event, `status: cancelled`. Audit `sos.owner_ok` plus
    `sos.cancelled {reason: owner_ok}`. Everyone alerted, and the raiser, get "<name> is OK".
  - `POST /sos-events/{id}/need-help` (owner only) → `{sos_event, media}`. It appends the note "I need help",
    broadcasts `owner_responded {response: need_help}` on `sos:<id>`, and pushes the raiser. The app then
    publishes as in a normal SOS.
  - Both answer `409 sos_closed` once the event is closed.
- **The raiser (coordinator)**:
  - `GET /sos-events/{id}` uses the contact view: owner full name, phone only if the owner shares it with contacts.
  - `PATCH /sos-events/{id} {note}` appends to `notes`. The raiser may only send `note` (422 without it). The owner's
    `note` also updates `note` and appends.
  - Notes are `[{by, name, text, at}]`.
  - `POST …/resolve {outcome?: helped|hospital|false_alarm|other, text? ≤500}` (owner or raiser) adds `outcome` and
    `outcome_text`.
  - Also allowed: `cancel`, `escalate`, `feedback-targets`/`feedback` after resolution, and `media-token` as a viewer
    (never a publisher).
  - Not allowed: `locations`, `owner-ok` and `need-help` (403).
  - P2P calls with `sos_event_id`: raiser ↔ accepted responders of that open event, both ways. With anyone else, 403.
- **Event JSON** adds `notes`, `location_source` (`device` for normal SOS), `outcome`, `outcome_text`, and `raised_by`:
  - the event list, history and PATCH responses: a UserCard or null;
  - `GET /sos-events/{id}`: owner, contacts, raiser and admins get the UserCard plus `relationship`; volunteers and
    responders get `{first_name, relationship}`.
- **Admin**: `GET /admin/sos-events?remote=true|false`; rows include `raised_by` and `location_source`.

**Shop WhatsApp visibility (§5.1), as built.**
- One rule, `Shop.public_whatsapp/1`, used by the shop page, `/shops/nearby` cards (which now include `whatsapp`), search
  results, order JSON (`shop.whatsapp`) and business/offer posts. Non-owners get `whatsapp` only when `phone_public`, or when
  `accepting_orders` **and** `whatsapp_orders_ack_at` is set. Otherwise they get null. The owner (`/me/shop`, admin) always sees it.
- Posts store the number as non-owners may see it. Every shop update (`PUT /me/shop`, `PATCH /me/shop/status`) re-syncs
  the shop's business/offer posts, so feeds and search need no join. Business posts without a shop (v2) keep the
  number the author typed into the post.
- **New shops start with `accepting_orders: false`** (the column default changed). Turning it on, at create or later, needs:
  - a `whatsapp` number: otherwise 422 `validation_failed` with `errors.whatsapp`;
  - the first time, `ack_whatsapp_orders: true`: otherwise 422 with `errors.ack_whatsapp_orders`.

  `whatsapp_orders_ack_at` is then stored and returned to the owner; turning orders off and on again doesn't ask again.
  While orders are on, the number can't be removed (422).
- Shops imported from v2 (or older rows) that accept orders without the acknowledgement keep the number private until
  the owner confirms. Imported shops now start with orders off, because the importer relies on the column default.
- Dev seeds: the demo shops accept orders with the acknowledgement set.

**Not built yet:** web push (VAPID), multipart upload for long recordings.

---

## 5. Local commerce: shops, catalog, cart, delivery and orders (v3.0, replaces the catalog parts of §1/§2.8)

Goal: a small shop or home business can list products and say whether, how far and at what charge it delivers.
A nearby buyer can then find shops, fill a cart and place an order the shop can manage. No payment gateway
(free-only rule): payment is cash on delivery or a UPI deep link. All money values are integer **paise**.

### 5.1 Data
- **shops** (replaces `users.business` jsonb; one per user for now):
  - identity: id, user_id (unique), name, slug (unique), category (business-categories value), description (≤1000), logo_key, cover_key, whatsapp, phone_public (bool)
  - location: geo, place_name, address_text
  - hours: opening_hours (jsonb `{mon:[["09:00","21:00"]], ...}`, Asia/Kolkata), is_paused (temporarily closed), accepting_orders (bool)
  - delivery: does_delivery, delivery_range_m (100–20000), delivery_charge (jsonb: `{type: "free"|"flat"|"per_km"|"distance_slabs", flat_paise, per_km_paise, base_paise, slabs: [{upto_m, paise}], free_above_paise}`), min_order_paise, delivery_eta_text ("30–45 min"), delivery_note
  - pickup_available
  - payment: upi_id (optional, shown to the buyer for UPI payment), accepts_cash (bool)
  - counters and status: rating_avg, rating_count, orders_count, status (`active|hidden|blocked`; admin)
  - search (§7): `name_norm` (generated, trigram GIN) and `search` (generated tsvector: name A, category B, description C, GIN)
  - partial GiST index on geo for active shops.
- **Shop WhatsApp visibility** (decided 2026-12-21):
  - **Rule.** `whatsapp` is returned to non-owners (shop page, `/shops/nearby`, search, business and offer posts) only when
    `phone_public OR accepting_orders`. Otherwise it is `null`. This is one serializer rule, with a test for each case.
  - **Turning on online orders.** Setting `accepting_orders: true` (`PUT /me/shop` or `PATCH /me/shop/status`) requires a
    `whatsapp` number (422 otherwise). The app shows a one-time confirmation before enabling it: "Orders also come to
    your WhatsApp, so buyers will see this number." It needs `ack_whatsapp_orders: true` in the request the first time, and the
    shop stores `whatsapp_orders_ack_at`.
  - **`is_open_now`** means open by hours and not paused, also for shops without online orders. Taking an order also needs `accepting_orders`.
  - **Showcase-only shops.** A shop that only shows its location and products (`accepting_orders: false`) keeps its number private
    unless it sets `phone_public`.
  - **Placing an order.** It is still recorded in the app (§5 state machine). After placing it, the buyer's app offers "Send order
    on WhatsApp", a wa.me link with a prefilled summary (order number, items, total, pickup/delivery). It is optional, and the
    buyer is told it shares their number with the shop.
- **catalog_sections**: id, shop_id, name, position. (e.g. "Breads", "Cakes")
- **catalog_items**:
  - id, shop_id, section_id (nullable), title (≤120), description (≤1000), image_keys (text[] ≤4)
  - price_paise (nullable = "price on request"), mrp_paise (nullable, for a strike-through), unit_label ("500 g", "1 dozen")
  - in_stock (bool), max_per_order (nullable), position, status (`active|hidden`)
  - search (§7): `title_norm` (generated, trigram GIN) and `search` (generated tsvector: title A, unit_label B, description C, GIN)
- **orders**:
  - id, number (human readable, e.g. `SB-24-000123`), buyer_id, shop_id
  - items (jsonb snapshot `[{catalog_item_id, title, unit_label, qty, unit_price_paise|null, note}]`)
  - fulfilment (`delivery|pickup`), delivery_address_text, delivery_geo, distance_m
  - subtotal_paise, delivery_charge_paise, total_paise (null parts when any item is price-on-request), payment_method (`cash|upi`), buyer_note
  - status (`placed|accepted|rejected|preparing|out_for_delivery|ready_for_pickup|delivered|picked_up|cancelled_by_buyer|cancelled_by_shop`)
  - status_history (jsonb `[{status, at, by}]`), cancel_reason
  - Indexes on (shop_id, status) and (buyer_id).
- **shop_reviews**: id, shop_id, order_id (unique), buyer_id, rating 1..5, text (≤500). Allowed only after delivered/picked_up.
- Posts with `kind=business` link to `shop_id`.

### 5.2 Rules (server-enforced)
- **Delivery quote**: `distance_m` = straight-line distance (ST_Distance) between the shop and the delivery point.
  - Out of range → 422 `out_of_delivery_range`. This is a hard error, and the app shows "Pickup only" instead.
  - Charge by type:
    - free: 0
    - flat: `flat_paise`
    - per_km: `base_paise + ceil(distance_km) × per_km_paise`
    - distance_slabs: the first slab with `upto_m ≥ distance`
  - If `free_above_paise` is set and subtotal ≥ it → 0.
- **Order checks**:
  - Below `min_order_paise` → 422 `below_min_order`.
  - Item out of stock or hidden → 422 `item_unavailable` with the item ids.
  - Shop closed per hours, paused or not accepting → 422 `shop_closed`, unless the order is scheduled (later).
  - The server recomputes every price from the current catalog. It never trusts client prices.
- **Allowed status transitions**:
  - shop: placed→accepted|rejected, accepted→preparing→out_for_delivery→delivered (delivery), or →ready_for_pickup→picked_up (pickup); cancelled_by_shop with a reason, before out_for_delivery or ready_for_pickup.
  - buyer: cancelled_by_buyer only while `placed`.
- **Notifications** (push + `user:<id>` channel event `order_update`):
  - new order → shop owner, with a sound and the Android channel `orders`
  - every status change → buyer.
- **Rate limits**: 10 orders per buyer per hour; 3 open (unfinished) orders per buyer per shop.
- **Privacy**:
  - The buyer's phone and address go to the shop only after it accepts.
  - The shop's exact location is public: a shop is a public place. Its owner's home places are never exposed.
- **Daily limits**: they don't apply to catalog edits. Max 300 items per shop.

### 5.3 Endpoints (🔒 unless noted)
| Method | Path | Notes |
|---|---|---|
| GET | `/shops/nearby?lat&lng&q&category&delivers_to_me=true&open_now&cursor` | public. Distance-sorted. `delivers_to_me` filters `distance ≤ delivery_range_m`. Returns `distance_m`, `delivers_here`, `delivery_quote_preview`, `is_open_now`, rating. |
| GET | `/shops/{id_or_slug}` | public shop page: profile, hours, delivery terms, sections + items (in-stock first), rating, recent reviews |
| POST | `/shops/{id}/quote` | `{items:[{catalog_item_id, qty}], fulfilment, lat?, lng?}` → `{subtotal_paise, delivery_charge_paise, total_paise, distance_m, problems:[{code, item_id?}]}`. Live cart summary, no side effects. |
| GET/PUT/DELETE | `/me/shop` | create or update my shop (PUT upsert). Upload logo and cover via `/uploads` purpose `shop`. |
| PATCH | `/me/shop/status` | `{is_paused?, accepting_orders?}` (quick toggles) |
| GET/POST/PATCH/DELETE | `/me/shop/sections[/{id}]`, PUT `/me/shop/sections/order` | |
| GET/POST/PATCH/DELETE | `/me/shop/items[/{id}]`, PUT `/me/shop/items/order`, PATCH `/me/shop/items/{id}/stock` `{in_stock}` | |
| POST | `/orders` | `Idempotency-Key`. `{shop_id, items:[{catalog_item_id, qty, note?}], fulfilment, address_text?, lat?, lng?, payment_method, buyer_note?}` → order (+ `upi_link` when the payment method is upi and the shop has an upi_id: `upi://pay?pa=..&pn=..&am=..&tn=<order number>`) |
| GET | `/me/orders?role=buyer\|shop&status&cursor` | |
| GET | `/orders/{id}` | buyer or shop owner |
| POST | `/orders/{id}/status` | `{status, reason?}`; transition rules above |
| POST | `/orders/{id}/review` | buyer, after completion |
| GET | `/me/shop/stats?from&to` | orders, revenue (from completed orders with prices), top items |
| GET | `/admin/shops?…`, PATCH `/admin/shops/{id}` `{status}`, GET `/admin/orders?…` | admin (`shops.read`, `shops.moderate`, new permissions) |

The old `/users/{id}/catalog`, `/me/catalog/*`, `/me/business*` and the old `/orders` shape are **replaced** by this section.

### 5.4 App UX (frontend-v3)
- Community gets a top segmented switch: **Posts | Shops**. Shops lists nearby shops:
  - cards with logo, name, category, distance, open/closed, a "Delivers to you" chip with the charge (e.g. "₹20 delivery · free above ₹300"), or "Pickup only"
  - filters: category, open now, delivers to me.
- Shop page:
  - cover, logo, rating, hours, delivery terms and minimum order
  - sections as sticky tabs; item cards with photo, price/MRP, unit, a quantity stepper and "Add"
  - a floating cart bar ("3 items · ₹240 · View cart").
- Cart:
  - one cart per shop, saved locally
  - quantities, a note per item, a delivery/pickup toggle, and an address (saved places, current location or map pick)
  - a live quote with problems shown inline, and the payment method (Cash, or UPI when available)
  - place order → order tracking screen with a status timeline, call/WhatsApp shop buttons and a cancel button while `placed`.
- My shop (Account → My shop):
  - setup wizard: details → location → delivery and charges (with a live "example: 2.4 km → ₹35" preview) → hours → payment
  - catalog manager: sections, items, drag to reorder, stock toggle
  - incoming orders inbox with sound, accept/reject and status buttons
  - quick "Pause shop" toggle; simple stats.
- Business posts show "View shop", plus "Delivers to you" when it applies.

## 6. Privacy: SOS ID instead of phone numbers (v3.0)

Principle: **other users never see your phone number unless you chose to share it with them.**
People find, add, rate, vouch for and call each other by an **SOS ID**, as v1 already did on its rating screen
(which showed `referralId` instead of the phone).

### 6.1 SOS ID
- Every user has a public `sos_id`: the existing v2 `referralId` code is kept on import, so codes people already
  shared keep working. New users get a 6–8 character code from an unambiguous alphabet (no 0/O/1/I/L), shown
  upper-case and grouped (e.g. `SB-7KQ4-M2`), and stored normalised and unique (case-insensitive).
- It serves as both the invite/referral code and the contact code. `referral_code` in earlier sections means `sos_id`.
- `POST /me/sos-id/rotate`: issue a new code if the old one is being abused. The old code stops working for new
  contact requests (existing links stay), at most once per 30 days. Referral credit stays.
- The app shows it on Account → "My SOS ID" with a QR code (`sosbharat://id/<code>` and
  `https://sosbharat.com/id/<code>`), plus share and copy buttons.

### 6.2 Adding emergency contacts by SOS ID or phone
- `POST /me/contacts` accepts `{sos_id}` **or** `{phone}` (one of them), plus name/relationship.
  - **By SOS ID**: the target gets a contact request (push + `user:` channel) showing the requester's name and
    SOS ID only. Neither side sees the other's phone unless they turn on sharing (6.3). Until the target accepts,
    status is `pending`. Pending-by-SOS-ID contacts **do** receive SOS alerts in v3.0, as phone contacts do (§2.4);
    a declined one never does.
  - **By phone**: as before (works for people not yet on the app; linked when they join).
  - Unknown SOS ID → 404 `sos_id_not_found`. Rate limit: 20 lookups/day per user, to stop people guessing codes.
- `GET /users/by-sos-id/{code}` → minimal card `{sos_id, first_name, avatar_url, is_verified_neighbour}`
  (used to confirm before adding or vouching). Rate limited the same way.
- SOS alerts, live location, the LiveKit stream and **in-app calls** (§2.7 P2P) work between contacts without phone numbers.

### 6.3 Who sees what
| Viewer → data | Phone | Name | SOS ID | Exact location |
|---|---|---|---|---|
| Public (posts, comments, likes, leaderboard) | never | display name (first name + initial by default; full name optional) | yes | never (posts: approximate, see show_location) |
| Volunteer receiving an SOS alert | never | first name | yes | the person in danger's live location, only while the SOS is active and only after **accepting** |
| Person in danger seeing responders | never (call in-app) | first name | yes | responder's live location while en route |
| Rating screen (after SOS) | never | first name | yes | — |
| Emergency contact added **by phone** | yes (they already know it) | full name | yes | during SOS |
| Emergency contact added **by SOS ID** | only if the user turned on `share_phone_with_contacts` | full name | yes | during SOS |
| Shop (orders) | buyer phone only after the shop accepts (§5) | buyer name | yes | delivery address after accept |
| Buyer seeing a shop | shop's public phone if `phone_public`; shop WhatsApp if `phone_public` or `accepting_orders` (§5.1) | shop name | — | shop location (public) |
| Job employer (v3.2) | after mutual accept | — | yes | — |
| Admin | yes (every view of a phone is written to audit_log) | yes | yes | yes |

- New user setting `share_phone_with_contacts` (default **false**) in `/me/settings`.
- API rule: user summaries everywhere use one `UserCard` view `{id, sos_id, display_name, avatar_url, badges}`. Phone
  numbers appear only in the endpoints the table allows, and each of those has a test.
- Display name default: first name + last-name initial ("Priya S."). The user can choose to show their full name.

### 6.4 Verified neighbour (v3.1 groundwork, privacy-first)
- Vouching works by **SOS ID or by scanning the other person's QR code in person**. A QR scan where both phones
  report locations within 200 m of each other counts as an "in-person" vouch, which weighs more.
- Vouches are visible only as a count and badge ("Verified neighbour"), never as a list of who vouched.
- The `vouches` table: id, voucher_id, vouchee_id, method (`code|qr_in_person`), cell, inserted_at, revoked_at. Unique (voucher, vouchee). Max 10 vouches given per month.
  The table is created in v3.0; the endpoints come in v3.1.

## 7. Nearby search: products, shops, posts (v3.0)

Answers "where is the nearest atta / school shoes / AC repair?" with one search box, sorted by distance.

### 7.1 Endpoint
`GET /search/nearby?q&lat&lng&radius_m&types&category&open_now&delivers_to_me&cursor&limit` (public; a token is optional and adds `delivers_here` for the caller's address)
- `q` is required, 2–80 chars. `radius_m` defaults to 5000 (max 25000); when it is not sent and 5 km has no full match, 25 km is searched. `types` is a subset of `item,shop,post` (default all). `limit` ≤ 30.
- Response: `{data: [result], next_cursor, matched}`. `matched` is `all`, or `some` when no result has every word (the app says so). Each result is one of:
  - `{type:"item", item:{id,title,unit_label,price_paise,mrp_paise,image_url,in_stock}, shop:{id,slug,name,is_open_now,delivers_here}, distance_m, score}`
  - `{type:"shop", shop:{…shop card…}, distance_m, score}`
  - `{type:"post", post:{…post card; every kind except testimonial, alert and issue; no jobs for minors…}, distance_m, score}`
- Ranking: `score = text_rank × distance_factor × availability`, ordered by score then distance.
  - text_rank combines the ts_rank of the FTS match with trigram similarity.
  - distance_factor uses the same curve as the feed.
  - availability: in_stock and open_now ×1.2, out of stock ×0.5.
- The cursor is keyset on (score, distance, type, id) and carries the radius. No OFFSET.
- `GET /search/suggest?q&lat&lng` (public): up to 8 completions from item/shop names within 10 km, for typeahead. Answers in under 50 ms.

### 7.2 Matching (how people in India really type)
`Search.Query` reads the typed text; `test/.../search_real_life_test.exs` holds the queries that must work. When a
real search disappoints, add it there first.
1. **Normalise** (`Search.Words.normalize/1` = SQL `sb_norm`): lowercase, one spelling per Hindi/Gujarati letter, Latin
   digits, "5kg" → "5 kg", "Lay's" → "lays".
2. **Known words and phrases**: the longest run of words in the word list, as written, then by sound (doodh/dudh,
   kela/kele, दूध/dudh), then with a typing mistake (1 from 5 letters, 2 from 9).
3. **Filler is dropped**: chahiye, near me, ki dukan, price, wala…
4. **Quantities** ("5 kg", "500 ml") lift matching products but never exclude others.
5. Each remaining word matches on its own: full text (typed words match the start of a word, synonyms whole words), or
   trigram similarity for misspelt titles. Results matching the most words win, so one odd word never empties the page.
- **Word list**: `priv/search_words.txt` (about 1,900 terms) fills `search_synonyms(term, canonical)`, which the server
  reads and admins edit (`/admin/search-synonyms`, permission `config.write`).
- The community feed's `q` and the shops list's `q` read words the same way, but need every word.
- `catalog_items.search`, `shops.search` and `posts.search` are weighted `simple` tsvectors over `sb_norm` text.
- Only active shops, items and posts appear.

### 7.3 Performance rules (apply to the whole backend, not just search)
- **Geo first, then text.** Every nearby query filters with `ST_DWithin(geo, point, radius)` on a GiST-indexed
  geography column, so the planner can use the spatial index. Sort by distance with KNN `geo <-> point` where possible.
  Never compute ST_Distance over the whole table.
- **Indexes required:**
  - GiST on every `geo`
  - GIN on every `search` tsvector
  - GIN trigram (`gin_trgm_ops`) on catalog_items.title_norm and shops.name_norm
  - btree on every foreign key and on the (status, …) / (shop_id, status) / (user_id, inserted_at) combinations the queries use
  - partial indexes where a status dominates (e.g. `WHERE status = 'active'`)
- **Shop-first join** for item search: find shops within the radius first (small set, GiST), then search items
  `WHERE shop_id = ANY(...)`, using the btree on shop_id plus the GIN on search.
- **No N+1:** results are assembled with joins or one preload per type.
- **Proof, in tests:**
  - a test helper runs `EXPLAIN (FORMAT JSON)` on the hot queries (feed, nearby shops, search, volunteers for SOS,
    alerts list, orders inbox, leaderboard) against seeded data with `enable_seqscan = off` comparisons, and asserts the plan uses the
    intended index (no Seq Scan on posts/catalog_items/shops/places/sos_alerts)
  - a benchmark seed task (`mix sos.bench_seed`: 50k users, 100k places, 5k shops, 200k items, 200k posts around a few
    cities) and `mix sos.bench` printing p50/p95 for each hot query
  - targets on a 2 vCPU box: search p95 < 80 ms; feed p95 < 100 ms; SOS volunteer lookup p95 < 30 ms.
- **Caching:** public GETs that are the same for everyone (config, categories, news lists, shop page) have ETags and
  short Cache-Control. Search results are not cached server-side (personal location) and rely on the indexes.

### 7.4 App UX
- A search icon on the Community top bar and on the Shops tab opens a full-screen search with typeahead.
- Results are grouped as **Products** (photo, price/MRP, unit, shop name, distance, "Delivers to you"/"Pickup", Add-to-cart
  straight into that shop's cart), **Shops** and **Posts**, with filters: open now, delivers to me, in stock, category.
- An empty result offers "Ask neighbours: Looking for <q>" (disabled until the `request` post kind is enabled).
- Recent searches are stored locally only.

## 8. Raise SOS for someone (trusted contacts, v3.0)

Use case: a son in another city sees on CCTV that his mother has fallen. He raises an SOS **for her**: her other
contacts and the volunteers near her home are alerted exactly as if she had pressed SOS herself.

### 8.1 Permission (the protected person decides)
- `emergency_contacts.can_raise_sos` (bool, default false). Only the **protected person** (`user_id`) can set it, and only
  for contacts that are on the app and `accepted`. `PATCH /me/contacts/{id}` `{can_raise_sos, share_last_location}`.
- `emergency_contacts.share_last_location` (bool, default false): lets that trusted contact see the protected person's
  **last known location** while raising an SOS for them. Asked in the same dialog as can_raise_sos, pre-ticked.
- The contact is notified when the permission is granted or removed ("Mom made you a trusted contact"). Every change is audit-logged.
- `GET /me/trusted-by`: the people who let **me** raise SOS for them `[{user: UserCard, contact_id, home_place_name?,
  has_last_location, last_location_age_s?}]`. This is the list the "Raise SOS for…" screen shows.

### 8.2 Last known location (no new permissions)
- `users.last_location` (geography), `last_location_at`, `last_location_accuracy_m`.
- `PUT /me/last-location` `{lat, lng, accuracy_m}`: the app sends it **only while it is open** (foreground location, which
  is already permitted), at most once per 10 min, and only if the user has at least one contact with `share_last_location`.
- It is never shown anywhere else. It is purged after 7 days without an update, and on account deletion.

### 8.3 Raising it
`POST /sos-events` with `for_user_id` (`Idempotency-Key` required):
```
{ for_user_id, location_source: "home_place"|"last_known"|"map_pick",
  place_id?,        # one of the protected person's volunteer/home places (home_place)
  lat?, lng?,       # map_pick only
  threat, note (≤500, e.g. "Seen on CCTV: fell in the kitchen, not getting up"),
  notify_nearby_now: true (default) }
```
- Allowed only if the caller is an `accepted` contact of `for_user_id` with `can_raise_sos = true`. Otherwise **404**
  (don't reveal the relationship). `last_known` needs `share_last_location` and a location < 24 h old (422
  `last_location_unavailable` otherwise).
- The event is created with `user_id = for_user_id` (the person in danger), `raised_by_id = caller`,
  `location_source`, `note`, and `countdown_s = 0` (the raiser already decided). Status `active` immediately.
- Fan-out:
  - all the person's other contacts (status pending|accepted) are alerted at once
  - if `notify_nearby_now`, volunteers near the location are alerted at once (level 2); otherwise the normal escalation timer applies
  - wider-radius escalation as usual
  - alert texts say it was raised remotely: "SOS for Kamla D., raised by her son (Rohit D.): Seen on CCTV: fell in the kitchen…
    She may not be able to answer."
- The person's own phone gets a high-priority push: "Rohit raised an SOS for you. Tap I'm OK if you're fine." Opening it shows
  **I'm OK** (cancels the SOS with reason `owner_ok`, and everyone is told) or **I need help** (switches to her normal SOS screen,
  where she can start her own audio/video and live location).
- Rate limits: 3 remote SOS per raiser per protected person per 24 h; 10 per raiser per day. One open SOS per person:
  if one is already open, return it (200) instead of creating another.

### 8.4 What the raiser can do (remote coordinator)
- Sees the event like the owner: status timeline, informed/accepted counts, responders (UserCard, status, distance,
  ETA, live location while en route), the note, and the location used.
- Can **call responders in-app** (P2P calls between the raiser and accepted responders of that event are allowed), escalate now,
  add notes (`PATCH /sos-events/{id}` `{note}`, appended with author and time), and **resolve** (`{outcome:
  "helped"|"hospital"|"false_alarm"|"other", text?}`) or **cancel**.
- Can't publish audio/video on the person's behalf, and can't start the person's microphone or camera remotely. This is deliberate,
  for privacy. If the person taps "I need help", her own broadcast starts as in a normal SOS.
- After resolution, either the raiser or the person can rate the responders (§2.6 feedback).

### 8.5 Data and views
- `sos_events.raised_by_id` (→ users, nullable), `location_source` (`device|home_place|last_known|map_pick`),
  `notes` (jsonb list `[{by, text, at}]`), `outcome`.
- Event JSON adds `raised_by: UserCard|null`, `location_source`, `notes`, `outcome`. Responders and volunteers see the
  raised-by first name plus the relationship label the person gave the raiser (e.g. "son").
- Admin SOS list and detail show "Raised by" and the location source, and can filter on remote SOS.
- Audit log: `sos.raised_for`, `contact.trust_granted`, `contact.trust_revoked`, `sos.owner_ok`.
- Tests: permission matrix (not a contact, pending contact, no can_raise_sos → 404); last_known rules; fan-out
  with `notify_nearby_now` both ways; the owner's "I'm OK" cancels and notifies everyone; rate limits; one open SOS per person;
  the raiser can call responders but not unrelated users; no phone leaks (§6 sweep includes these responses).

### 8.6 App UX
- **Contacts → a contact → "Allow to raise SOS for me"** switch, with an explanation and the "also share my last known location"
  checkbox.
- **SOS tab**, below the main button: "Raise SOS for someone". It lists `/me/trusted-by` people as large cards (photo, name,
  home place, "last seen 12 min ago").
- Flow:
  1. pick the person
  2. pick the location: their home (default if they have one), last known, or a point on the map
  3. pick the threat
  4. type the note (voice typing via the keyboard)
  5. confirm with **slide to send** (prevents accidental taps)
- Then a **coordinator screen**: map with the location and responders, counts, a timeline, responders with Call buttons, Add note,
  Escalate, and Resolve/Cancel.
- **On the person's phone**: a full-screen "Rohit raised an SOS for you" with big **I'm OK** and **I need help** buttons.

## 9. Neighbourhood posts, check-in and safe trip (v3.0, simplified on 2026-12-21)

**Decision (2026-12-21).**
- Jobs, help, buying/selling, shop offers and "looking for" are **community post categories**, not separate products.
- They share one feed, one search, one composer and one moderation queue. A post is just its text, photos and details:
  people contact the author directly (no "I'm interested" step; removed 2026-12-21).
- From Care, only **daily check-in** and **safe trip** are built, because they feed SOS directly.
- Not in v3.0:
  - seeker profiles, job applications and shortlisting, job alerts, the services directory, shop quotes
  - blood donor registry: a blood request is a `help` post with `category: blood`
  - drills
  - separate Jobs/Care/Market tabs or screens

Chat is **not** built into SOS Bharat. A post's author is reached with what the post gives: Call/WhatsApp when they
ticked "Show my number" (§9.2), a number written in the text (the app makes Indian mobile numbers tappable), the
shop's WhatsApp, or **"Chat on BizChat"** (a deep link to our separate BizChat app, when installed).

### 9.1 Post categories
- Enabled by default: `features.post_kinds = [post, job, help, classified, offer, request]` (`post` is the plain kind).
  `alert`, `issue` and `event` (Civic, v3.4) stay off.
- Each kind has a small `details` jsonb, validated per kind. Everything is optional except where marked.
  - The exact fields and rules per kind are in §3a ("Per kind"); that list is the one the server validates.
  - Job and help `category` keys come from `GET /posts/categories?kind=job|help` (`{key, names{en,hi,gu}, active}`;
    edited in admin, §9.7). Expiry: job and classified 30 d, request 7 d, help 1 d for high/critical else 3 d,
    offer at `valid_until`.
- Feed and search:
  - `GET /posts/feed` takes `kinds` and `category`; `category` matches a shop's business category or a job/help
    post's own `details.category`. `/search/nearby` takes `kind` and `category`. The cell, kind and created_at indexes are already in place (§3a, §7.3).
  - Expired posts drop out of the feed and search; an Oban job sets `status=expired`.
- Safety:
  - **job** posts with banned phrases (asking applicants for fees, "registration charges", …, in en/hi/gu; the list is editable
    in admin) are set to `pending_review` and shown only to the author until an admin approves them
  - three reports with reason `scam` auto-hide a post pending review
  - minors (age_group under 18) don't see `job` posts.

### 9.2 Contacting the author
- No "I'm interested → accept" step (decided 2026-12-21). People connect using the post's details.
- When posting (or editing), the author can tick **Show my number on this post** (`show_phone: true`, default false). Then
  the post carries `contact_phone` (the author's verified number) and the app shows **Call** and **WhatsApp** buttons.
  Otherwise `contact_phone` is null and readers see only what the author wrote (text, photos).
- Not available under 18 (`422` on `show_phone`).
- `POST /posts/{id}/close` (author) marks it done (filled, sold, found): status `closed`, it leaves the feed.

### 9.3 Neighbourhood home
- `GET /me/neighbourhood?lat&lng` (else the home cell):
  `{cell, cells, stats:{volunteers_active_7d, shops, posts_7d}, sections:{help:[…3], job:[…3], offer:[…3],
  classified:[…3], request:[…3], shops_new:[…3]}}`. Sections are the enabled typed kinds only (no `job` for minors): the
  latest 3 active, unexpired posts from the last 30 days in the 9 cells, plus the 3 newest shops. Indexed queries only.
- **No daily digest push in v3.0** (decided 2026-12-21: no budget for routine pushes to everyone). The home screen is the
  digest. Revisit with a central per-user cap if it's ever added.
- Verified neighbour vouches stay as in §6.4.

### 9.4 Daily check-in (often set up by a son or daughter for an elderly parent)
- **Schedule**: `GET/PUT /me/checkin {enabled, window_start: "07:00", deadline: "10:00", days: [mon..sun] (default all),
  notify_contact_ids: [emergency_contact ids, ≥1], share_last_location: bool}`, in local time (IST).
  - `deadline` must be 30 min–12 h after `window_start`.
  - `notify_contact_ids` must be the person's own accepted emergency contacts.
- **Setup**:
  - In onboarding, after emergency contacts, the app asks "Setting this up for a parent or elder?", then shows the
    window picker and who to alert. It's also under Profile → Daily check-in.
  - Setting it up on the elder's own phone is the normal case.
- **Remote suggestion** (family in another city):
  - A contact with `can_raise_sos` (§8) sends `POST /contacts/{user_id}/checkin-suggestion {window_start, deadline, days}`.
  - The person gets a push and a card: "Rohit suggests a daily check-in, 7:00–10:00". **Accept** applies the schedule, with
    Rohit added to the notify list; **Decline** dismisses it.
  - Max 1 pending suggestion per pair; 1 per week.
  - Nobody can enable or change someone else's check-in without their tap.
- **I'm OK**: `POST /me/checkin/ok` comes from a big button on the home screen, the reminder notification's action, or any app open
  during the window (opening the app is not enough: it must be the tap, so a pocket-open doesn't count).
- **Reminders are local, not pushes** (no server cost, no new permission): the person's app schedules them itself from
  `GET /me/checkin` with `flutter_local_notifications` (inexact schedule, so no exact-alarm permission; boot rescheduling uses
  `RECEIVE_BOOT_COMPLETED`, already in v2's set; the app also reschedules on every open and after any schedule change):
  1. at `window_start`, "Tap I'm OK" with an "I'm OK" action
  2. 30 min before `deadline`, a second one, if today isn't OK yet (cancelled when the OK is sent)
- **Server, only when it matters** (Oban, every 5 min):
  1. at `deadline` with no OK, mark the day missed and push one alert to `notify_contact_ids`: "<name> hasn't checked in
     today", the last location if `share_last_location` (§8), and one-tap **Call** and **Raise SOS for them** (§8). Push only
     until DLT SMS templates are registered.
  2. a late OK after the alert sends "<name> checked in at 10:42" to the same contacts
- **Status**:
  - `GET /me/checkins?from&to` is the person's history.
  - Contacts on the notify list see today's status (`ok at 08:12` / `pending` / `missed`) on the person's card in `/me/trusted-by`.
- **Pausing**: `PUT /me/checkin {paused_until}` (e.g. travelling) stops reminders and alerts; contacts see "paused" on the card.

### 9.5 Safe trip ("walk me home")
- `POST /trips {destination:{lat,lng,label}, expected_arrival_at, share_with:[contact_ids], lat?, lng?}`. One active trip per user; arrival within 24 h.
- The app sends `PUT /trips/{id}/location {lat,lng}` (about every 20 s) **while the trip screen is open**. No new
  permissions; the screen keeps itself awake. Each update reaches the shared contacts as `trip_update` on their own
  `user:<id>` channel. `GET /trips/current`, `GET /trips/{id}` (owner; shared contacts only while active).
- `GET /trips/shared` → `{data:[trip]}`: open trips shared with me, latest first (each with `user`, the traveller). The home
  shows them, so a contact can follow without the push.
- `POST /trips/{id}/ok {extend_min?}` answers "Are you OK?" and can push the expected arrival later (1–120 min). It also clears
  the alert, so the contacts are told again if the traveller goes quiet later.
- The shared contacts get a push "Priya started a trip home". They see a live view (map, ETA, last update), and only while the trip is active.
- `POST /trips/{id}/arrived` and `/cancel` notify the contacts. `POST /trips/{id}/sos` turns the trip into an SOS with the
  trip's contacts and the live location (countdown 0).
- Oban: when `expected_arrival_at + 10 min` passes without arrival, or there's been no location for 10 min, the contacts get "Check on <name>"
  with the last location and one-tap **Call** and **Raise SOS for them**. The traveller is asked "Are you OK?" first, with a 2 min grace.
- `account_update` `{}` on `user:<id>`: my posting was paused or allowed again, or my moderator grant changed; read `GET /me` and `GET /mod/me` again
- `care_update` `{}` on `user:<id>`: my contact request was answered, someone changed what I may do for them or removed me, a suggestion arrived, or someone who notifies me checked in, missed it or changed
  their schedule, a trip shared with me started, was late, answered or ended, or my own trip asks "Are you OK?"; the app reloads.
- Trips and their locations are deleted 7 days after ending, except when the trip became an SOS.

### 9.6 App UX
- **Home (SOS tab)**, top to bottom:
  - SOS button
  - check-in card ("I'm OK" button, or "Set up daily check-in")
  - "Start safe trip"
  - emergency numbers
  - "My family": the people who trust me, with today's check-in and Call (hidden when nobody does)
  - emergency contacts
  - "Near you today" strip: hidden since 2026-12-22 for privacy (app: `showNearYou`)
- **Community**:
  - one feed; icons at the top: new post (+), search, filter (All · Events · Jobs · Help · Buy & sell · Offers · Looking for · Shops,
    and categories); an active filter shows as one chip that clears it
  - one composer with a category picker and a few extra fields per category
  - each post card shows Call / WhatsApp when the author chose "Show my number on this post"
- **Account → My posts**: my posts, with "Mark as done" (close).
- Every string in en/hi/gu.

### 9.7 Admin
- **Posts moderation**: `GET /admin/posts?status&kind&category&reported&user_id&q` shows every kind. The pending-review queue
  is `status=pending_review`; each post has `review_reason` (`banned_phrase: <phrase>` or `reports`). Approve/reject is
  `PATCH /admin/posts/{id} {status: active|hidden, reason?}`; the reason goes to the audit log.
- **Post categories** (`config.write`), job and help, names in en/hi/gu:
  - `GET /admin/post-categories?kind` → `{data:[{id, kind, key, names, position, active, posts_count}]}`
  - `POST /admin/post-categories {kind, key, names, position?, active?}`
  - `PATCH /admin/post-categories/{id} {names?, position?, active?}`: kind and key never change (posts store the key).
  - **Turning off** (`active:false`) is the normal way to retire one: it leaves the new-post picker, old posts keep their
    label (the public `GET /posts/categories` lists inactive ones with `active:false`) and expire as usual.
  - `DELETE /admin/post-categories/{id}?move_to=<key>`: if posts use it, `move_to` (another key of the same kind) is
    required and those posts move there first (`409 in_use` otherwise). Returns `{moved_posts}`.
  - `other` is the fallback: it can't be turned off or deleted (`422 fallback_category`).
- **Banned phrases** (`config.write`): `GET /admin/banned-phrases` → `{data:[{id, phrase, note, hits_30d, inserted_at}]}`
  (`hits_30d` = posts held for it), `POST {phrase, note?}`, `DELETE /{id}`. Matching ignores case and spacing.
- **Check-in and trip stats** (`care.read`): `GET /admin/care/stats?days=7..90` → `{checkins:{enabled_users, ok_rate_7d,
  missed_7d, alerts_7d, daily:[{date, ok, missed}]}, trips:{started_7d, arrived_7d, overdue_alerts_7d,
  converted_to_sos_7d, daily:[{date, started, overdue}]}}`. Aggregates only; trips cover 7 days (they're deleted after).
- **Investigate** (`care.investigate`): `POST /admin/care/investigate {user_id, reason}` (reason ≥ 10 chars, audit-logged as
  `care.investigated`) → `{user, checkins:[{date, status, at}] (30 days), trips:[…]}`.
- Seeded roles: moderator gets `care.read`; sos_operator gets `care.read` and `care.investigate`.
- No drills, vouch or blood donor screens in v3.0. Vouch counts can stay on the user detail page.

## 4. Testing contract
- Backend: each endpoint has controller tests (success, 401, 403, 422). SOS lifecycle tested with
  `Oban.Testing` (manual mode) and real PostGIS distances.
- App: repositories tested against fixtures that match these JSON shapes; `integration_test/` runs against
  a local backend with seeded data (`mix run priv/repo/seeds.exs`: test users `+919999900001..05`, review OTP `123456` in dev only).
