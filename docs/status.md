# v3 status and plan

One list of what exists, how it is tested, and what is left. Update it when a row changes.
Work goes top to bottom through "Next"; nothing outside this list unless it is added here first.

**Test levels**
- **Real**: the real app (or admin) in a browser against the real test server (`frontend-v3/e2e/run`,
  admin `E2E_TARGET=real`), several people at once where it matters.
- **Unit**: server tests (`bin/mix test`) and app widget tests on the built-in fake server only.
- **Phone**: checked on a real Android/iOS phone. Nothing is yet.

## Features

| Feature | Real | Unit | Notes / known gaps |
|---|---|---|---|
| Sign in (OTP), sign out | ✅ every real test signs in | ✅ | SMS gateway itself not tested (test server only logs SMS) |
| SOS: raise, countdown, contacts alerted, volunteers, accept, live video/audio, "I am safe", rating | ✅ `live.spec` | ✅ | Siren for helpers, no sound for the person in danger (`sos: :siren`/`:quiet`). Real Firebase alerts checked in the Android 16 emulator, app open and closed; iPhone not tried. On Android 16 a silenced phone stays silent while the app is closed. 45 s call timeout and a really failing camera not tested |
| Raise SOS for someone (trusted contact) | ✅ `live.spec` | ✅ | |
| Calls (audio, video, decline, hang up, two devices) | ✅ `live.spec` | ✅ | |
| Posts: photos, carousel, like, comment, reply, edit, report, delete | ✅ `posts.spec` | ✅ | |
| Post categories: help, job, buy & sell, looking for, shop offer, event | ✅ `posts.spec` | ✅ | |
| Contact button (Call / WhatsApp), mark as done, filters | ✅ `posts.spec` | ✅ | WhatsApp/phone apps themselves not opened in tests |
| YouTube posts | ✅ `posts.spec` | ✅ | Steps that look for a post in the feed failed now and then: posts left by earlier runs made it too long. Each run now removes them first (`e2e/clean.mjs`) |
| Shops: set up, catalog, photos, stock, product search, pause, show-only, close | ✅ `shops.spec` | ✅ | The app has no way to add a shop logo or cover (the server supports both), and a product takes one photo (server: 4). Drag to reorder, map pin, per-km and by-distance charges not tested real |
| Cart and orders: delivery, pickup, accept to delivered, decline, cancel, rating | ✅ `shops.spec` | ✅ | WhatsApp and UPI apps themselves not opened in tests |
| Daily check-in: suggest, turn on, I'm OK, change, pause, missed, late OK | ✅ `care.spec` | ✅ | Reminders are local notifications only (no new permission); they need a phone to test. The test makes a check-in "missed" at 00:30, so it fails between 00:00 and 00:30 IST |
| Safe trip: share, follow live, more time, "Are you OK?", late alert, arrive, end, Send SOS | ✅ `care.spec` | ✅ | Family finds open trips on the home (`GET /trips/shared`), without the push. Push itself and screen-on need a phone |
| Emergency contacts: by SOS ID or phone, accept, decline, trust, primary, remove | ✅ `account.spec` | ✅ | Someone who accepted has no way in the app to step back later (the server allows it). Sharing the invite and scanning a QR code need a phone |
| Profile, photo, language, SOS ID, volunteer places, nearby volunteers, delete and keep account, sign out | ✅ `account.spec` | ✅ | First sign-up of a new number (onboarding) not tested real |
| News: filters, categories, paging, languages, article, shared link | ✅ `news.spec` | ✅ | admin side ✅ real. The phone's share sheet and the live RSS import not tested real |
| Search (products, shops, posts), typeahead, recent | ✅ `search.spec` | ✅ `search_real_life_test.exs`: 286 real-life queries | Words come from `priv/search_words.txt` + Admin > Search synonyms. No log of searches that found nothing yet. English and Hinglish are strongest; Hindi and Gujarati words outside the list match only if they sound like the title |
| Community moderators (hold, mute, remove comment) | ✅ | ✅ | `moderation.spec.mjs`; not on the real server: automatic promotion, nominations, the daily limit |
| Alerts list, unread count | ✅ | ✅ | `alerts.spec.mjs` |
| Web app: install, offline start, updates, turn on alerts, alert shown and tapped | ✅ `pwa.spec` | | One real Firebase alert checked by hand in Chrome; the test imitates Firebase's message, the permission question and the tap. iPhone and Android phones not tried |
| Languages (English, Hindi, Gujarati) | ❌ | ✅ goldens | |

