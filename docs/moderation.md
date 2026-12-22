# Moderators: ranges, ranks and controls (v3)

Status: design for review, 2026-12-21. Extends [api.md](api.md) §2.12a (area-scoped admins) and
[product-plan.md](product-plan.md) Pillar 6 ("neighbourhood moderators").

Decisions taken (2026-12-21):

- **One system** for staff (admin accounts) and community moderators (app users). Same rights
  catalogue, same ranges, same controls. **Where they work differs**:
  - **Staff** (any admin role, including SOS responders and patrol teams, who are always admin accounts and never
    community users) work in the **admin console**.
  - **Community moderators never use the admin console.** They get a full **Moderate** section in the app (§6)
    with every tool their rights allow.
  - Ambassadors and community leaders keep their badges. A badge is not a grant.
- **Ranges are plain ids, no geo search**: `district_code` (official LGD code) → `state` → national. Every range check is
  `x.district_code IN (...) OR x.state IN (...)` on an indexed column. No geohash cells, no radius, no polygons, no
  PostGIS in any moderation or scoping query.
- **City and state are mandatory** on every user profile. The city is picked from the state's **districts** (LGD,
  ~790), and the profile stores the district's `district_code`. That is the user's range.
- **Promotion**: the first (district) rank is granted automatically at a points threshold. Higher ranks make a user
  *eligible* and an admin approves. National is always appointed by an admin.
- **First-rank rights**: review reports and remove comments. Higher ranks add more (below).

## 1. Ranges

| Level | Range | Matches content when |
|---|---|---|
| `district` | `district_code` (state implied) | the row's `district_code` is equal |
| `state` | `state` | the row's `state` is equal (all its districts) |
| `national` | everything | always |

- **Profile**: `state` must be one of India's 36 states/UTs (the same list as the app's dropdown, kept on the
  server too). `city` must be one of that state's districts, stored in its official spelling, and `users.district_code`
  is set from it. The districts come from the Local Government Directory (`priv/data/lgd_districts.csv`, compiled into
  `SosBharat.Geo.Districts`; update by replacing the file). `profile_complete` needs both, so users who lack them, or
  have a free-text v2 city that isn't a district ("Bangalore"), are sent back once to the profile step.
- **Content** records its author's `state`, `city` and `district_code` when it is created (`posts.*`). Comments and
  reports follow their post. Moving city later doesn't move old posts.
- **SOS events** record the owner's `state` and `district_code` on insert (DB trigger `sos_events_place`). The SOS
  itself still alerts by distance (helpers nearby); only *who may see it in the console* uses the district.
- **Users** are in range by their profile `district_code`/`state`. **Shops and orders** by the shop owner's.
- **Picker**: `GET /places/districts?state=` lists a state's districts (with LGD codes) for the app's city field and
  the admin pickers.

## 2. Moderator grants

One table for both kinds of holder:

```
moderator_grants(
  id, admin_id? | user_id?,                   -- exactly one
  level: district|state|national,
  state?, district_code?, label,              -- the range
  rights text[],                              -- copied from the rank template when granted
  removed_rights text[],                      -- "restrict": rights taken away from this holder
  source: points|appointed,
  status: active|suspended|revoked, suspended_until?, reason?,
  granted_by_admin_id?, inserted_at, updated_at)
```

- A holder can have several grants (e.g. a staff member for two districts). Effective rights for a row =
  union over the active grants whose range matches it, minus `removed_rights`.
- **Staff**: their role still decides which console features they see. Grants add the range.
  `admins.scope = global` sees everything; `area` limits every admin query, stats, broadcast audience and the
  `admin:sos` channel to the union of their grants through `SosBharat.Moderation.Scope` (built, phase 2).
- **Community**: rights come only from grants. Nothing changes for users without one.

## 3. Rights and ranks

Rights catalogue (community and staff):

| Right | Meaning |
|---|---|
| `reports.review` | See reports in the jurisdiction; dismiss them or send them up for review |
| `comments.remove` | Remove a comment (reversible by a higher rank or staff) |
| `posts.hold` | Hide a post pending review (status `pending_review`) |
| `users.mute` | Stop a user posting/commenting for up to *N* hours (N per rank) |
| `actions.reverse` | Undo actions of lower ranks in the jurisdiction |
| `moderators.flag` | Flag a lower-rank moderator for misuse (goes to admins) |

Default rank templates (editable in admin settings, `moderation.ranks`):

| Rank | Range | Rights | Mute up to |
|---|---|---|---|
| district 1 | own district | reports.review, comments.remove | — |
| district 2 | own district | + posts.hold, users.mute | 24 h |
| state | own state | + actions.reverse, moderators.flag | 7 days |
| national | everything | all | 30 days |

Ranks grow inside a district first (1 → 2), then widen the range (state, national).

Changing a template applies to new grants; an admin can re-apply it to existing grants of that rank in one action.

## 4. Promotion

Settings (`moderation.thresholds`, all editable):

