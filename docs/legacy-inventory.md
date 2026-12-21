# SOS Bharat — legacy inventory (input for the v3 rewrite)

Sources read (nothing in them was modified):

- `backend/` — NestJS 10, sequelize-typescript, MySQL 8 (`dialect: mysql`, `timezone: +05:30`, `dateStrings: true`), socket.io, firebase-admin, AWS SDK v3 against DigitalOcean Spaces.
- `frontend-app-v2/` — Vue 3 + Quasar 2 + Pinia + Capacitor 8 (app id `com.xavoc.shoutout`, name "SOS Bharat"). This is the current app.
- Looked at only to fill gaps: `frontend-app/` (v1 app: still calls some endpoints v2 dropped) and `frontend-admin/` (admin panel built on qnatk).

Conventions in this file:
- "PK" means INT AUTO_INCREMENT primary key `id`. "ts" means `createdAt` and `updatedAt` DATETIME columns that Sequelize maintains.
- Coordinates are always GeoJSON order **[longitude, latitude]**, SRID 4326 where it is declared.
- **unclear** means the code does not settle the question.
- No secret values are copied here. Env vars are listed by name only.

---

## 1. Data model

There are 39 model files. 35 of them map to tables. `qentity-actions-actions.ts` is an action list, not a table. `QEntityActions`, `QRoles` and `QRolePermissions` duplicate the `Acl*` models (see §7).
Table names without an explicit `tableName` use Sequelize's default pluralisation. The raw SQL and migrations confirm `UserLocations` and `EmergencyContacts`. The other default names are inferred.
Schema creation is a mix of `scripts/sync-db.ts` (`sequelize.sync()`) and 27 incremental migrations, so the real DB may differ slightly from the models.

### 1.1 Users (`Users`)

| column | type | null / default | notes |
|---|---|---|---|
| id | INT PK | | |
| profileImage | VARCHAR(255) | null | relative S3 key; `toJSON()` resolves it to a CDN URL |
| phoneNumber | VARCHAR(15) | NOT NULL, **not unique** (unique commented out) | indexed. Stored as typed, usually 10 digits with no country code |
| userType | VARCHAR(255) | null | **age group**, e.g. `Below (13)`, `Girl (13-18)`, `Boy (13-18)`, `Girl/Woman (18-35)`, `Boy/Man (18-35)`, `Woman (35+)`, `Man (35+)`, `Senior Woman (60+)`, `Senior Man (60+)` |
| name | VARCHAR(100) | null | a non-empty name means the profile is complete (client rule) |
| email | VARCHAR(100) | null | |
| dob | DATEONLY | null | |
| city, state | VARCHAR(100) | null | |
| pincode | VARCHAR(6) | null | |
| lastLogin | DATETIME | null | |
| otp | VARCHAR(6) | null | current OTP, stored in plain text |
| otpCreatedAt, otpExpiresAt | DATETIME | null | **never written or checked** |
| deviceId | VARCHAR(255) | null, indexed | one logged-in user per device (see §4.1) |
| token | TEXT | null | last JWT issued. Stored but never checked |
| profession | VARCHAR(100) | null, indexed | keys: student, freelancer, onlineSeller, handicraftMaker, tailor, beautician, foodSeller, artsMediaDesigner, skilledTradesWorker, shopOwner, techITProfessional, healthcareMedicalWorker, socialWorker, privateSectorEmployee, governmentEmployee, businessOwner, housewife, retired, unemployed, other (the v1 app also had Doctor / Nurse / Mechanic values that the radar uses for icons) |
| status | ENUM('active','inactive','blocked','delete_requested') | NOT NULL, 'active' | `blocked` and `inactive` are **not enforced anywhere** |
| isVerified | BOOL | false | set true at login |
| roleType | ENUM('User','Volunteer','Ambassador','Adviser') | NOT NULL, 'User' | only the ambassador action sets it |
| canCreatePost | BOOL | true | returned to the client, not enforced |
| hasJoinedCommunity | BOOL | null | set by `community/apply` |
| availableForCommunity | BOOL | true, indexed | **volunteer opt-in**: only these users get nearby SOS alerts |
| availableForPaidProfessionalService | BOOL | false, indexed | stored only |
| startAudioVideoRecordOnSos | BOOL | false | stored only |
| streamAudioVideoOnSos | BOOL | true | stored only |
| broadcastAudioOnSos | BOOL | true | toggle in the v2 Account page. The server does not read it |
| fcmToken | TEXT | null | one FCM token per user (latest device) |
| isAmbassador | BOOL | false | |
| referralId | VARCHAR(255) | null, indexed, not unique | the user's own referral code = `(100000000 + id).toString(36)` |
| ambassadorReferralId | INT FK→Users.id | null | who referred them as an ambassador |
| instagramId, twitterId, facebookId, linkedinId, youtubeId, telegramId | VARCHAR(255) | null | ambassador social handles |
| ambassadorTimestamp | DATETIME | null | |
| dailyLikeLimit | INT | NOT NULL 100 | not enforced (§4.8) |
| dailyCommentLimit | INT | NOT NULL 100 | not enforced |
| dailyPostLimit | INT | NOT NULL 10 | not enforced |
| referUserId | INT FK→Users.id | null | who referred this user (associations `referrer`, `referredBy`, and `referrals` HasMany) |
| point | INT | 0 | running points total (§4.9) |
| businessName | VARCHAR(100) | null | |
| whatsappNumber | VARCHAR(15) | null | business WhatsApp |
| deviceName | VARCHAR(15) | null | unused |
| platform | JSON | null | `{platform:'android'|'ios'|'web', native, standalone, ios, android, userAgent}` from the client at OTP/login |
| defaultApp | ENUM('sos','news','community','astroai') | NOT NULL 'sos' | home tab after login |
| hasCatalog | BOOL | false | business catalog on/off |
| doesDelivery | BOOL | false | |
| deliveryText | VARCHAR(255) | null | |
| deliveryRange | INT | 1000 | metres. The catalog opens only for viewers within this range |
| businessCategory | VARCHAR(255) | null | value from `businessCategories.json` |
| IsCreatedByEmg | BOOL | false | placeholder user created when someone added them as an emergency contact |
| autoNotifyNearbyDefault | BOOL | true | client: escalate to nearby volunteers automatically after the delay |
| deletionReason | TEXT | null | |
| deletionRequestedAt, scheduledDeletionAt | DATETIME | null | |
| ts | | | |

Associations: HasMany EmergencyContact (userId), UserLocation, SosEvent (`sosEvents`), Suggestion, Feedback (`givenFeedbacks` by feedbackGiverId, `receivedFeedbacks` by feedbackReceiverId), UserInteraction, CatalogItem, User (`referrals`). HasOne CommunityApplications.

### 1.2 EmergencyContacts

| column | type | null / default |
|---|---|---|
| id | INT PK | |
| userId | INT FK→Users | NOT NULL, indexed (the person who may need help) |
| contactUserId | INT FK→Users | NOT NULL, indexed (the contact must be a Users row) |
| contactName | VARCHAR(100) | NOT NULL |
| contactPhone | VARCHAR(15) | NOT NULL |
| relationship | VARCHAR(50) | null |
| isAppUser | BOOL | false |
| priority | INT | null, indexed |
| consentGiven | BOOL | false (the contact approves it; **SOS notifications ignore it**) |
| status | ENUM('Active','Inactive') | 'Active' (unused) |
| is_primary | BOOL | NOT NULL false |
| ts | | |

### 1.3 UserLocations — volunteer and business places (SPATIAL)

| column | type | null / default |
|---|---|---|
| id | INT PK | |
| userId | INT FK→Users | indexed |
| name | VARCHAR(255) | e.g. "Home", "Office", "Volunteer location" |
| location | **GEOMETRY(POINT, 4326)** NOT NULL | index declared with `@Index` (plain index on the model; a SPATIAL index is **unclear**) |
| isBusinessLocation | BOOL | false. At most one `true` row per user |
| timestamp | DATETIME | NOW |
| ts | | |

Queried with `ST_Distance_Sphere(location, ST_GeomFromText('POINT(lng lat)')) <= metres`.

### 1.4 SosEvents (SPATIAL)

| column | type | null / default |
|---|---|---|
| id | INT PK (implicit) | |
| userId | INT FK→Users | person in danger |
| location | **GEOMETRY(POINT,4326)** NOT NULL, indexed | `[0,0]` until the first GPS fix |
| status | ENUM('created','active','cancelled','resolved') | 'active', indexed. `created` is never stored: create writes `active` |
| threat | VARCHAR(255) | null, indexed. v2 values: `medicalemergency`, `safetyconcerns`, `''` (countdown ran out) |
| resolvedAt | DATETIME | indexed, **never set** |
| contactsOnly | BOOL | false |
| escalationLevel | INT | 0. 0 = nobody notified, 1 = emergency contacts notified, 2 = nearby volunteers notified |
| informed | INT | 0. Number of people notified |
| accepted | INT | 0. Number of accepted notifications |
| uploadId | VARCHAR(255) | null, unused (old multipart recording) |
| presignedUrl | VARCHAR(255) | null, **never set**; echoed back to clients |
| ts | | |

Associations: BelongsTo User `user`, HasMany Notification `notifications` (eventId), HasMany Responder.

### 1.5 Notifications — SOS fan-out rows (SPATIAL)

| column | type | null / default |
|---|---|---|
| id | INT PK | |
| eventId | INT FK→SosEvents | indexed |
| recipientId | INT FK→Users | indexed |
| recipientType | ENUM('volunteer','emergency_contact') | NOT NULL |
| status | ENUM('sent','received','accepted','ignored','discarded') | 'sent', indexed. Only sent, accepted and discarded are used |
| feedbackAdded | BOOL | false |
| userLocationName | VARCHAR(255) | volunteer: the matched place name. Contact: the victim's name |
| userLocation | GEOMETRY(POINT) | null for contacts |
| distanceToEvent | FLOAT | metres (haversine in JS) |
| ts | | |

There is also a strange `BelongsTo(Feedback, foreignKey eventId, targetKey eventId, as 'feedback')`.

### 1.6 Responders — **unused**
id, eventId FK→SosEvents, userId FK→Users, status ENUM('en_route','arrived','completed') default 'en_route', acceptedAt DATETIME default NOW, arrivedAt, completedAt, ts. Nothing reads or writes it. v3 should use it, or something like it, for responder tracking.

### 1.7 Feedbacks — rating after an SOS

| column | type |
|---|---|
| id | INT PK |
| feedbackGiverId | INT FK→Users NOT NULL (the victim) |
| feedbackReceiverId | INT FK→Users NOT NULL (the volunteer or contact who accepted) |
| eventId | INT FK→SosEvents NOT NULL |
| feedbackText | TEXT null |
| rating | TINYINT NOT NULL, 0..5 (v2 defaults to 5) |
| responseTime | TIME null (unused) |
| status | ENUM('Pending','Reviewed','Resolved') NOT NULL 'Pending' (v2 sends 'Resolved') |
| ts | |