**Test that fails now and then:** "hot queries use their indexes" (`explain_test.exs`), at "neighbourhood shops": the
database sometimes picks `shops_active_geo_index` instead of `shops_cell_index`. Seen three times on 2026-12-22, each
time passing again alone. On such a small table either index is a fair choice; the query belongs to the hidden "Near you
today". Not fixed. An earlier single failure that day may be the same one (its name was not captured).

## Admin

| Area | Real | Notes |
|---|---|---|
| Login, TOTP | ✅ | |
| Live SOS, SOS history, responders → user, Back | ✅ | |
| Users block/unblock, phone reveal with reason | ✅ (block) | reveal audit not tested real |
| Posts hide/restore, review queue, categories | ✅ | |
| Shops hide/restore, orders | ✅ | |
| News, config, roles | ✅ | |
| Area admins / responders / observers scoped to an area | partly | roles ✅; area limits not tested real |
| Storage settings (local / S3), test connection, move media | ✅ | tested with MinIO, not yet with a real cloud bucket or CDN. SOS recording to S3 not tested real |

## Next (in order)

1. ~~Posts and photos real test~~ done 2026-12-22.
2. ~~Storage with MinIO~~ done 2026-12-22 (admin screen rebuilt: it did not work with the real server).
3. ~~Shops and orders real test~~ done 2026-12-22; owner screens added to the device sweep.
4. ~~Check-in and safe trip real test~~ done 2026-12-22; added to the device sweep.
5. ~~Contacts, profile, places, volunteering real test~~ done 2026-12-22; sheets and dialogs added to the device sweep.
6. ~~News, search, moderation, alerts real test~~ done 2026-12-22. News and search done 2026-12-22 (search rebuilt for how people
   really type), community moderators and alerts list too. ~~Neighbourhood home~~ hidden, see "Not doing".
7. ~~Server size test~~ done 2026-12-22, see [server-size.md](server-size.md) (`bin/sizetest`). The feed is 5 times
   faster as a result. Two production settings were fixed; `RATE_OTP_PER_IP` is to be decided before going live.
8. ~~OpenAPI file and contract tests~~ done 2026-12-22: `priv/openapi.json` has all endpoints; the server's tests, the
   app's models and both browser suites are checked against it (README, "The API contract"). Found and fixed: your own
   like on a comment was forgotten, news never named its source, helpers' photos were not shown.
9. ~~PWA~~ done 2026-12-22: install, opens without internet, updates itself, alerts with the app closed. Found and fixed
   on the way: a screen opened by an alert or link had no Back button (20 screens), and "Requests" opened the wrong tab.
10. **Release**: the Android app icon and notifications still show Flutter's logo; iPhone: `aps-environment` is still
   `development`, the Apple push key must be in Firebase, `sosalert.caf` must be heard on a real iPhone; the server sends new
   orders to an Android channel `orders` that the app doesn't make, so they arrive as ordinary notifications; `version.force_update` from the server is not used by the app yet; Android signing with the existing Play Store keystore (from
   `_private-backup-2026-12-21`), iOS build, real phones (push with app closed), store update.

## Outside the code

- DLT SMS templates (needed for OTP in production and SOS SMS to contacts without the app).
- Keep a second copy of the Play Store keystore off this computer.

## Not doing (decided)

No "I'm interested" flow, no OCR, no in-app chat (BizChat link), no new phone permissions, no
audio cues, no v2 data import, civic features wait for v3.4.

No neighbourhood section on the SOS tab ("Near you today" hidden 2026-12-22, privacy; code kept, `showNearYou` in
`near_you_strip.dart`; test it on the real server before showing it): neighbours are
involved only when there is an SOS; everything people want to share goes in Community. "Nearby volunteers" stays: a radar
and a count, no map, no names (it gives trust).
