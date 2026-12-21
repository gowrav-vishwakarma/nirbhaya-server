# SOS Bharat: neighbourhood plan (after the v3.0 cutover)

Status: proposal for discussion, 2026-12-21. Builds on [architecture.md](architecture.md) and [api.md](api.md).

## Why

SOS only works if people **nearby have the app open and care**. A volunteer 300 m away who hasn't opened the
app in three months won't respond. So the app needs honest, useful reasons to open it every day, and those reasons
should themselves connect neighbours: knowing each other, trading with each other, finding work nearby,
helping in small ways. The emergency feature is the reason to install the app; the neighbourhood is the reason to keep it.

Design rules for everything below:
1. **Useful, not addictive.** No infinite-scroll tricks, no vanity streaks. One calm daily digest, not many pushes.
2. **Near first.** Everything has a location and is sorted by distance; the default radius is walking/auto distance (1–5 km).
3. **Safe and private by default.** People know each other by **SOS ID**, never by phone number, unless they choose
   to share it (api.md §6). Approximate locations in public, exact ones only to the person you deal with. Protect minors.
   Assume scammers will come.
4. **Helping is the status symbol.** Points, badges and certificates come from helping, responding, vouching and
   fixing local problems. They never come from posting more.
5. **Free and open source only** (see architecture.md). No paid APIs.

## Pillar 1: My neighbourhood ("Mohalla")

- **Neighbourhood = map cells, not text.** Every geo row gets a geohash cell computed by PostGIS
  (`ST_GeoHash(geo, 6)`, a cell of about 1.2 × 0.6 km; built in, no extension needed). Your home place gives your
  home cell. "My neighbourhood" is that cell plus its 8 neighbours, about 2–3 km across. It needs no admin setup and
  works in villages and cities alike. Exact "near me" queries still use `ST_DWithin`; cells are for grouping,
  digests, moderation areas and neighbourhood stats.
- **Neighbourhood home**: one screen showing today in your area:
  - alerts
  - help requests
  - new shops and offers
  - jobs
  - events
  - SOS readiness: "14 volunteers within 1 km".
- **Verified neighbour badge**, privacy-first (see api.md §6):
  - neighbours vouch for you by your **SOS ID** or by **scanning your QR code in person** (both phones within 200 m,
    which counts more), or you confirm your home location on 3 different days
  - only the badge and a count are shown, never who vouched; phone numbers are never involved
  - vouching is limited (10 per month) and can be audited.
- **Daily digest**: one optional push at a time you choose, such as "3 new things near you today". Silent when nothing is new.

## Pillar 2: Jobs and services near you (every kind of work, in your language)

*Answers "Where I live, can I find the nearest job?", whether that job is driver, nurse, accountant or software developer.*

Naming: the feature is simply **Jobs** in English, **नौकरी और काम** in Hindi and **નોકરી અને કામ** in Gujarati, with
the same pattern for later languages. It is not branded as "Kaam" alone, which reads as manual work only; the point is that a
local CA firm, a school, a clinic, an IT company and a household all hire here.

- **Job posts**, a post kind `job`:
  - title, category, type, pay, timings, openings, requirements, expiry 30 days
  - categories span every level:
    - *home and daily work*: domestic help, cook, driver, delivery, security, construction
    - *skilled trades*: electrician, plumber, tailor, beautician, mechanic
    - *shop and office*: shop assistant, receptionist, data entry, back office
    - *professional*: software/IT, accounting/finance, teaching/tutoring, healthcare/nursing, sales/marketing,
      design/media, legal, HR, engineering
  - type: full-time, part-time, daily wage, gig/freelance, internship, apprenticeship
  - work mode: on-site, hybrid, remote. Remote jobs are still listed by the employer's location, and the remote ones
    show for anyone in the same city.
  - pay as an amount per hour/day/month/year, a range, or "negotiable"; experience level (fresher → senior); education needed
  - location shown approximately until you apply.
- **Profiles that fit both a daily-wage worker and a professional** (optional):
  - skills (tags), experience in years, education, languages, availability, how far you'll travel, expected pay
  - optional extras for professionals: a short summary, a portfolio/LinkedIn/GitHub link, a resume PDF
    (uploaded privately; visible only to employers you apply to)
  - an "Open to work" switch, building on v2's `profession` and `availableForPaidProfessionalService`.
- **Vernacular first**:
  - every label, category and filter is in the user's language (en/hi/gu now, more later)
  - posts can be written in any language; voice typing uses the phone keyboard's built-in speech input (free, no permission)
  - categories are stored as keys and shown translated, so a Gujarati employer and a Hindi-speaking seeker see the same job in their own languages
  - optional machine translation of free text later, self-hosted (e.g. LibreTranslate) only if the server can afford it.