FKs are declared with CASCADE on delete and update.

### 1.8 CommunityApplications
id, userId FK NOT NULL, inspiration TEXT, contribution TEXT, skills TEXT, time VARCHAR, ts. Written by `POST community/apply`. v2 does not call it.

### 1.9 communityPosts (SPATIAL + FULLTEXT)

| column | type | null / default |
|---|---|---|
| id | INT PK | |
| userId | INT FK→Users | NOT NULL |
| userName | VARCHAR(255) | NOT NULL 'SOS Bharat Community'. Display name, or business name for business posts |
| title | VARCHAR(200) | NOT NULL ('' allowed) |
| description | TEXT | |
| mediaUrls | TEXT | JSON array of relative keys (max 4 images). Legacy rows may hold one plain URL string |
| Position | VARCHAR | unused |
| locations | TEXT | JSON array, unused |
| location | **GEOMETRY(POINT)** null | SPATIAL INDEX `spatial_location` (migration) |
| showLocation | BOOL | NOT NULL true. When false, `location` and `distance` are removed from responses |
| badge | VARCHAR | unused |
| tags | TEXT | JSON array, default '[]' |
| sharesCount | INT | NOT NULL 0 (never incremented) |
| priority | ENUM('low','medium','high') | NOT NULL 'low'. Feed weight; set by admin |
| sequence | INT | null, unused |
| videoUrl | VARCHAR | null. YouTube link |
| postType | ENUM('post','testimonial','other') | NOT NULL 'post'. Anything else is coerced to 'post' |
| likesCount, commentsCount | INT | 0. Denormalised counters |
| status | ENUM('active','inactive','deleted') | 'active' |
| isDeleted | BOOL | false |
| isBusinessPost | BOOL | false |
| deletedAt | DATETIME | null |
| whatsappNumber | VARCHAR | null. Kept only when isBusinessPost |
| businessCategory | VARCHAR | null. Kept only when isBusinessPost |
| created_at, updated_at | DATETIME | **snake_case column names** for this table only |

Indexes: FULLTEXT `post_search_idx(title, description, tags) WITH PARSER ngram`; `priority_idx(priority)`; `created_at_idx(created_at)`; `priority_time_status_idx(priority, created_at, status)`; `idx_posts_common_filters(status, isDeleted, createdAt, priority)` (that migration names `createdAt`, so it may have failed; **unclear**); `spatial_location(location)`.

### 1.10 post_likes
id PK, userId FK NOT NULL, postUserId FK→Users NOT NULL (post author, for activity notifications; indexed), postId FK NOT NULL, ts. **No unique (postId,userId)**: the service deletes any existing like and inserts a new one.

### 1.11 postComments
id PK, userId FK, postUserId FK (indexed), postId FK, content TEXT, likesCount INT 0, repliesCount INT 0, ts. HasMany CommentLike, CommentReply.

### 1.12 commentLikes / commentReplies
- `commentLikes`: id, userId FK, commentId FK→postComments, ts.
- `commentReplies`: id, userId FK, commentId FK, content VARCHAR(255), ts.

### 1.13 userInteractions — daily usage counters
id, userId FK NOT NULL, usedLikeCount INT 0, usedCommentCount INT 0, usedPostCount INT 0, date DATEONLY NOT NULL default NOW, ts. One row per (userId, date). Date is UTC (`toISOString().split('T')[0]`).

### 1.14 CatalogItems
id, userId FK NOT NULL (indexed), title VARCHAR NOT NULL, imageUrl VARCHAR NOT NULL (relative key), sequence INT NOT NULL 0 (indexed), ts.
The DTO also mentions name, description and price. These are not columns and are dropped.

### 1.15 UserOrders
id, userId FK NOT NULL (buyer), businessUserId FK NOT NULL (seller), `order` JSON NOT NULL, status ENUM('pending','userCanceled','businessCanceled','delivered') default 'pending', ts. Indexes: userId, businessUserId, status.
**`order` JSON shape** (v2): `[{ slideId: <catalogItem.id>, text: "<free text: quantity / notes>", title: "<item title>" }]`. There is no status-change endpoint. The order is also sent to the seller over WhatsApp from the client.

### 1.16 News

| column | type |
|---|---|
| id | INT PK |
| userId | INT FK NOT NULL (author; the RSS importer uses 1) |
| title | VARCHAR(200) NOT NULL |
| content | TEXT NOT NULL |
| mediaUrls | TEXT (JSON array of keys or absolute URLs) |
| locations | TEXT (JSON array, unused) |
| categories | TEXT (JSON array of strings, queried with `JSON_CONTAINS`) |
| tags | TEXT (JSON array) |
| likesCount, commentsCount, sharesCount | INT NOT NULL 0 (unused) |
| isEmergency | BOOL NOT NULL false |
| status | ENUM('active','archived','reported') NOT NULL 'active' |
| defaultLanguage | VARCHAR(5) NOT NULL 'en' |
| source | VARCHAR(500) null (original article URL) |
| isIndianNews | BOOL NOT NULL true |
| ts | |

HasMany NewsTranslation.

### 1.17 NewsTranslations
id, newsId FK NOT NULL, languageCode VARCHAR(5) NOT NULL (`en`, `hi`, `gu`, …), title VARCHAR(200) NOT NULL, content TEXT NOT NULL, ts. A default-language row is always created with the news item.

### 1.18 Incidents ("reels" / "shorts") (SPATIAL)
id, userId FK (indexed), title VARCHAR, description TEXT, videoUrl VARCHAR, location GEOMETRY(POINT,4326) NOT NULL (indexed), likes INT 0, shares INT 0, comments INT 0, createdAt (indexed), updatedAt, videoSource ENUM('normal','youtube') NOT NULL 'normal', status ENUM('Active','InActive') NOT NULL 'Active'. **v1 only; v2 has no reels.**

### 1.19 Likes / Comments / Shares (for Incidents)
- `Likes`: id, incidentId FK NOT NULL, userId FK NOT NULL, ts. **UNIQUE(incidentId, userId)**.
- `Comments`: id, incidentId FK, userId FK, comment_text TEXT NOT NULL, ts.
- `Shares`: id, incidentId FK, userId FK, ts.

### 1.20 Suggestions
id, userId FK NOT NULL, topic ENUM('app_feature','safety_tip','community_improvement','other') NOT NULL, content TEXT NOT NULL, ts. **At most 5 per user, ever.**

### 1.21 Gamification and analytics
- **eventLog**: id, userType VARCHAR null (unused), userId FK NOT NULL, eventType VARCHAR, description TEXT, tabName VARCHAR(100), ipAddress VARCHAR(45), location GEOMETRY(POINT) null, additionalData JSON null, count INT 0, point INT 0, date DATEONLY NOT NULL, ts. Logically one row per (date, eventType, userId), with `count` incremented. There is no unique index.
- **EventCount** (one row per day): id, registerUsers, appOpen, loginUsers, sosEvents, news, registerVolunteers, sosAccepted, sosMovement, becomeAmbassador, removeAmbassador, sosHelp (all INT 0), date DATEONLY NOT NULL, ts. A migration also adds referralGiver, referralAcceptor and referAmbassador, which are not in the model.
- **EventSummeries** (`EventSummery`): id, userId FK, totalPoints, dailyPoints, weeklyPoints, monthlyPoints, quarterlyPoints, halfYearlyPoints, yearlyPoints, day, week, month, year (INT 0), ts. A hook sets day/week/month/year. **Never written.**
- **PointsRulesEntities** (`PointsRulesEntity`): id, name, actionType VARCHAR (matches eventLog.eventType), points INT, conditions JSON, frequency VARCHAR ('ONCE','DAILY','WEEKLY','MONTHLY'; **ignored**), isActive BOOL (**ignored**). Admins edit it through qnatk. There is no seed, so the rule values exist only in the DB.
- **ReferralLog**: id, receiverId FK NOT NULL (new user), giverId FK NOT NULL (referrer), date DATEONLY NOT NULL, ts.

### 1.22 tempOTPS
id, mobile VARCHAR, otp VARCHAR, isSend BOOL, ts. Written only in manual-OTP mode (§4.1). Admins see it via qnatk.

### 1.23 system_configs
id, key VARCHAR UNIQUE NOT NULL (plus a second unique index), value TEXT, ts. Keys are listed in §4.15.

### 1.24 GovPincodeData
id INT UNSIGNED PK, circlename, regionname, divisionname, officename, pincode (indexed `gov_pincode_data_pincode`), officetype, delivery, district, statename, latitude, longitude (all VARCHAR(255); lat/long are strings), ts. India Post open data, used by `search/cities`.

### 1.25 Admins
id, password (bcrypt, 10 rounds) NOT NULL, firstName NOT NULL, lastName NOT NULL, phoneNumber VARCHAR(15) NOT NULL, role VARCHAR(40) (`SuperAdmin` skips ACL), roleId INT (→q_roles.id, no FK), email NOT NULL (not unique), status VARCHAR NOT NULL 'Active', ts.

### 1.26 Admin ACL (qnatk)
- `q_roles`: id, name, permissions JSON default `{menus:[], routes:[]}`. Shape: `{ menus: string[], routes: string[] }`. Routes are admin-UI route names; sub-routes look like `route:sub`.
- `q_entity_actions`: id, BaseModel, Action, appName (always `nirbhya`). No timestamps.
- `q_role_permissions`: id, entity_action_id FK→q_entity_actions, role_id FK→q_roles, status INT 0/1, from_ips VARCHAR. No timestamps.
- Duplicate models `QRolePermissions` point at a table named **`q_permissions`**, which nothing uses (§7).

---

## 2. HTTP API

Base: the Nest app at `PORT` (default 3000). There is no global prefix. CORS is open (`enableCors()`). JSON body limit is 1 MB. Swagger is at `/api-docs`.

Auth column:
- **U** = user JWT (`AuthGuard`: verifies the token with `JWT_SECRET`, checks `Users.findByPk(id)` exists, sets `req.user = {id, sub, phoneNumber}`).
- **A** = admin JWT (`AdminAuthGuard`: same secret, checks `Admins.findByPk(id)`).
- **P** = public (no guard).

Errors are Nest defaults: `{statusCode, message}`. `ValidationException` returns 400 `{errors: {field: [msg]}}`.

### 2.1 App (root controller)