| Rank | Points | Also needs |
|---|---|---|
| district 1 | 500 | account ≥ 30 days, phone verified, profile district set, not blocked or muted in the last 90 days |
| district 2 | 3,000 | district 1 held ≥ 60 days, reversal rate below the limit |
| state | 15,000 | district 2 held ≥ 90 days, reversal rate below the limit |
| national | — | appointed only |

- A daily Oban job grants `district 1` automatically (range = the user's profile district), with a push
  notification. For district 2 and state it creates a `moderator_nominations` row (pending), and admins approve or
  decline.
- Points stay the existing `users.points` total. No new points pipeline.

## 5. Controls against misuse

Per holder, from the admin console (every change audit-logged, with a reason, and the holder is notified):

- **Suspend** all rights, until a date or indefinitely. **Revoke** a grant.
- **Restrict**: remove some rights (`removed_rights`), or narrow the range (state → one district).
- **Demote** ("dilute"): move a grant down a rank, which takes the lower template's rights.
- **Block promotion** for the holder.

Global settings (`moderation.*`):

- `moderation.enabled` (kill switch for all community moderation) and `moderation.auto_promote`.
- Daily action caps per rank (e.g. district 1: 30 removals/day).
- **Auto-suspend**: if more than X% of a moderator's last N actions are reversed by staff or a higher rank,
  their grants are suspended pending review.
- Optional negative point rule `moderator_misuse`.

Every moderator action is stored in `moderation_actions(id, grant_id, actor, action, target, reason, reversed_by?,
reversed_at?)`, which feeds undo, the reversal rate and the audit log (`actor {:user, id}` or `{:admin, id}`).

## 6. API (outline)

- App (community moderators; the admin console is never used by them): a **Moderate** section in the app with
  a report queue for their range, post/comment actions in place (remove comment, hold post, mute user), their
  history with undo, rank, rights, caps left and suspension notices. Endpoints: `GET /mod/me` (grants, rights, caps left), `GET /mod/reports`, `POST /mod/reports/{id}/resolve`,
  `DELETE /mod/comments/{id}`, `POST /mod/posts/{id}/hold`, `POST /mod/users/{id}/mute`, `POST /mod/actions/{id}/reverse`.
  Every call checks right + range (`district_code`/`state` equality) + caps + `moderation.enabled`.
- Admin: `/admin/moderators` (list, filter by level/region/status/source; detail with actions),
  `POST /admin/moderators` (appoint), `PATCH /admin/moderators/{grant_id}` (suspend, restrict, demote, revoke),
  `/admin/moderator-nominations` (approve/decline), `GET /places/districts?state=` (picker). New permission: `moderators.manage`.

## 7. Phases (each shippable)

1. **Mandatory state and district**: state list and LGD districts on the server, `profile_complete` needs both,
   `posts.state/city` filled on create (and backfilled from authors), `GET /places/districts?state=`, and the app's
   city field becomes a district picker.
2. **Grants and scoped staff** (server built): `moderator_grants`, `district_code` on users/posts/sos_events,
   `Moderation.Scope` on admin queries, stats, broadcast and the SOS channel (replaces §2.12a's drawn areas),
   district/state pickers on the Admins page.
3. **Community moderators** (server built, api.md §2.12b): ranks and settings, promotion job and nominations,
   controls, `moderation_actions`, the `/mod/*` app API, and the admin Moderators and Nominations pages.
4. **App** (built 2026-12-22): Account → Moderate for grant holders (rank, area, today's cap, rights; report queue
   with dismiss / send to staff / hold / pause posting; my actions; lower ranks' actions with undo and flag), hold and
   pause from the post menu, comment removal, the suspended/revoked/switched-off notices, a "posting paused until"
   banner for muted users (`muted_until` on `/me`), and the moderator badge when `moderation.show_badge` is on.

## 8. Defaults taken while building phase 3

- Moderators must be adults (no under-18 age groups), active and phone-verified.
- One community grant per user. Ranks inside a district grow 1 → 2, then the range widens.
- A comment removed by a moderator becomes `hidden`; a held post becomes `pending_review` (the existing staff queue).
- Muting stops posting, commenting and liking; reading stays open. A moderator can't act on their own content, or
  against a moderator of the same or a higher rank.
- Changing the profile district/state suspends the grant (reason `moved`) until an admin unsuspends it.
- Moderators are anonymous by default; admins can show them with `moderation.show_badge` (decided, §9.1).

## 9. Decisions (were open questions)

1. **Visible or anonymous**: an admin setting, `moderation.show_badge` (default off = anonymous). On, a moderator whose
   grant is in force carries the `moderator` badge on their user card (posts, comments, profile). Moderator ids are
   cached for a minute, refreshed at once when an admin changes a grant.
2. **Moving district/state**: allowed, but it suspends the grant (reason `moved`) until an admin unsuspends it from the
   Moderators page (decided 2026-12-22; built in phase 3).