- **Search**:
  - "Jobs near me" sorted by distance, with filters for category, type, pay, work mode and experience
  - saved searches that alert you when a matching job appears nearby.
- **Apply** sends your profile card (SOS ID, first name, skills; no phone, per api.md §6) to the employer.
  Contact details are exchanged only after both accept.
- **Services directory**: "electrician / tutor / CA / physiotherapist near me". People and shops who offer services, with ratings from neighbours.
- **Anti-scam rules** (job fraud is common):
  - posts asking applicants for money are banned and auto-flagged
  - verified-employer badge (a shop on the platform, a verified neighbour, or a company domain email)
  - minors can't see jobs except safe categories (tutoring, internships)
  - an employer's first 3 posts are held for review; there is a report button on every job.

## Pillar 3: Local market search

*Answers "Can I find the nearest product, with a picture?"*

- **One search box for everything nearby**: "atta", "school shoes", "AC repair". Results come from shop catalog items
  (with photo, price and distance), business posts with photos, shops by category, and people in the skills directory.
  Sorted by distance, with "open now" and "delivers to me" filters.
  - Postgres full-text search plus `pg_trgm` for typos and Hinglish spellings, plus a small synonym list
    (atta = flour = आटा). Meilisearch (MIT, self-hosted) later if it outgrows Postgres.
- **"Ask the neighbourhood" request**: if nothing is found, post "Looking for: blue school shoes size 4".
  Nearby shops in that category get it, reply with a photo and price, and the buyer picks one. That turns
  missing stock into sales for local shops.
- **Offers and deals**: a shop can post a time-limited offer (`offer` kind, with an expiry). Shown in the digest.
- **Second-hand / lend-borrow** (`classified` kind): sell, give away, or lend (ladder, drill, wheelchair).
  Free giveaways are highlighted: neighbours helping neighbours.

## Pillar 4: Everyday care and help (non-emergency)

These reuse the SOS machinery (responders, locations, alerts) for everyday needs, so volunteers stay active.

- **Help requests** (`help` kind), each with a category and urgency:
  - blood needed (with a blood-donor registry: opt-in blood group, cooldown 90 days)
  - ride to the hospital
  - an elderly neighbour needs groceries or medicine picked up
  - a lost pet, or a lost and found item
  - "need someone to sit with my child for 1 hour"

  Nearby volunteers can respond ("I can help"), and the requester picks someone, as with SOS responders. Completing a request earns help points and a "thank you" on the helper's profile.
- **Daily check-in for elderly or lone residents**: the person taps "I'm OK" by a time they choose, and
  if they don't, their emergency contacts (then a chosen neighbour) get a gentle alert. This saves lives quietly
  and gives a daily, meaningful open. It is built on Oban jobs like SOS escalation.
- **Safe trip / walk me home**: share live location with chosen contacts until you arrive. If you stop
  for too long or don't arrive by the expected time, they are asked to check on you, and one tap turns it into an
  SOS. Uses the same live-location channel as SOS. Works within the current foreground-only permissions while the app
  is open; background needs the Android foreground-service permission later.
- **Community drills**: once a month the neighbourhood can run an opt-in SOS drill (clearly marked "DRILL").
  Volunteers practise responding, response times are measured, and the best-prepared neighbourhoods are celebrated.
  This keeps responders sharp and the app installed.

## Pillar 5: Local information and civic life

- **Neighbourhood alerts** (`alert` kind):
  - power cut, water supply, road blocked, scam call going around, suspicious activity
  - shown as "Unconfirmed" until 3 neighbours confirm, which cuts rumours
  - expire automatically (e.g. 6–24 h).
- **Civic issues** (`issue` kind): pothole, broken streetlight (the v2 example post!), garbage, water logging.
  Neighbours upvote ("affects me too"); status open → reported to authority → fixed (with an "after" photo);
  a monthly "issues fixed in your area" summary. Ambassadors can bundle issues for the ward office.
- **Events and meetups** (`event` kind): neighbourhood meetings, cleanliness drives, blood-donation camps,
  safety workshops, festival plans. RSVP, reminders, attendees count. This is the "meet and discuss" part of the
  community vision, and it builds the trust that makes SOS work.
- **Local news** keeps the existing news, plus a "Near you" tab fed by verified alerts, events and civic issues.

## Pillar 6: Trust, safety and moderation

- **Trust levels**: new → phone-verified → verified neighbour → trusted helper (after helping N times with good
  ratings) → ambassador. Higher levels get higher daily limits and their posts skip review.
- **Neighbourhood moderators**: ambassadors moderate their own area (hide pending admin review),
  with every action logged in the audit log.
- **Reports** on everything, with categories. Auto-hide after N reports from verified neighbours, pending review.
- **Minors**: under-13s see only safety features; 13–17 can't be contacted directly by adults they don't
  know and can't see jobs (except safe categories), classifieds or direct messages.