| method | path | auth | request | response | what it does |
|---|---|---|---|---|---|
| GET | `/` | P | | `"Hello World!"` | health |
| GET | `/business-categories` | P | | `[{group, options:[{label,value}]}]` (11 groups, 65 options) | static JSON |
| GET | `/app-config` | P | `?deviceId=` | `{config:{IMAGE_CDN_URL, GOOGLE_MAPS_API_KEY, JITSI_MEET_URL, ASTRO_API_BASE_URL, CAPGO_BUNDLE_BASE_URL, ENABLE_ASTRO_APP, SHOW_INSTALL_PROMPT, STREAM_SAVE, SOS_CANCEL_SECONDS, SOS_VOLUNTEER_DELAY_SECONDS}, version:{skipUpdate, latestVersion, latestIosVersion, latestAndroidVersion, forceUpdate, minimumVersion, androidUpdateUrl, iosUpdateUrl}, serverTime}` | runtime config. `Cache-Control: public, max-age=60` |
| POST | `/check-version` | P | `{currentVersion, deviceId?}` | the `version` object above | legacy version check (v1) |

### 2.2 Auth (`/auth`)

| method | path | auth | request | response | what it does |
|---|---|---|---|---|---|
| POST | `/auth/sendOtp` | P | `{mobileNumber, platform?}` | `{otpSent:true}` | creates the user if new, sets the OTP, sends the SMS (§4.1) |
| POST | `/auth/login` | P | `{mobileNumber, otp, deviceId, platform?}` | user object + `token` (§4.1) | matches phone and OTP, issues a JWT |
| POST | `/auth/signup` | P | any | echoes the body | dead stub |
| POST | `/auth/checkLoggedIn` | U | | JWT payload | |
| POST | `/auth/update-fcm-token` | U | `{fcmToken}` | `{message}` | stores the FCM token |
| POST | `/auth/logout` | U | | `{message}` | nulls token, fcmToken and deviceId (the JWT stays valid) |
| POST | `/auth/validate-phone` | P | `{phoneNumber, createNew?, name?}` | `{isValid, IsCreated?}` | checks a phone exists. With `createNew`, creates a placeholder user (`IsCreatedByEmg=true`) so it can be an emergency contact. v1 only |
| GET | `/auth/shared-post` | P | `?postId&status` | `CommunityPost[]` (0..1) | public post view for share links |

### 2.3 User (`/user`)

| method | path | auth | request | response | what it does |
|---|---|---|---|---|---|
| POST | `/user/user-profile-update` | U | partial `{name, city, state, pincode, dob, userType, profession, availableForCommunity, availableForPaidProfessionalService, startAudioVideoRecordOnSos, streamAudioVideoOnSos, broadcastAudioOnSos, deviceId, defaultApp, referredBy (referral code), emergencyContacts[], locations[]}` | `{success, message, user}` (user without status or deletion fields) | updates the profile; processes the referral; upserts contacts and locations (§4.4, §4.5, §4.10) |
| GET | `/user/emergency-contacts` | U | | `[{id, is_primary, requesterName, requesterPhone, consentGiven}]` | people who added **me** as their contact |
| POST | `/user/emergency-contacts-add` | U | `{emergencyContacts:[{contactName, contactPhone, is_primary?}]}` | `{message}` | upserts by (userId, contactPhone). Fails with 400 `{errors:{<phone>:['Contact <phone> is not on the app']}}` when the phone is not a user. **Never deletes** contacts that are missing from the list |
| POST | `/user/approve-emergency-contact/:id` | U | | void | contact gives consent (`consentGiven=true`) |
| POST | `/user/remove-emergency-contact/:id` | U | | void | contact deletes a request made to them |
| GET | `/user/emergency-contacts-status` | U | | `[{contactPhone, consentGiven, isVerified, isCreatedByEmg}]` | my contacts' status |
| GET | `/user/validate-referral/:referralId` | P | | `{exists}` | |
| POST | `/user/media-broadcast-permission` | U | `{userId, <anyUserColumn>: value}` | Sequelize update result | **updates any column of any user** (§7). v2 uses it for `autoNotifyNearbyDefault` and `broadcastAudioOnSos` |
| POST | `/user/emergency-contact` | **P** | `{userId, contactPhone}` | `{success, message}` | deletes my contact by phone (no auth!) |
| POST | `/user/delete-account` | U | `{reason}` | `{success, message}` | soft deletion request (§4.13) |
| POST | `/user/cancel-deletion` | U | | `{success, message}` | |
| POST | `/user/add-business-information` | U | `{businessName, whatsappNumber, businessCategory, locationName, latitude, longitude}` | `{success, message, locationId}` | sets the business fields and upserts the single business UserLocation |
| DELETE | `/user/remove-business-information` | U | | `{success, message}` | nulls businessName and whatsappNumber, deletes the business location (businessCategory is kept) |

### 2.4 SOS (`/sos`)

| method | path | auth | request | response | what it does |
|---|---|---|---|---|---|
| POST | `/sos/sos-update` | U | `{status:'created'|'active'|'cancelled'|'resolved', contactsOnly?, threat?, location?:{latitude, longitude}, updateNearbyAlso?}` (v2 also sends `sosEventId`, which the server ignores) | `{sosEventId, informed, accepted, presignedUrl, locationSentToServer?, message?}` | the whole SOS state machine (§4.3) |
| GET | `/sos/get-presigned-url` | U | `?sosEventId&fileName&contentType` | `{presignedUrl}` | S3 PUT URL, key `sos/<YYYY-MM-DD>/<eventId>/<fileName>`, expires in 3600 s (no ACL). Not used by v2 |
| GET | `/sos/sos-events` | U | `?eventType(all|status)&timeRange(live|last3Hours|today|last2Days|last7Days|last30Days|custom)&latitude&longitude&radius(m)&startDate&endDate` | `[{id, location, status, threat, createdAt}]` max 1000 | map of SOS events near a point (v1 map page) |
| GET | `/sos/sos-accepted-users` | U | `?userId&eventId` | `SosEvent[]` (only `resolved` ones) with `notifications[status=accepted]{recipient{id, referralId, receivedFeedbacks[eventId]}}` | who accepted my SOS, for the rating screen |
| GET | `/sos/sos-history` | U | `?userId&eventId?` | `[{id, threat, status, createdAt, location}]` | SOS history (any userId is accepted) |
| POST | `/sos/feedback` | U | `{feedBackData:{feedbackGiverId, feedbackReceiverId, eventId, rating, feedbackText?, status?}}` | Feedback row | upsert by (giver, receiver, event). On create, sets `Notifications.feedbackAdded=true` for that recipient and event |
| GET | `/sos/feedback-list` | U | `?userId` | feedback given, plus sosEvent.user | (broken alias, §7) |
| GET | `/sos/trust-stats-count` | U | | `{totalVolunteers: count(Users), activeLocations: count(availableForCommunity), totalHelped:0, successRate:0, avgResponseTime:0, activeMember:0}` | dashboard stats (mostly zeros) |
| POST | `/sos/current-event-list` | U | `{data:{userId?, eventId?}}` | `[{id, status, createdAt}]` with status in (cancelled, resolved) | v1 polling for "has my event ended" |
| GET | `/sos/test-notification` | U | | FCM result | sends a test push to a hard-coded token |

### 2.5 Notifications (`/notifications`) — SOS alerts for responders

| method | path | auth | request | response | what it does |
|---|---|---|---|---|---|
| GET | `/notifications` | U | | up to 50 `Notification` rows with status sent or accepted, for **active** SOS events, grouped by eventId, newest first, each with `sosEvent{id, location, status, threat, contactsOnly, createdAt}` | responder inbox |
| GET | `/notifications/unread-count` | U | | number (distinct active events with a `sent` notification) | badge. v2 polls it every 45 s |
| POST | `/notifications/:id/accept` | U | | Notification | sent → accepted; `sosEvent.accepted += 1`; logs the `sosAccepted` event |
| POST | `/notifications/:id/discard` | U | | void | → discarded |
| POST | `/notifications/:id/broadcast` | U | | `{success, notifiedCount, message}` | **a contact escalates the SOS to nearby volunteers**. Only when the event is `contactsOnly` and has a non-[0,0] location. Sets `contactsOnly=false` and runs the nearby notifier. **Does not check that the caller is the notification's recipient** |

### 2.6 Community posts (`/posts`)

| method | path | auth | request | response | what it does |
|---|---|---|---|---|---|
| POST | `/posts/post-create` | **P** (trusts `userId` in the body) | multipart: `userId, userName, title, description, postType, status, location` (JSON `{type:'Point', coordinates:[lng,lat]}`), `showLocation` ('true'/'false'), `tags` (JSON), `isBusinessPost`, `whatsappNumber?`, `businessCategory?`, `videoUrl?`, files `media_0..3` | created post plus `hasCatalog`, `deliveryRange`, and `location:{x,y}` | create post (§4.7). Rejected with 403 for under-13 users |
| POST | `/posts/post-update` | **P** (trusts body `userId`) | same fields plus `postId`, `deletedImages` (JSON array of keys/URLs) | updated post | owner-only (matches postId and userId). Images: existing − deleted + new, **capped at 4** |
| GET | `/posts/community-posts` | U | `?userId&page=1&limit=5&latitude&longitude&status&prompt&isSearch&businessCategory` | post[] (§4.7) | ranked nearby feed or search |
| GET | `/posts/my-posts` | U | `?userId&status&page&limit` | `{posts, user:{id, name, email, businessName, hasCatalog, profileImage}}` | one user's profile posts. Location is hidden for other viewers when showLocation=false |
| POST | `/posts/delete-post` | **P** | `{postId, userId}` | update result | soft delete: `status='Inactive'`, `isDeleted=true`, `deletedAt` |
| POST | `/posts/:id/like` | U | `{userId, postId}` (userId only checked to be present) | `{message}` | like (re-like is idempotent); likesCount+1; usedLikeCount+1 |
| POST | `/posts/:id/unlike` | U | `{userId}` | `{message}` | |
| POST | `/posts/:postId/comments` | U | `{content}` | comment | commentsCount+1; usedCommentCount+1 |
| GET | `/posts/:postId/comments` | P | `?page=1&limit=10` | comments with `user{id,name}`, newest first | |
| POST | `/posts/delete-comment` | **P** | `{commentId, userId, postId}` | rows deleted | own comment only (by body userId) |
| POST | `/posts/comments/:commentId/like` | U | | `{message}` | error if already liked |
| DELETE | `/posts/comments/:commentId/like` | U | | `{message}` | |
| POST | `/posts/comments/:commentId/replies` | U | `{content}` | reply | repliesCount+1 |
| GET | `/posts/comments/:commentId/replies` | P | | replies with user | |
| GET | `/posts/user-interaction/:userId` | P | | `{dailyLikeLimit, dailyCommentLimit, dailyPostLimit, usedLikeCount, usedCommentCount, usedPostCount}` | today's usage (v1 used it to grey out buttons) |
| GET | `/posts/:postId/likes` | P | `?page&limit=5` | `{likes:[{…, user{id,name,email}}], total, page, pageSize, totalPages}` | |
| GET | `/posts/post-notifications` | U | `?page&limit` | `{posts:[{…post, notifications:[{id, postId, type:'like'|'comment', userId, userName, profileImage, content?, createdAt}]}]}` | activity on my posts |
| GET | `/posts/:postId/notifications` | P | `?page&limit&userId` | same | same thing, unauthenticated |

