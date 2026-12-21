# Moderators: geography, ranks and controls (v3)

Status: design for review, 2026-12-21. Extends [api.md](api.md) §2.12a (area-scoped admins) and
[product-plan.md](product-plan.md) Pillar 6 ("neighbourhood moderators").

Decisions taken (2026-12-21):

- **One system** for staff (admin-console accounts) and community moderators (app users). Same rights
  catalogue, same jurisdictions, same controls.
- **Simple geography from the profile**: area → city → state → national. **City and state are mandatory** on
  every user profile, and they are the range. The city is picked from the state's **districts** (official LGD list,
  ~790), so everyone in a district has the same spelling. No boundary data, no polygons.
- **Promotion**: the area rank is granted automatically at a points threshold. City and state ranks make a
  user *eligible* and an admin approves. National is always appointed by an admin.
- **Area rank rights**: review reports and remove comments. Higher ranks add more (below).

## 1. Jurisdictions

| Level | Range | Matches content when |
|---|---|---|
| `area` | The moderator's neighbourhood: home geohash-6 cell + 8 neighbours (`Neighbourhood`, ~3 km) | the post's `cell` is one of those cells |
| `city` | `{state, city}` (city = a district) | the post's `state` and `city` are equal |
| `state` | `{state}` | the post's `state` is equal |
| `national` | everything | always |

- **Profile**: `state` must be one of India's 36 states/UTs (the same list as the app's dropdown, kept on the
  server too). `city` must be one of that state's districts, stored in its official spelling. The districts come from
  the Local Government Directory (`priv/data/lgd_districts.csv`, compiled into `SosBharat.Geo.Districts`; update by
  replacing the file). `profile_complete` needs both, so users who lack them, or have a free-text v2 city that isn't a
  district ("Bangalore"), are sent back once to the profile step by the app's existing redirect.
- **Content** records its author's `state` and `city` when it is created (`posts.state`, `posts.city`). Comments and
  reports follow their post. Moving city later doesn't move old posts.
- **Picker**: `GET /places/districts?state=` lists a state's districts for the app's city field and the admin pickers.
- **Staff** use the same levels. The drawn areas of §2.12a (admin UI already built) stay as an optional extra
  for an `area` grant.

## 2. Moderator grants

One table for both kinds of holder:

```
moderator_grants(
  id, holder_type: admin|user, admin_id?, user_id?,
  level: area|city|state|national,
  state?, city?, area_cells text[]?, area_geom?, -- the jurisdiction (area: home neighbourhood cells, or drawn for staff)
  rights text[],                              -- copied from the level's template when granted
  removed_rights text[],                      -- "restrict": rights taken away from this holder
  source: points|appointed,
  status: active|suspended|revoked, suspended_until?, reason?,
  granted_by_admin_id?, inserted_at, updated_at)
```

- A holder can have several grants (e.g. a staff member for two districts). Effective rights in a place =
  union over the active grants whose shape contains it, minus `removed_rights`.
- **Staff**: their role still decides which console features they see. Grants add the geography, replacing
  §2.12a's `admin_areas` (an `area` grant with a drawn shape is exactly that). `admins.scope = global` keeps today's
  behaviour; `scoped` limits every admin query to the union of their grants through one `Moderation.Scope.apply/3`.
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

| Rank | Rights | Mute up to |
|---|---|---|
| area | reports.review, comments.remove | — |
| city | + posts.hold, users.mute | 24 h |
| state | + actions.reverse, moderators.flag | 7 days |
| national | all | 30 days |

Changing a template applies to new grants; an admin can re-apply it to existing grants of that rank in one action.

## 4. Promotion

Settings (`moderation.thresholds`, all editable):

| Rank | Points | Also needs |
|---|---|---|
| area | 500 | account ≥ 30 days, phone verified, a home place, not blocked or muted in the last 90 days |
| city | 3,000 | area rank held ≥ 60 days, reversal rate below the limit |
| state | 15,000 | city rank held ≥ 90 days, reversal rate below the limit |
| national | — | appointed only |

- A daily Oban job grants `area` automatically, with a push notification. For city and state it creates a
  `moderator_nominations` row (pending), and admins approve (picking the district/state, suggested from the user's
  profile) or decline.
- Points stay the existing `users.points` total. No new points pipeline.

## 5. Controls against misuse

Per holder, from the admin console (every change audit-logged, with a reason, and the holder is notified):

- **Suspend** all rights, until a date or indefinitely. **Revoke** a grant.
- **Restrict**: remove some rights (`removed_rights`), or narrow the jurisdiction.
- **Demote** ("dilute"): move a grant down a rank, which takes the lower template's rights.
- **Block promotion** for the holder.

Global settings (`moderation.*`):

- `moderation.enabled` (kill switch for all community moderation) and `moderation.auto_promote`.
- Daily action caps per rank (e.g. area: 30 removals/day).
- **Auto-suspend**: if more than X% of a moderator's last N actions are reversed by staff or a higher rank,
  their grants are suspended pending review.
- Optional negative point rule `moderator_misuse`.

Every moderator action is stored in `moderation_actions(id, grant_id, actor, action, target, reason, reversed_by?,
reversed_at?)`, which feeds undo, the reversal rate and the audit log (`actor {:user, id}` or `{:admin, id}`).

## 6. API (outline)

- App: `GET /mod/me` (grants, rights, caps left), `GET /mod/reports`, `POST /mod/reports/{id}/resolve`,
  `DELETE /mod/comments/{id}`, `POST /mod/posts/{id}/hold`, `POST /mod/users/{id}/mute`, `POST /mod/actions/{id}/reverse`.
  Every call checks right + jurisdiction + caps + `moderation.enabled`.
- Admin: `/admin/moderators` (list, filter by level/region/status/source; detail with actions),
  `POST /admin/moderators` (appoint), `PATCH /admin/moderators/{grant_id}` (suspend, restrict, demote, revoke),
  `/admin/moderator-nominations` (approve/decline), `GET /places/districts?state=` (picker). New permission: `moderators.manage`.

## 7. Phases (each shippable)

1. **Mandatory state and district**: state list and LGD districts on the server, `profile_complete` needs both,
   `posts.state/city` filled on create (and backfilled from authors), `GET /places/districts?state=`, and the app's
   city field becomes a district picker.
2. **Grants and scoped staff**: `moderator_grants`, `Moderation.Scope.apply` on admin queries and the SOS channel
   (completes §2.12a), city/state pickers on the Admins page.
3. **Community moderators**: ranks and settings, promotion job and nominations, controls, `moderation_actions`,
   and the admin Moderators and Nominations pages.
4. **App**: "Moderate" screen for holders (report queue, comment removal, rank and rights), promotion and suspension notices.

## 8. Open questions

1. Should moderators be visible to users (badge on their posts), or anonymous?
2. Should the city/state used for range be locked once a user holds a grant (so they can't "move" into another city)?
   Proposal: changing city/state suspends city/state grants until an admin re-approves.