- **Privacy**: home places are never shown. Public items show approximate location (H3 cell centre) unless
  they are a shop or an event venue. You choose per post whether to show your name in your neighbourhood.
- **Rate limits and new-account friction** to stop spam waves.

## Pillar 7: Talking to each other (BizChat)

- No chat inside SOS Bharat. After mutual consent, people use in-app call, phone or WhatsApp, or
  **"Chat on BizChat"**, a deep link to our separate BizChat app, which we promote here.

## Engagement that serves the mission

| Habit | Why someone opens the app | Mission value |
|---|---|---|
| Morning digest | What's new near me: alerts, offers, jobs, events | keeps responders in the app |
| Daily check-in | "I'm OK" (elderly, lone residents) | safety net |
| Jobs and saved searches | new matching job nearby | livelihoods |
| Shop orders | buying from neighbours | local economy |
| Help requests | someone nearby needs a hand | everyday care, responder practice |
| Civic issues | is my pothole fixed? | civic trust |
| Events | upcoming meetup | people actually meet |

Points (from existing point_rules): helping, responding to SOS, completing help requests, verifying alerts,
civic issues fixed, events attended, vouching that turned out good. Not for posting or liking.
Neighbourhood leaderboard: "safest-prepared mohalla" (responders per km², drill response time),
not individual vanity.

## Technical shape (how it fits v3)

- **One typed post model.** `posts.kind` gains `job`, `help`, `classified`, `offer`, `alert`, `issue`, `event`,
  `request`. Common columns (author, geo, geohash cell, text, media, status, expiry) plus a `details` jsonb validated per kind
  by an Elixir schema module. A single feed, search and moderation pipeline serves every kind, and each kind adds
  its own actions (apply, respond, RSVP, confirm, upvote).
- **Geo**: PostGIS geography + a stored generated `cell` column (`ST_GeoHash(geo::geometry, 6)`), indexed with (cell, kind, inserted_at).
  "My neighbourhood" = `cell = ANY(<home cell + 8 neighbours>)`, with the neighbours computed in Elixir. Added in v3.0
  so v3.1 needs no data migration.
- **Search**: Postgres FTS (`simple` + custom Hindi/Gujarati dictionaries later) + `pg_trgm`, and a synonyms table
  editable in admin.
- **Jobs**: `job_applications` table and `seeker_profiles`, plus saved searches evaluated by an Oban job on new posts.
- **Care**: `checkins` (schedule, last_ok_at) and `trips` (destination, eta, status, live channel), driven by Oban jobs.
- **Notifications**: one digest job per user per day in their chosen window, plus a hard cap on pushes per day
  (except SOS, orders and check-in alerts).
- All of it is open source; nothing needs a new paid service.

## Phases (each one shippable)

| Phase | Contents | Why this order |
|---|---|---|
| **v3.0** (in progress) | SOS (including raising one for someone), contacts, volunteers, community posts, news, shops/catalog/delivery/orders, rewards, admin, **plus** (decided 2026-12-21, simplified): jobs, help requests, buy/sell/give/lend, shop offers and "looking for" as **community post categories** (people contact the author directly; optional "show my number" Call/WhatsApp); neighbourhood home (no daily digest push); nearby product search; **daily check-in** and **safe trip**. Contract: api.md §5–§9 | replace v2 in one cutover, with daily reasons to open the app from day one |
| **Later, if used** | job seeker profiles, applications and shortlisting, job alerts, services directory, shop quotes on requests, blood donor registry, drills | add only when the simple post categories show demand |
| **v3.4 Civic** | alerts with confirmation, civic issues, events/RSVP, trust levels, neighbourhood moderators | community self-governance |
| **Talk** | not built into SOS Bharat: "Chat on BizChat" deep link (our separate app) after mutual consent | one chat app to moderate, not two |

## How we'll know it works

- **Responder density**: active volunteers (opened in last 7 days) per km² in each neighbourhood.
- **SOS outcome**: median time to first accept; % of SOS with an accept within 3 minutes.
- **Weekly active neighbours** per neighbourhood, and the share who did something helpful this month.
- **Jobs**: applications per job, hires reported. **Market**: orders per shop per week. **Care**: help requests completed,
  check-ins missed → resolved.
- **Trust**: reports per 1,000 posts, scam reports on jobs (should trend down).

## Open questions for the team

1. Default neighbourhood size: home geohash-6 cell + 8 neighbours (~2–3 km across), or bigger (geohash-5) in villages?
2. Who may post jobs: anyone verified, or only verified neighbours or shops at first?
3. Should the daily check-in be free for everyone and promoted to families of elderly users (likely the best growth channel)?
4. Ambassadors as neighbourhood moderators: what training and limits?
5. Languages beyond en/hi/gu for v3.1 (the news filter already lists bn, ta, te, mr, ml)?