### 2.7 Community / business (`/community`)

| method | path | auth | request | response | what it does |
|---|---|---|---|---|---|
| POST | `/community/apply` | U | `{inspiration, contribution, skills, time}` | application | joins the community (`hasJoinedCommunity=true`) |
| GET | `/community/volunteers-nearby` | U | `?location=lat,lng&range=<m>` | `[{id, profession, location}]` (one entry **per UserLocation**) | radar: available volunteers within the range |
| GET | `/community/business-whatsapp/:postId` | U | | `{whatsappNumber}` (of the post author) | |
| GET | `/community/business-catalog` | U | | `{hasCatalog, whatsappNumber, doesDelivery, deliveryText, deliveryRange, catalogItems:[{id,title,imageUrl,sequence}]}` | my catalog |
| GET | `/community/business-catalog/:userId` | U | | same | someone's catalog |
| POST | `/community/business-catalog` | U | `{hasCatalog, doesDelivery, deliveryText, deliveryRange}` | `{message, data}` | catalog settings |
| POST | `/community/catalog-items` | U | multipart `image` + `{title, sequence}` | CatalogItem | key `catalog-items/<userId>/<ts>-<name>` |
| PUT | `/community/catalog-items/:id` | U | multipart, optional `image` | CatalogItem | owner-only. Replaces the image and deletes the old one |
| DELETE | `/community/catalog-items/:id` | U | | `{message}` | owner-only |
| PUT | `/community/catalog-items/:id/boxes` | U | `{boxes}` | `[]` | dead stub |
| POST | `/community/orders` | U | `{businessUserId, order:[{slideId, text, title}]}` | UserOrder | |
| GET | `/community/proxy-image/*` | P | | image bytes | proxies `S3_IMAGE_CDN/<path>` with `ACAO:*` (for canvas/CORS) |

### 2.8 News (`/news`)

| method | path | auth | request | response | what it does |
|---|---|---|---|---|---|
| GET | `/news/user-news` | P | `?page=1&pageSize=10&language&categories (repeatable)&newsType(indian|international|all)` | `{items: News[] + translations (only `language` when given), total}` | app list: status=active, newest first. Categories are OR-ed with `JSON_CONTAINS` |
| GET | `/news/news` | P | `?page&pageSize&language&categories` | `{items, total}` | admin list (uses `Op.overlap`, which does not work on MySQL) |
| POST | `/news/create-news` | U (any user!) | multipart: title, content, categories (JSON), defaultLanguage, isIndianNews, … plus files | News with translations | creates news and its default translation in one transaction |
| POST | `/news/upload-media` | P | files | `string[]` CDN URLs | upload to `uploads/news/` |
| PUT | `/news/update-news/:id` | **P** | multipart; `imageSource` sets mediaUrls | News with translations | |
| DELETE | `/news/:id` | **P** | | | deletes the news, its files and its translations |
| POST | `/news/translations` | **P** | `{newsId, languageCode, title, content}` | translation | |
| GET | `/news/translations/:newsId` | P | | translations | |
| PUT | `/news/translations/:id` | **P** | partial | update result | |
| DELETE | `/news/translations/:id` | **P** | | | |

### 2.9 Leaderboard (`/leaderboard`, all U)

| method | path | request | response |
|---|---|---|---|
| GET | `/leaderboard` | `?scope=location&coordinates=<lng>&coordinates=<lat>&radius=5000` or `?scope=administrative&region=city|state|country&city&state` | top 100 `[{id, name, score, isCurrentUser, scoreBreakdown{totalScore, referrals{count,score}, referralLocations{count,score}, volunteerLocations{count,score}, selfActivity{daysActive,score}, referralsActivity{totalDaysActive,score}}}]` (§4.9). Returns nothing when the params do not match either scope |
| GET | `/leaderboard/referral-info` | | `{users:{id,name,referralCount,referralLocationsCount}, referralId:<userId>, peopleEncouraged, locationsSecured}` |

### 2.10 Suggestions (`/suggestions`, all U)
- `GET /suggestions` returns my suggestions, newest first.
- `POST /suggestions {topic, content}` returns 400 when I already have 5.
- `PUT /suggestions/:id {topic?, content?}` updates my suggestion.

### 2.11 Incidents (`/incidents`, all U; v1 reels feature)

| method | path | request | what it does |
|---|---|---|---|
| POST | `/incidents/upload` | `{title, description, videoUrl, latitude, longitude, videoSource?}` | create incident at that point |
| POST | `/incidents/like-incident` | `{userId, incidentId, isLiked}` | like, or unlike when `isLiked=false` and a like exists |
| POST | `/incidents/add-comment` | `{incidentId, userId, comment_text}` | comment and comments+1 |
| GET | `/incidents/reels-comments` | `?incidentId&limit` | comments with user, oldest first |
| POST | `/incidents/log-share` | `{incidentId, userId}` | shares+1 |
| GET | `/incidents/check-like` | `?userId&incidentId` | boolean |
| GET | `/incidents/get-presigned-url` | `?fileName&contentType` | PUT URL, key `incidents/<date>/<fileName>`, `public-read`, 3600 s |
| GET | `/incidents/reels` | `?page&pageSize=10` | Active incidents with user{id,name}, newest first |
| POST | `/incidents/image-upload` | files | URLs |
| GET/DELETE | `/incidents/reel:id` | | route typo: literally `reel<id>` |
| POST/GET | `/incidents/shorts` | create / list paged | admin "shorts" CRUD |
| GET/PUT/DELETE | `/incidents/shorts/:id` | | |

### 2.12 Global / analytics (`/global`, all **P**)

| method | path | request | what it does |
|---|---|---|---|
| POST | `/global/event-count-update` | `{type, userId}` | logs an event (and **awards points**) for any user. v1 called it with `appOpen` on app start |
| POST | `/global` | | dead (returns undefined) |
| POST | `/global/contact-sos-events` | `{userId, limit=10, offset=0}` | SOS events where userId was notified as an emergency contact (v1 history) |
| POST | `/global/event-log-count` | `{limit, offset, startDate, endDate, eventType|'all', groupByDate}` | `[{eventType, date, totalCount}]`; defaults to today (admin dashboard) |

### 2.13 Search
`GET /search/cities?q=&state=` (P). LIKE search on district, statename or pincode. Returns up to 100 `[{id, district, pincode, statename}]`.

### 2.14 Admin auth
`POST /admin-auth/login {email, password}` (P) returns `{user:{…admin minus password, userType:'admin', username, token}, rolePermissions:{routes:string[]}}`.

### 2.15 qnatk generic CRUD / actions

qnatk is an in-repo generic framework (`src/qnatk`). It exposes every Sequelize model by name and runs hook classes found under `src/hooks/<Model>/<action>/<NNN>-<before|execute|after>-*.hook.ts`. The stage comes from the file or folder name, and hooks run in numeric order.

Two mounts share the same handler service:
- `/qnatk/...` with **U** (any logged-in app user!)
- `/admin/qnatk/...` with **A**. For non-`SuperAdmin` admins, `list-and-count` filters the returned `actions` by `q_role_permissions` (status=1, appName `nirbhya`). The other admin endpoints do **not** check the ACL.

| method | path | body | returns |
|---|---|---|---|
| POST | `:baseModel/list/:hookName?` | `QnatkListDTO` | rows |
| POST | `:baseModel/list-and-count/:hookName?` | `QnatkListDTO` | `{rows, count, actions}` |
| POST | `:baseModel/create` | fields | created row (hooks `before/execute/after:create:<Model>`) |
| POST | `:baseModel/create-with-files` | multipart | created row |
| POST | `:baseModel/actionExecute/:actionName/:skipModelLoad?` | `{…, primaryKey?/id}` (loads the record by `loadBy`, default id) | hook result |
| POST | `:baseModel/actionExecuteWithFiles/:actionName/:skipModelLoad?` | multipart | hook result |
| POST | `:baseModel/bulkActionExecute/:actionName` | `{action, records}` | |
| POST | `:baseModel/update/:primaryId/:primaryField?` | fields | hooks `…:edit:<Model>` |
| POST | `:baseModel/update-with-files/:primaryId/:primaryField?` | multipart | |
| GET | `:baseModel/delete/:primaryId/:primaryField?` | | hooks `…:delete:<Model>` |

`QnatkListDTO` = `{ modelOptions:{attributes?, include?:[{model:'<Name>', attributes?, where?, required?, as?}], where?, order?, limit?, offset?, sortBy?, sortByDescending?, scope?}, pagination:{page, rowsPerPage, sortBy, descending, rowsNumber}, customOptions? }`.
`attributes` accept `{fn, col|args, as}` and **`{literal:'<raw SQL>'}`**, so clients can send raw SQL.

**Actions declared** (`modal-actions/`). `hideInAcl` marks actions that are not ACL-controlled.

| model | actions |
|---|---|
| SosEvent | addNew, edit, delete, sosCreate |
| User | addNew, edit, delete, isAmbassador, profileChange (hideInAcl) |
| Admin | addNew, edit, changePassword |
| News | addNew, edit, delete, translation |
| UserLocation | addNew, edit |
| PointsRulesEntity | addNew, edit |
| CommunityPost | addNew, edit, delete |
| AclEntityActions | updateActions, togglePermission (both hideInAcl) |
| AclRoles | updatePermissions (hideInAcl), edit |
| TempOtps | addNew, edit |
| Suggestion | addNew, edit, delete |

**Hooks with business logic:**
- `Admin create/edit`: bcrypt-hash the `password` field.
- `CommunityPost create/edit`: upload files to `uploads/communityPost/`, merge them into mediaUrls, parse tags and location JSON, normalise postType, booleans and whatsapp digits. `delete`: removes comments, likes and media files.
- `News create`: categories JSON; `imageSourceUrl` XOR files; upload to `uploads/news/`; after create, add the default NewsTranslation. `edit`: same media handling.
- `SosEvent create/edit`: `{latitude, longitude}` → GeoJSON point.
- `User delete` (admin hard delete, in order): refuses user id **118** (test account); deletes the user's posts with their comments, likes and media; emergency contacts in both directions; the user's SOS events and their notifications; notifications received; suggestions; user locations; eventLog rows; post likes.
- `User isAmbassador` (execute): validates `{userId, isAmbassador, ambassadorReferralId?, referUserId?, instagram…telegram}`. Sets isAmbassador, the social ids, ambassadorReferralId, ambassadorTimestamp=now, and `roleType = Ambassador|User`. Then logs `referAmbassador` for referUserId and `becomeAmbassador` or `removeAmbassador` for the user.
- `User profileChange` (execute with files): uploads the profile image to `uploads/usersProfile/<userId>/<userId>_<referralId>.<ext>` and sets `profileImage`.
- `AclEntityActions updateActions`: syncs `q_entity_actions` from `ModelActions` (appName `nirbhya`), deleting stale entries and their permissions. `togglePermission {id, role_id, toChangeValue}` upserts the q_role_permissions status.
- `AclRoles updatePermissions {routeRoles[], route, selectedSubRoutes[]}`: rewrites `permissions.routes` for those roles.

**Who calls qnatk:** the v2 app **never** does. The v1 app used `qnatk/User/actionExecuteWithFiles/profileChange/true` (profile photo), `qnatk/User/ActionExecute/isAmbassador`, and `qnatk/NewsTranslation/create|update`. The admin panel uses `admin/qnatk/<Model>/list-and-count` grids for AclRoles, Admin, CommunityPost, EventCount, PointsRulesEntity, SosEvent, Suggestion, TempOtps, User, plus the ACL actions and `qnatk/AclRoles/create`, `qnatk/Admin/update`.

---

## 3. Real-time: socket.io and audio/video today

### 3.1 socket.io gateway (namespace `/sos`, CORS `*`, no auth)

| direction | event | payload | behaviour |
|---|---|---|---|
| client→server | `join_sos_room` | `{peerId, sosEventId, isSos}` | joins socket room `sosEventId`. An in-memory map keeps `{sos: peerId, volunteers: Set}`. Broadcasts `peers_in_room` to the room. If `isSos`, broadcasts `sos_audio_started(peerId)`; otherwise, when a peer id starting with `sos_` is present, sends `sos_audio_started(sosPeer)` to the joiner |
| client→server | `sos_audio_started` | `{sosEventId, peerId}` | rebroadcasts `sos_audio_started(peerId)` |
| client→server | `leave_sos_room` | `{peerId, sosEventId}` | removes the peer (deleting the room when it is empty), broadcasts `peers_in_room` |
| server→client | `peers_in_room` | `string[]` (sos peer first) | |
| server→client | `sos_audio_started` | `peerId` | |
| server→client | `webrtc_signal`, `audio_data` | `{sosEventId, signal}` / `{audioData}` | emitters exist in `SosService` but **nothing calls them** |

The room state is per process (no Redis adapter). This was built for a PeerJS-style mesh (peer ids `sos_…`). **No current client uses it**: the v1 app connects to `/sos` in `boot/socket.ts` but never emits these events, and v2 has no socket.io at all. There is no PeerJS dependency anywhere now. Treat it as dead.

### 3.2 Jitsi (what is actually used, v1 and v2)
- Server: a self-hosted Jitsi at `JITSI_MEET_URL` (default `https://meeting.sosbharat.com`, overridable via `system_configs app.JITSI_MEET_URL`). No JWT or room auth: **the room name is guessable**, `sosbharat_event_<sosEventId>`.
- Initiator (victim): joins with mic and camera **on**. Listener (contact or volunteer, from the Notifications page "Join call"): joins **muted with camera off** and can unmute to talk back.
- Settings: resolution 360p; `channelLastN=1` (each client receives only one video, the active speaker); prejoin, deep linking and the insecure-room warning are off. On web the toolbar shows only microphone, camera and hang-up.
- Native (Android/iOS): `capacitor-jitsi-meet` SDK, full-screen. PiP is disabled because the plugin kills the call when the screen locks with PiP on. CallKit is enabled on iOS so audio survives a locked screen. Chat, invite, recording, live-streaming, screenshare, lobby, reactions and similar features are disabled. If the SDK is missing (iOS SPM builds), the room opens in the system browser.
- Web/PWA: Jitsi IFrame API (`<base>/external_api.js`, preloaded during the SOS countdown) embedded in the page. If `cameraError`, `micError` or a `gum.*` error occurs, it falls back to opening the meeting URL in a new tab.
- Recording: there is **no** recording upload in v2. The S3 presigned-upload endpoint exists, and v1 read `presignedUrl` from `sos-update`, but the server never fills it, so recording to S3 was effectively dead. `STREAM_SAVE` is a config flag with no consumer.

---

## 4. Business rules

### 4.1 OTP login
1. `POST auth/sendOtp {mobileNumber}`. The client requires exactly 10 digits and acceptance of the terms. The server checks only that the number is non-empty.
2. OTP value, first match wins:
   - `mobileNumber == '0000111122'` gives fixed **`6786`** (store-review / test account; no SMS).
   - env `IS_MENUAL_OTP_SEND_ENABLED == 'true'` gives fixed **`6752`**.
   - env `SEND_SMS != 'true'` gives **`1234`**.
   - otherwise a random **4-digit** number (1000–9999).
3. Existing user: set `otp` and `platform`, log event `loginUsers`. New user: create `Users{phoneNumber, otp, platform}`, set `referralId = base36(100000000 + id)`, log event `registerUsers`.
4. Delivery:
   - Manual mode: insert into `tempOTPS` (isSend=false) and push an FCM notification to each user id in env `OTP_SENDER_ID` (comma list): title `"<name> Please send Otp to this number #<mobile>"`, body `"OTP is <otp>"`. Humans then send the SMS by hand.
   - Otherwise, when the number is not the test number: SMS via STEW India (§6) with DLT template `1407173149479902847`, text `"Welcome to SOSBharat! <otp> is your OTP to join our safety-first community. Together we're stronger! By- Xavoc Technocrats Pvt. Ltd."`.
   - `SEND_SMS != 'true'` only logs the message.
5. **No expiry, no attempt limit, no resend throttle on the server.** The client shows a 30 s resend countdown. The OTP stays valid until the next sendOtp, including after a successful login.
6. `POST auth/login {mobileNumber, otp, deviceId}` finds the user by phone and otp; otherwise 401. Then it:
   - clears `fcmToken`, `token` and `deviceId` on **any other user with the same deviceId** (one account per device for push);
   - sets `token`, `isVerified=true`, `lastLogin=now`, `deviceId`;
   - returns the user: id, phoneNumber, userType, name, email, isVerified, city, state, dob, profession, pincode, availableForCommunity, availableForPaidProfessionalService, hasJoinedCommunity, emergencyContacts[{contactName, contactPhone, relationship, isAppUser, priority}], autoNotifyNearbyDefault, locations[{id, name, location, timestamp, isBusinessLocation}], startAudioVideoRecordOnSos, streamAudioVideoOnSos, broadcastAudioOnSos, token, referralId, referredBy (the referrer's code), isAmbassador, canCreatePost, businessName, whatsappNumber, profileImage (CDN URL), defaultApp, status, deletionRequestedAt, deletionReason.
7. `status` (blocked / delete_requested) is **not** checked at login or in the guard. The client only warns about `delete_requested`.

### 4.2 JWT
- User token payload `{id, sub:id, phoneNumber}`. HS256 with `JWT_SECRET` (falls back to `'abc_secret'` when unset). Expiry **360 days** (hard-coded; module default `JWT_EXPIRE || '360d'`).
- Admin token `{id, email, firstName, lastName, mobile, role, roleId, userType:'admin'}`, same secret, 360 d.
- Neither token is revocable. The guards check only that a row with that id exists in Users (respectively Admins). Because the secret is shared, a user token passes the admin guard whenever an Admins row has the same id (§7).
- The client sends `Authorization: Bearer <token>`. On any 401 it clears the session and redirects to `/login?redirect=`.

### 4.3 SOS flow (server and v2 client together)

**Pre-conditions (client):** location, camera and microphone permissions are granted (notifications are recommended), and there is at least one emergency contact. Otherwise the client redirects to `/permissions` or `/contacts`.

1. **Press SOS** (Dashboard) calls `sos-update {status:'created', contactsOnly:true}` with no location.
   - The server **cancels every active/created SOS of this user**.
   - It creates `SosEvents{status:'active', location:[0,0], threat, contactsOnly, escalationLevel:0, informed:0, accepted:0}` and logs event `sosEvents`.
   - Because the location is [0,0], it returns `{sosEventId, locationSentToServer:false, informed:0, accepted:0}`. **Nobody is notified yet.**
2. **`/sos-mode` countdown:** `SOS_CANCEL_SECONDS` (default **10**, clamped 3–60 in the client). The screen shows the GPS fix, a Cancel button, and two quick buttons, **Medical emergency** (`threat='medicalemergency'`) and **Safety concerns** (`'safetyconcerns'`).
   - Cancel before the timeout navigates home. **The server event stays `active` at [0,0]** (§7).
   - A quick button, or the countdown reaching 0 (`threat=''`), calls `sos-update {status:'active', contactsOnly:true, threat, location:{latitude, longitude}}`.
3. **Server handling of non-`created` updates:**
   - Find the user's `active` event; if none, 404, which the catch turns into a 500.
   - Update location, threat, status and contactsOnly.
   - If `updateNearbyAlso`, force the nearby notifier (step 5) even when contactsOnly is set.
   - If `status=='cancelled'`, mark all of the event's notifications `discarded`.
   - Then `handleSos`:
     - escalationLevel 0 runs **initial escalation**: when `!contactsOnly` and a location exists, notify nearby users. Always notify emergency contacts. If anyone was notified, escalationLevel=1 (or 2 after the nearby step).
     - escalationLevel ≥ 1 only recounts `accepted` = count of notifications with status accepted.
   - Returns `{sosEventId, informed, accepted, presignedUrl}`.
4. **Emergency-contact notification:**
   - Recipients: every EmergencyContacts row of the victim whose contactUserId has not been notified for this event yet. **consentGiven is ignored.**
   - Creates `Notifications{recipientType:'emergency_contact', status:'sent', userLocationName:<victim name>}` and adds `informed += n`.
   - FCM push to each contact with a token: title `Help Needed #<id>` if contactsOnly, else `Emergency Alert #<id>`; body `"<victim name> needs help!"`; data `{sosEventId, location: JSON [lng,lat], screen:'/notifications'}`; sound `sosalert.mp3`, Android channel `sosalertchannel`.
5. **Nearby volunteer notification** (`notifyNearbyUsers`):
   - Radius **1000 m** (`NEARBY_DISTANCE_METERS`).
   - Candidates: users with at least one UserLocations row (business locations included) where `ST_Distance_Sphere(point(lng,lat), location) <= 1000`, `availableForCommunity=1`, not the victim, not one of the victim's emergency contacts, not already notified as a volunteer for this event.
   - Distance is computed with JS haversine from `user.locations[0]`.
   - Creates `Notifications{recipientType:'volunteer', userLocationName, userLocation, distanceToEvent}`, `informed += n`, escalationLevel=2.
   - Push: title `SOS Alert #<id>`, body `"Someone nearby needs help! <N> meters away from your <placeName>"`, data includes `distanceMessage`.
6. **Client escalation timer:**
   - After the contacts are alerted, unless `user.autoNotifyNearbyDefault === false`, wait `SOS_VOLUNTEER_DELAY_SECONDS` (default **180 s**, clamped 30–600) while showing a radar of nearby volunteers (1000 m).
   - When the timer expires, refresh first (`sos-update active`). If `accepted > 0`, stop. Otherwise send `sos-update {status:'active', contactsOnly:false, updateNearbyAlso:true}`.
   - The victim can press **Notify nearby volunteers** at any time.
   - Any accepted > 0 also cancels the timer.
   - Separately, an emergency contact can escalate from their notification (`/notifications/:id/broadcast`).
   - There is **no server-side timer or escalation job.**
7. **Call:** right after sending, the victim joins the Jitsi room `sosbharat_event_<id>` as initiator (§3.2). The page offers "Rejoin audio/video".
8. **Responders:** the Notifications page lists alerts for active events. **Accept** (`sent→accepted`, `event.accepted+1`, event log `sosAccepted`), **Join call** (listener), **Notify nearby** (contacts only, when contactsOnly), discard. The client polls the unread count every 45 s plus FCM.
9. **End:**
   - **I am safe** calls `sos-update {status:'resolved'}` and goes to `/sos/rating`. `resolvedAt` is not set.
   - **Cancel SOS** calls `{status:'cancelled'}`, which discards all of the event's notifications.
   - Leaving the page while it is active asks for confirmation, and the SOS stays active.
10. **Rating:** `GET sos/sos-accepted-users` returns the accepted recipients of the resolved event. For each one: 1–5 stars (default 5) plus a note, sent to `POST sos/feedback` (upsert), which sets `feedbackAdded`. The client returns home after all are saved. With nobody to rate it shows "Nobody accepted this SOS".
11. **History:** `GET sos/sos-history?userId` lists the user's events with status, threat and time.

Counters: `informed` = number of notification rows created; `accepted` = accepted notifications.

### 4.4 Emergency contacts
- Each contact must already be a registered user (looked up by exact phone string). Otherwise 400 "not on the app". v1 worked around this with `auth/validate-phone createNew` to create a placeholder user (`IsCreatedByEmg`). v2 does not, so v2 users can add only existing users.
- The client requires a 10-digit phone and rejects your own number (onboarding). There is no limit on the number of contacts.
- Consent: the contact sees requests in `GET user/emergency-contacts` and can approve or remove them. Approval is **not** needed to receive alerts.
- Removal (v2): `POST user/emergency-contact` (by phone), then re-post the list.

### 4.5 Volunteer locations
- Stored in `UserLocations` (non-business). Clients send the **full list** in `user-profile-update.locations`. The server deletes non-business rows whose name is not in the list, updates rows matched by (name, isBusinessLocation), and creates the rest. Each new row logs the `registerVolunteers` event.
- Limits (client only, Volunteering page): **max 3** saved places; a new place must be **≥ 500 m** from an existing one; the location comes from current GPS (onboarding does not check these limits). There is no server limit.
- Being findable as a volunteer requires `availableForCommunity=true` (default true) **and** at least one location within 1000 m of the SOS.
- The business location is exactly one row with `isBusinessLocation=true` (from `add-business-information`). It also counts for SOS proximity (§7).
- Nearby-volunteer radar: `community/volunteers-nearby?range=` (v2 slider 100–5000 m, default 500; 1000 m on the SOS screen). Returns profession and point per location. The client plots relative dots and never shows coordinates.

### 4.6 Account / profile
- Profile complete = `name` set. Onboarding has 3 screens (progress shows "of 4"): (1) About you: name, age group (`userType`), profession, state (Indian states list), city, pincode, optional referral code; (2) Emergency contact (at least one); (3) Volunteer place ("Use current location"). It ends on the Permissions page.
- Under 13 (`userType='Below (13)'`): no community. The server returns 403 on feed, my-posts, like, comment, create, update and reply; the client hides community routes and tabs.
- `defaultApp` picks the home tab: sos → `/`, news → `/news`, community → `/community` (or `/` for under-13), astroai → `/`.

### 4.7 Community feed (`GET posts/community-posts`)
- Filters: `status` (default active), `isDeleted=false`, optional exact `businessCategory`.
- Search: when `isSearch=='true'` and `prompt` is set, the prompt needs ≥ 3 chars (shorter raises an error, which the catch turns into `[]`). It is lower-cased, non-word chars are stripped, and it runs `MATCH(title,description,tags) AGAINST(:q IN NATURAL LANGUAGE MODE WITH QUERY EXPANSION)` on the ngram FULLTEXT index.
- Geo: when lat/lng are given, keep posts with haversine distance ≤ **1000 km** (posts without a location are excluded) and return `distance` in **km**.
- Scores:
  - timeRelevance: age < 6 h 1.5; < 24 h 1.3; < 3 d 1.1; < 7 d 1.0; else `max(0.4, e^(−days/14))`.
  - distanceScore: ≤ 1 km 1.5; ≤ 5 km 1.3; ≤ 10 km 1.1; else `max(0.5, 1 − d/1000)`.
  - engagementScore: `likes + 2·comments` > 100 gives 1.3; > 50 gives 1.2; > 20 gives 1.1; else 1.0.
  - priority weight: high 1.6, medium 1.3, low 1.0.
- Order: `score = (0.6·time + 0.2·distanceScore[if geo]) · engagement · priority`. With a search: `2·searchRelevance + 0.5·score`. Tie-break `createdAt DESC`.
- Paging: page/limit (server default 5; v2 uses **8**). The client stops when it gets fewer rows than the limit and de-duplicates by id.
- Each row: post fields, `wasLiked` (0/1), `distance`, `user{name, hasCatalog, deliveryRange, profileImage}`, `hasCatalog`, `deliveryRange` (default 1000). Location and distance are removed when `showLocation=false`.
- Client location for the feed: a saved place, the current GPS fix, or a map pick (the GPS wait is capped at 4 s, after which the feed reloads with the fix). The feed reloads when location, query or category changes.
- **Create/update** (multipart): up to **4 images** (client compresses them; the server caps updates at 4). Images go to S3 key `community-posts/post/<userId>/<ms>-<originalName>`. A location is required by the v2 client: GPS, a saved place or a map pick (Google Maps, with Leaflet/OSM + Photon/Nominatim as fallback).
  - Business post: v2 defaults to it when the user has a business location. `userName` = businessName, and whatsappNumber and businessCategory are attached.
  - `videoUrl`: optional YouTube link.
  - postType is always 'post' from v2.
- Share link: `https://sosbharat.com/link?page=sos-bharat-community-post&id=<id>`, which deep-links to `/community-post/:id` (public).
- WhatsApp contact link: `https://wa.me/91<last10digits>?text=<title>\n<link>`. Maps link: `https://www.google.com/maps?q=lat,lng`.
- Catalog button on business posts: shown unless `hasCatalog === false`. In the feed it opens only when `distance·1000 ≤ deliveryRange` (metres).

### 4.8 Daily like / comment / post limits
- Defaults per user: 100 likes, 100 comments, 10 posts per day (`Users.daily*Limit`).
- Usage is counted in `userInteractions` (one row per user per UTC date; unlike decrements). The counters simply restart because each new date gets a new row.
- **Enforcement:** none on the server. v1 read `posts/user-interaction/:userId` to disable buttons; v2 neither reads nor enforces it. Comments, replies and comment likes are not counted at all, except `usedCommentCount` on post comments.

### 4.9 Points, events and leaderboard
- `GlobalService.updateEventCount(type, userId, referUserId?)`:
  1. Looks up `PointsRulesEntities` where `actionType = type`. The point value is `rule.points`; for `referralGiver` it is awarded only when the referrer and receiver have the same `city`. When the value is > 0, `Users.point += value` goes to `referUserId || userId`. **Applied on every call, with no frequency cap** (frequency, conditions and isActive are ignored).
  2. Upserts `eventLog` (date, eventType, userId): count+1. `point` is stored only on the first row of the day.
  3. If this is the first log of the day for that user and type, and the type is in {registerUsers, appOpen, loginUsers, sosEvents, news, registerVolunteers, sosAccepted, sosMovement, sosHelp, becomeAmbassador, removeAmbassador}, upserts `EventCount` for the day and increments that column. The first record starts at 2 (bug). So EventCount ≈ unique users per day per event.
- Event types emitted today: registerUsers and loginUsers (sendOtp), sosEvents (SOS create), registerVolunteers (each new volunteer location), sosAccepted (accept), referralGiver and referralAcceptor (referral), referAmbassador, becomeAmbassador and removeAmbassador (admin action), anything via `global/event-count-update` (v1 sent `appOpen`; **v2 sends none**).
- The actual point values live only in the DB table (no seed in the code): **unclear**.
- **Leaderboard** (does not use `Users.point`; computed live by SQL with weights):
  - +10 per referred user.
  - +100 per location of each referred user.
  - +50 per own non-business location.
  - +10 per distinct `appOpen` day in the last 30 days, capped at 200.
  - +5 per distinct `appOpen` day of each referral in the last 30 days, capped at 200 **per referral** (the JS breakdown caps the total at 200 instead; inconsistent).
  - Top 100. Scopes: users with any location within `radius` (default 5000 m) of `[lng,lat]`; or administrative (filter by `city` or `state`; `country` means all users).
  - v2 shows the administrative scope with a city/state/country switch.
- Referral info: `peopleEncouraged` = count of referred users; `locationsSecured` = locations of the referred users **plus the user's own**.

### 4.10 Referral and ambassador
- Every user has `referralId` (a base-36 code). Invite link `/login/<referralId>`: the client stores the code and pre-fills it in the profile form (editable only while `referredBy` is empty).
- On `user-profile-update {referredBy:<code>}`: if the code matches a user, set `referUserId` and run `createReferralEntry(receiver=me, giver=them)`. That inserts a `ReferralLog` row, logs `referralGiver` (row under the receiver, points to the giver if same city) and `referralAcceptor` (row under the giver, points to the receiver). An unknown code sets `referUserId=null`. **The server does not stop someone sending it again** (repeat points).
- Ambassador: admin-only qnatk action `User.isAmbassador` (§2.15). No self-service in v2.

### 4.11 News
- Content comes from admins (admin panel: `news/create-news`, `update-news`, translations) or from importers that are **all disabled**:
  - `fetchAndSaveExternalNews`: mediastack `http://api.mediastack.com/v1/news`, categories ∩ {general, business, entertainment, health, science, sports, technology}, `countries=-in`, limit 100, `sort=published_desc`, `isIndianNews=false`, de-duplicated by title or source URL. Its route `news/fetch-external` is commented out, though the v1 admin still calls it.
  - `fetchIndianNews`: Times of India RSS `https://timesofindia.indiatimes.com/rssfeeds/-2128936835.cms`, hourly cron commented out, userId=1, category general, `isIndianNews=true`.
- There is no automatic translation. Translations are entered by hand per language (`NewsTranslations`).
- App (v2) filters, stored in localStorage:
  - language (en, hi, bn, ta, te, gu, mr, ml; default from the app locale);
  - newsType (all/indian/international);
  - categories (sports, technology, business, entertainment, science, health, lifestyle, education, politics, startup);
  - 10 per page.
  - The title and text shown come from the matching translation, falling back to the base row.
  - The article page `/news/:id` is public. It finds the item by paging the list, up to 5 pages (there is no get-by-id endpoint).

### 4.12 Push notifications
- FCM HTTP v1 via firebase-admin. **Per-device token only; no topics.**
- Payload: `notification{title, body}`; `data{sosEventId, location, click_action:'FLUTTER_NOTIFICATION_CLICK', screen (default '/notifications'), sound, channelId, …extra}`.
  - SOS pushes (`sosEventId != 'none'`) use sound `sosalert.mp3` and Android channel `sosalertchannel`, priority high, public visibility, a custom vibration pattern, APNs priority 10, category `SOS_CATEGORY`, thread-id = event id.
  - Non-SOS pushes use the default sound and channel `fcm_default_channel`.
- `MUTE_PUSH_NOTIFICATIONS=true` suppresses sending (useful for staging).
- Invalid tokens are detected but **not removed**.
- Client:
  - Native: creates channels `fcm_fallback_notification_channel` and `sosalertchannel` (importance 5); registration sends the token to `auth/update-fcm-token`; a tap routes to `data.screen` with `?sosEventId=`.
  - Web/PWA: Firebase JS SDK + VAPID; service worker `/firebase-messaging-sw.js` with scope `/firebase-cloud-messaging-push-scope`; foreground messages show a Quasar notification with an Open action. On iOS, web push works only in the Safari Home Screen app.
- **Activity digest cron** `0 */6 * * *` (Asia/Kolkata):
  - Since `system_configs.last_notification_run` (if missing, the fallback is now − `NOTIFICATION_INTERVAL_HOURS`, default 6), count post_likes and postComments per post author.
  - Push "New Activity" / `"You received X likes and Y comments on your posts in the last N hours!"` to each author with activity.
  - The cron is fixed at 6 h no matter what the env says.

### 4.13 Account deletion
- `POST user/delete-account {reason}` sets `status='delete_requested'`, deletionReason, `deletionRequestedAt=now`, `scheduledDeletionAt=now+90 days`. The client then logs out.
- `POST user/cancel-deletion` reverts it (only from delete_requested). v2 tells the user to contact support instead.
- **No job ever purges the account.** Login still works. Real deletion is only the admin qnatk User delete (§2.15).

### 4.14 Catalog, business listing, orders, certificates, incidents, suggestions
- Business info (`/business` page): businessName, 10-digit WhatsApp, businessCategory (65 values in 11 groups), and a business location picked on the map. This makes the user a "business": their composer defaults to business posts.
- Catalog: settings `{hasCatalog, doesDelivery, deliveryText, deliveryRange (m)}`, plus items `{title, image, sequence}` sorted by sequence. Viewers add items to a cart with a free-text line each; `POST community/orders` saves the order, then the client opens WhatsApp to the seller with a numbered order text. There is no order management after that.
- Certificate: purely client-side. A 360×480 Konva canvas ("SOS Bharat / Certificate of participation / <name> / Thank you for standing by your community.") shared as a PNG. No server data and no criteria.
- Incidents / reels / shorts: v1 only (§2.11); not in v2.
- Suggestions: max 5 per user. v1 only (not in v2).
- Community application form: v1 only.

### 4.15 Runtime config, versions, tester devices
- Public config resolution: `system_configs` row `app.<KEY>`, else the env var(s), else the default. The cache refreshes every **60 s** (`@Interval`), and on request if it is older than 120 s.

| key | env fallback | default |
|---|---|---|
| IMAGE_CDN_URL | PUBLIC_IMAGE_CDN_URL, S3_IMAGE_CDN | — (also drives server-side media URL resolution) |
| GOOGLE_MAPS_API_KEY | PUBLIC_GOOGLE_MAPS_API_KEY | — |
| JITSI_MEET_URL | PUBLIC_JITSI_MEET_URL | https://meeting.sosbharat.com |
| ASTRO_API_BASE_URL | PUBLIC_ASTRO_API_BASE_URL | — |
| CAPGO_BUNDLE_BASE_URL | PUBLIC_CAPGO_BUNDLE_BASE_URL | — |
| ENABLE_ASTRO_APP | | false |
| SHOW_INSTALL_PROMPT | | true |
| STREAM_SAVE | | true |
| SOS_CANCEL_SECONDS | | 10 |
| SOS_VOLUNTEER_DELAY_SECONDS | | 180 |

- Version keys `app.version.*`: latestVersion 0.0.227, latestIosVersion 0.0.227, latestAndroidVersion 0.0.226, minimumVersion 0.0.227, testerMinimumVersion 0.0.213, forceUpdate false, skipUpdate true, androidUpdateUrl (Play: com.xavoc.shoutout), iosUpdateUrl (App Store id 6738719612).
- Tester devices: when `deviceId` is a **substring** of env `TESTER_DEVICE_IDS`, the response has `forceUpdate=true` and `minimumVersion=testerMinimumVersion`.
- Other system_configs key: `last_notification_run` (ISO timestamp, written by the digest cron).
- Client update flow (native): if `!skipUpdate` and the current version is below the platform's latest, show a dialog. When not forced and `CAPGO_BUNDLE_BASE_URL` is set, download the OTA bundle `<base>/com.xavoc.shoutout_<version>.zip` via Capgo; otherwise open the store URL. Forced updates are persistent.
- The client caches config in localStorage and treats it as stale after 10 min. On a cold start it waits at most 3 s for the server config.

### 4.16 Scheduled / background tasks (complete list)

| task | schedule | what |
|---|---|---|
| `AppService.sendDailyLikesAndCommentsNotification` | cron `0 */6 * * *` Asia/Kolkata | like/comment digest push (§4.12) |
| `AppConfigService.refresh` | every 60 s | reload `system_configs` `app.*` |
| `NewsService.fetchIndianNews` | `0 * * * *` (**commented out**) | TOI RSS import |
| none | — | no SOS escalation job, no deletion purge, no stale-SOS cleanup, no OTP cleanup |

---

## 5. Frontend (frontend-app-v2)

### 5.1 Shell and boot
- Boot order: app-config → i18n → axios (auth interceptors) → auth guard → notifications poller (45 s) → platform (status bar, deep links, Smartlook, OTA update check, permission readiness on resume, push re-registration).
- Router: hash history by default. The layout comes from `meta.layout` (`blank` means full screen). Bottom tabs come from `meta.tab`: **SOS** `/` (10), **Community** `/community` (20, hidden for under-13), **News** `/news` (30), **Account** `/account` (50). The top bar has a Notifications bell with the unread badge.
- Guard: when logged out, only `meta.public` routes are allowed; everything else redirects to `/login?redirect=`. A logged-in user without a profile is forced to `/onboarding`. Community routes are blocked for under-13 users.
- Session is persisted in localStorage (`token`, `user`, `referredBy`) and migrated from the v1 keys `sos-user`, `fcmToken` and `userLanguage`.
- i18n: **en-US** (master, bundled), **hi-IN**, **gu-IN** (lazy loaded). Namespaces: app, common, community, website. The initial locale comes from localStorage `sos.locale`, then the browser language (hi or gu), then en-US.

### 5.2 Screens

| route | public | what it shows / does | endpoints |
|---|---|---|---|
| `/login/:referrer?` | ✓ | 10-digit mobile + T&C checkbox → 4-digit OTP; 30 s resend; stores the referrer code; warns non-Safari iOS web users | `auth/sendOtp`, `auth/login`, then `auth/update-fcm-token` |
| `/onboarding` | | 3 screens: profile form → emergency contacts → volunteer place | `user/user-profile-update`, `user/emergency-contacts-add`, `user/emergency-contact` |
| `/permissions` | | rows for Location, Camera, Microphone (required) and Notifications (optional). "Allow" buttons; open OS settings (native); Android battery-optimisation exemption | `auth/update-fcm-token` (via enablePush) |
| `/` Dashboard | | greeting; red banners (SOS not ready → /permissions, no contact → /contacts, no volunteer place → /volunteering); big **SOS** button; Nearby volunteers and SOS history links; contacts list; trust stats | `sos/sos-update` (created), `sos/trust-stats-count` |
| `/sos-mode` | | countdown, threat buttons, then informed/accepted counters, volunteer-delay countdown with radar, "Notify nearby volunteers", embedded Jitsi call (web) or native Jitsi, "Rejoin", "I am safe", "Cancel SOS" (§4.3) | `sos/sos-update`, `community/volunteers-nearby` |
| `/sos/rating?eventId` | | star rating plus a note per accepted responder | `sos/sos-accepted-users`, `sos/feedback` |
| `/sos/history` | | list of my SOS events | `sos/sos-history` |
| `/volunteers` | | radar with a 100–5000 m slider (default 500) | `community/volunteers-nearby` |
| `/contacts` | | add (name + 10-digit phone) or remove emergency contacts | `user/emergency-contacts-add`, `user/emergency-contact` |
| `/volunteering` | | saved volunteer places (max 3, ≥ 500 m apart, from current GPS) | `user/user-profile-update` |
| `/tnc`, `/about-us`, `/help` | ✓ | static text | — |
| `/notifications` | | SOS alerts: threat, status, time; Accept / Join call / Notify nearby (contacts) / Discard; pull to refresh | `notifications`, `…/accept`, `…/discard`, `…/broadcast`, `notifications/unread-count` |
| `/community` | | ranked infinite feed (8 per page); location selector (current, saved places, map); search dialog (text + business category); composer (FAB); post cards with like, comments, likes list, share, WhatsApp, maps, catalog, edit/delete own | `posts/community-posts`, `posts/:id/like|unlike`, `posts/:id/comments` (GET/POST), `posts/delete-comment`, `posts/:id/likes`, `posts/post-create|post-update`, `posts/delete-post`, `business-categories`, `community/business-catalog/:userId`, `community/orders` |
| `/community-post/:id` | ✓ | single post (share-link target); actions require login | `auth/shared-post` (+ the above) |
| `/profile/:id` | | a user's posts and avatar | `posts/my-posts` |
| `/news`, `/news/:id` | `/news/:id` ✓ | filterable news list and article | `news/user-news` |
| `/account` | | profile edit dialog; links (contacts, volunteering, business, leaderboard, certificate, SOS history, permissions, about, help, terms); toggles **auto-notify nearby** and **broadcast audio on SOS**; enable push; a push debug panel (service-worker list and log); referral impact as a JSON dump; delete account; logout | `user/media-broadcast-permission`, `user/user-profile-update`, `user/delete-account`, `leaderboard/referral-info` |
| `/business` | | business info form (name, WhatsApp, category, map location) and the catalog manager (settings + items) | `user/add-business-information`, `user/remove-business-information` (v1 used it; v2 clears it with a blank form, **unclear**), `community/business-catalog` (GET/POST), `community/catalog-items` (POST/PUT/DELETE) |
| `/leaderboard` | | city / state / country leaderboard | `leaderboard?scope=administrative` |
| `/certificate` | | Konva certificate plus share | — |
| `/link?page&id` | ✓ | deep-link router (`/link?page=X&id=Y` → `/X/Y`) | — |
| redirects | | `/sos→/`, `/catalog→/business`, `/cartificate→/certificate`, `/feed`, `/comunity-post`, `/joined-community → /community`, `/sos-bharat-community-post/:postId → /community-post/:id`, `/my-posts/:id → /profile/:id`, `/all-news → /news`, `/volunteers-nearby → /volunteers` | |

**Dropped from v1:** incident reels and shorts, SOS events map (`sos/sos-events`), astro-ai, suggestions, community application, post-notifications page, profile-photo upload (qnatk profileChange), ambassador UI, `appOpen` event logging, daily-limit display, emergency-contacts-received list (approve/remove), feedback list, contact-SOS history (`global/contact-sos-events`).

### 5.3 Native capabilities (Capacitor 8 plugins)
`@capacitor/app` (resume, deep links `appUrlOpen`), `camera`, `device` (stable device id; the web uses a UUID in localStorage `sos.deviceId`), `filesystem` (temp file for sharing images), `geolocation` (high accuracy, 15 s timeout; shared fix cached for 5 min; watchPosition helper), `push-notifications`, `share`, `status-bar`, `@capgo/capacitor-updater` (OTA bundles, autoUpdate off), `capacitor-jitsi-meet` (native call), `cordova-plugin-smartlook` (session replay when `APP_SMARTLOOK_PROJECT_KEY` is set), and a custom local plugin **`MediaPermissions`** (Android Java / iOS Swift: check and request camera and mic, open app settings, open battery-optimisation settings).
Android manifest permissions: fine and coarse location, camera, record audio, modify audio settings, post notifications, foreground service (location, microphone, media playback, media projection), read/write storage, read media images, internet.
**Not used:** background geolocation, contacts picker, SMS, phone call, sensors, audio recording to file.

### 5.4 Client env (build time, names only)
APP_API_BASE_URL, APP_VERSION, APP_IMAGE_CDN_URL, APP_GOOGLE_MAPS_API_KEY, APP_JITSI_MEET_URL, APP_ENABLE_ASTRO_APP, APP_SHOW_INSTALL_PROMPT, APP_SMARTLOOK_PROJECT_KEY, APP_FIREBASE_API_KEY / AUTH_DOMAIN / PROJECT_ID / STORAGE_BUCKET / MESSAGING_SENDER_ID / APP_ID / VAPID_KEY. Hash or history router mode comes from Quasar config. PWA build: `src-pwa` (Workbox service worker, manifest).

---

## 6. External services

| service | used for | config (names only) |
|---|---|---|
| MySQL 8 | primary DB (spatial and ngram FULLTEXT) | DB_HOST, DB_PORT, DB_USERNAME, DB_PASSWORD, DB_NAME |
| Firebase Cloud Messaging (firebase-admin) | all pushes (device tokens) | FIREBASE_PROJECT_ID, FIREBASE_CLIENT_EMAIL, FIREBASE_PRIVATE_KEY, FIREBASE_DATABASE_URL; MUTE_PUSH_NOTIFICATIONS. No Firebase Auth |
| Firebase JS SDK (client) | web push token | APP_FIREBASE_* |
| DigitalOcean Spaces (S3 API, path style) | media uploads (`public-read`), presigned PUTs | S3_ENDPOINT, S3_REGION, S3_ACCESS_KEY, S3_SECRET_KEY, S3_BUCKET, S3_PUBLIC_FOLDER, S3_IMAGE_CDN; USE_LOCAL_FILE_SYSTEM=true writes to `<S3_PUBLIC_FOLDER>/…` on disk (nothing serves that folder statically) |
| STEW India SMS | OTP SMS, `GET http://sms.stewindia.com/sms-panel/api/http/index.php?username&apikey&apirequest=Text&sender&mobile&message&route=TRANS&TemplateID&format=JSON` (plain HTTP) | SMS_USER, SMS_API_KEY, SMS_SENDER_ID, SEND_SMS; IS_MENUAL_OTP_SEND_ENABLED, OTP_SENDER_ID |
| mediastack | news import (disabled) | MEDIASTACK_API_KEY |
| Times of India RSS | news import (disabled) | — |
| Google Maps JS (+ Geocoder) | map picker and reverse geocode | GOOGLE_MAPS_API_KEY (server config) |
| Leaflet + OSM tiles + Photon + Nominatim | map fallback when there is no Google key or it fails | — |
| Jitsi Meet (self-hosted) | SOS audio/video | JITSI_MEET_URL |
| Smartlook | native session recording | APP_SMARTLOOK_PROJECT_KEY |
| Capgo | OTA web bundles | CAPGO_BUNDLE_BASE_URL |
| WhatsApp (`wa.me`) | business contact and orders (client links only) | — |
| Other backend env | JWT_SECRET, JWT_EXPIRE, PORT, NODE_ENV / NODE_ENVIRONMENT, NOTIFICATION_INTERVAL_HOURS, TESTER_DEVICE_IDS, PUBLIC_* (see §4.15) | |

---

## 7. Known problems and smells (to fix, not port)

**Security**
1. `/qnatk/*` is open to **any app user**: list, update or delete any model (Users, Admins, system tables) and send raw SQL through `attributes:{literal}`. The admin mount enforces the ACL only when filtering the `actions` list.
2. User and admin JWTs share one secret, and the guards check only `findByPk(id)`, so a user token passes the admin guard whenever an admin row has the same id. The secret falls back to `'abc_secret'`. Tokens last 360 d with no revocation, and logout does not invalidate them.
3. Unauthenticated, body-trusted endpoints: `posts/post-create`, `post-update`, `delete-post`, `delete-comment`, `user/emergency-contact`, `global/event-count-update` (free points), all news edit/delete/translation routes, `posts/:id/notifications`.
4. `user/media-broadcast-permission` does `User.update(body, {where:{id: body.userId}})`: **mass assignment on any user**.
5. SQL injection through string-interpolated literals: SOS nearby query (`location.longitude/latitude` from the body), leaderboard location query (coordinates, radius), news `JSON_CONTAINS` categories, city search (pincode LIKE), sos-events point text.
6. OTP: 4 digits, plain text, no expiry, no attempt or rate limits, reusable after login. Fixed OTPs (`1234` when SMS is off, `6752` in manual mode, test number `0000111122`/`6786`). The SMS API is called over plain HTTP with the key in the query string. Blocked status is never enforced.
7. `notifications/:id/broadcast` does not check that the caller owns the notification. `sos-history` and `sos-accepted-users` accept any `userId`.
8. The Jitsi room names are predictable and have no auth, so anyone can join an SOS room.
9. Media is uploaded `public-read`. `community/proxy-image/*` is an open proxy to the CDN.

**Correctness / logic**
10. Dashboard "created" makes an `active` event at [0,0]. Cancelling during the countdown never tells the server, so ghost active events remain (the next SOS cancels them). `resolvedAt` is never set. `presignedUrl` and `uploadId` are never set.
11. There is no server-side escalation: timing lives in the client, so if the victim's phone dies before the volunteer timer, volunteers are never notified. Contacts are notified without consent. Business locations count as volunteer locations. The radius is hard-coded at 1 km.
12. When `notifyNearbyUsers` finds no one it still returns 0 with no error, and the victim sees "notified".
13. Emergency contacts must be existing users (v2 has no invite path). `emergency-contacts-add` never deletes contacts.
14. Daily like/comment/post limits are stored but not enforced. The points engine ignores `frequency`, `conditions` and `isActive`. Referral points can be farmed. `EventCount` double-increments on create. The leaderboard caps are inconsistent between SQL and JS, and v2 never logs `appOpen`.
15. Account deletion is never executed after 90 days.
16. `deletePost` writes `status='Inactive'`, which is not exactly an enum value. `idx_posts_common_filters` references `createdAt` while the column is `created_at`. `/news/news` uses `Op.overlap` (Postgres-only). `FeedBackList` uses alias `feedbackReceiver` while the association is `receiver`, so it throws. `getNotifications` `GROUP BY eventId` selects non-aggregated columns (an ONLY_FULL_GROUP_BY risk). The `incidents/reel:id` route is a typo.
17. `phoneNumber` is not unique, so duplicate accounts are possible. Phone format is not normalised (no +91 handling).
18. The feed search error path swallows exceptions and returns `[]`. The SOS service converts a 404 into a generic 500.
19. Invalid FCM tokens are never cleaned up. One token per user means a single device.

**Duplication / dead code**
20. `QRoles`/`AclRoles` (both `q_roles`), `QEntityActions`/`AclEntityActions` (both `q_entity_actions`), and `QRolePermissions` (`q_permissions`) vs `AclRolePermissions` (`q_role_permissions`). There is also a second copy of the models inside `src/qnatk/src/models`.
21. Dead or unused: Responder, EventSummery, `point-calculator.service.ts` (class misnamed `SosService`), `auth/signup`, `POST /global`, `catalog-items/:id/boxes`, `sos/test-notification` (hard-coded token), `SosService.handleWebRTCSignaling`/`broadcastAudioData`, the socket.io gateway, `AuthService.getNotifications`/`acceptNotification`/`applyToCommunity` (duplicates of other services), the `Position`/`badge`/`sequence`/`locations` columns on posts, `otpCreatedAt`/`otpExpiresAt`, `deviceName`, `responseTime`, `userType` on eventLog, unused `Like`/`Share` counters on News.
22. Typos: `EventSummery`, `IS_MENUAL_OTP_SEND_ENABLED`, `gobalService`, `sosHstory`, `logedinUser`, `/cartificate`, `/comunity-post`, `publicUploadPtah`, `IsCreatedByEmg` (capital I), hook file `070-before-delete-postLIkes`, `appName 'nirbhya'` (project name Nirbhaya).
23. Naming confusion: `userType` holds an age group; `referralGiver`/`referralAcceptor` log rows sit under the opposite user to where the points go; `userLocationName` holds the victim's name for contact notifications.
24. Mixed JSON-in-TEXT columns (mediaUrls, tags, categories, locations) with custom getters, alongside real JSON columns. CommunityPost alone uses snake_case timestamps.
25. Local file storage writes under the S3 public folder, which nothing serves. `aws-sdk` v2 and v3 are both loaded. `firebase` (client SDK) is a backend dependency.
