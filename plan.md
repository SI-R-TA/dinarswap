# plan.md — P2P Telegram Mini App (listing-only)

**Status: DRAFT for owner review.** The agent must not implement anything until the owner writes `APPROVED` in §17.
Companion files: `AGENTS.md` (rules), `migrations/0001_init.sql` (schema), `tables-ar.md` (Arabic data dictionary), `assets/design-tokens.css` and `assets/brand/logo-640.jpg` (brand), and the `docs/` folder (`README.md` index with a reading list per task, `glossary.md`, `guide-ar.md`).
**All questions to the owner must be asked in Arabic.**

## 1. Goal
A Binance-P2P-style **offers board** that lives entirely inside Telegram (Mini App + bot), built on the Cloudflare template `motalim-ai/free-web-telegram-pwa`, using **free plans only**.
- Merchants ("stores") publish buy/sell offers with price, available quantity, min/max limits, payment methods, bank, wilaya and a free-text note.
- Users browse a market, filter instantly on their device, follow stores, see whether a merchant is active, and **contact the merchant directly** through the merchant's contact links.
- Offers expire after 24 h; the bot reminds merchants and lets them renew in one tap or edit in the Mini App.
- Prices/offers update live (or near-live) without exhausting free limits.
- Preferences, identity and stores must survive Telegram being deleted and reinstalled.

## 2. Listing-only model (important)
- The platform is **not a party** to any transaction, holds **no funds**, offers **no guarantee**, and has **no escrow**.
- Out of scope: the public website (`dinarswap-web`, a separate repository), deals/orders/quantity reservation, escrow, payment processing, ratings tied to deals, KYC, in-app chat (contact links only), use outside Telegram.
- The UI shows a clear Arabic disclaimer on every offer-details screen (the owner's decision: not at first launch). The text comes from `app_settings.disclaimer_ar`, editable by staff, followed by a short scam-warning hint.
- Every offer and store has a **Report** button (`reports` table).
- **Staff** are users with a row in `staff` (role → permissions, see §11). Every staff action is checked server-side against the role's permissions and written to `audit_log`. The first admin comes from the Worker secret `ADMIN_TELEGRAM_ID`; the admin appoints the others and sets their permissions.

## 3. Free-tier budget (VERIFY each number on the official pages first)
| Resource | Free limit | Design rule |
|---|---|---|
| Worker requests | 100k/day | ≤ 3 requests per user session; no per-filter or per-keystroke requests |
| D1 rows read | 5M/day | indexed queries only; snapshot rebuilt on change, not per request |
| D1 rows written | 100k/day | debounce preference writes; throttle presence writes; batch offer + changes_log writes |
| KV | 100k reads, 1k writes/day | at most one key for all rates, written only on change |
| Durable Objects | 100k requests/day, 13k GB-s/day | only for Phase 6, optional |
| Telegram bot | ~1 msg/s per chat, ~30 msg/s total | one reminder per offer per cycle; handle 429 `retry_after` |
Exceeding a limit makes operations fail until 00:00 UTC. Treat as a hard wall.

## 4. Architecture
- **Mini App** (static, bundled with reference data and logos) → **Worker API** → **D1** (source of truth).
- **Bot webhook** lives in the same Worker: `/start`, contact sharing, callback buttons (renew/delete), reminders, report and support notifications, and the relay of support conversations (§11).
- **Snapshot service**: per market (`currency:side`) a compact JSON snapshot, cached and invalidated on writes.
- **Cron Triggers**: reminders (every 15 min), expiry sweep (hourly), `market_stats` refresh (every 5 min, dirty markets only), daily SQL export to a private Telegram chat.
- **Staff panel**: a section of the Mini App shown only to staff; every action is permission-checked server-side (§11).
- **Phase 6 (optional)**: one Durable Object per market broadcasting change and presence events over WebSocket (Hibernation API).
- **On-device storage**: cache only (DeviceStorage/localStorage); `CloudStorage` optional mirror of small prefs/drafts.

## 5. Data model — 24 tables (SQL in `migrations/0001_init.sql`, Arabic dictionary in `tables-ar.md`)
`account_types`, `users`, `identities`, `relink_log`, `user_prefs`, `currencies`, `banks`, `payment_methods`, `merchants`, `merchant_links`, `link_change_requests`, `follows`, `offers`, `changes_log`, `market_stats`, `reports`, `case_messages`, `audit_log`, `roles`, `role_permissions`, `staff`, `staff_permissions`, `user_restrictions`, `app_settings`. Wilayas are a static JSON list.
- `users` ← `identities` (many Telegram ids per user); internal `users.id` is the stable key everywhere.
- `merchants`: own `public_id`; `owner_user_id` is NOT unique (one account, several stores; the limit comes from `account_types.max_stores`).
- `offers.amount_minor` = quantity currently available; only the merchant edits it. Payment methods = bitmask (`pay_mask`), no joins.
- `changes_log`: global monotonic `id` is the sync cursor; every offer mutation writes a row in the same batch. Presence is not logged there.

## 6. Identity, phone and re-linking
1. Auth on every request = validate `initData` signature server-side (+ `auth_date` freshness) → `telegram_id` → `identities` → `users.id`. First sight creates a user.
2. Phone is requested **once**, at the merchant's first offer publication, with Telegram's native contact request, and verified through the bot (the contact's user id must equal the sender's id; follow Telegram's docs).
3. The phone number **is saved but is never shown** in any profile or public/API response to other users:
   - `phone_enc` = AES-GCM encryption with a dedicated Worker secret (key B); needed because the daily SQL export goes to a Telegram chat and must not contain plain numbers.
   - `phone_hash` = HMAC-SHA256 with a different secret (A), used only for matching and re-linking.
   - Decryption exists only in a support-only endpoint; each reveal writes an `audit_log` row.
4. If a new `telegram_id` verifies a phone whose hash already exists: attach the new identity to the existing user, restore preferences and stores, **pause all active offers** (the merchant must review and renew them), record it in `relink_log`, and limit re-links (default 1 per 30 days).
5. Rationale: phone numbers are recycled by carriers, so recovery must never silently re-activate live offers.
6. Ban evasion: publishing requires a verified phone. If the phone hash belongs to a `banned` user, the new identity is attached to that same banned user, so re-creating the Telegram account does not give a clean account.

**Account types, limits and account numbers**
- Three types in `account_types`, assigned through `users.account_type_id`: **user** (regular person, mostly buys), **freelancer** (earns online) and **merchant** (high activity). The user **chooses the type at the start of the bot chat**. Staff with `users.set_type` can change it later. Watch for people picking "merchant" only to get higher limits; an approval step is an optional extra (Phase 9).
- Limits (the owner's decision): **3 offers per rolling 24 h for every type**, 3 active offers, 1 store (placeholder), and **100 follows**. They live in the table so each type can get different numbers later; staff with `settings.manage` edit them.
- `GET /api/me` returns the type and limits so the UI can disable actions in advance.
- **Account numbers**: every user has `users.account_no` (private: shown to the user and staff) and every store has `merchants.public_id` (public). Both are **10-digit numbers**: digit 1 is the class from `account_types.id_first_digits` (**7 = merchant, 3 = freelancer, 1/2/4/5/6/8/9 = regular user**), digits 2–9 are random, digit 10 is a Luhn check digit (catches typos). **Numbers starting with 77 (7700000000–7799999999) are reserved for later use and are never issued**: the generator skips them and the schema CHECKs them. Generate server-side with `crypto.getRandomValues`, unique with retry, never derived from `telegram_id`.
  The class is fixed when the number is issued (a store takes the class of its owner's type at creation). If staff later change someone's type the number stays, and the **badge** next to the name always reads the current type from the table.
- Staff accounts need no phone number and are appointed by invitation (§11).
- **Share and search by number**: a store is shared with a link carrying its public number (`...?startapp=s<public_id>`; offers use `o<offer id>`), and anyone can search a store by its 10-digit number, like Binance. The Worker validates the Luhn digit first (an invalid number is rejected without a database read), returns only a store card (name, type badge, presence), gives the **same "not found" answer** for unknown numbers and for users without a store, never accepts or reveals `account_no`, and limits searches (`app_settings.store_search_per_hour`, default 30 per user per hour).
## 7. Snapshot + deltas
```json
{"v":1,"cursor":8421,
 "cols":["id","merchant","bank","side","price","min","max","amount","wilaya","pay","exp"],
 "rows":[[101,12,3,1,15019,500,5000,2300,16,5,1764300000]],
 "merchants":{"12":["Store name",3,3]}}
```
- Arrays of arrays, integer ids, minor-unit prices, epoch-second expiry, payment methods as a bitmask. `merchants` maps id → [name, avatar_v, account_type_id] (the type drives the badge).
- Excluded from the snapshot: `note`, links, avatars, presence (presence has its own tiny endpoint, §10).
- Endpoints: `GET /api/markets/:market/snapshot` and `GET /api/markets/:market/changes?since=<cursor>`.
- If `since` is older than the oldest kept log row, or `v` changed → respond "full snapshot required".
- Cancelled/expired/paused offers appear as `remove` entries; clients also hide offers locally when `exp` has passed.
- Prune `changes_log` older than 7 days.
- Target size ≤ ~100 bytes per offer. If a market exceeds ~1,500 active offers, add server-side filtering for the 2–3 most common combinations.

## 8. Offer lifecycle
`active → expired` (24 h without renewal) · `active → cancelled` (merchant deletes or marks sold out) · `paused` (merchant toggle or after re-link).
- `expires_at = now + 24h` on create and on each renewal.
- **Reminder**: cron selects offers expiring within 2 h with `reminded_at IS NULL` and sends **one** bot message per offer with buttons `[Renew] [Edit] [Delete]`.
  - Renew: one callback → ownership check → extend `expires_at`, `renewals+1`, write `changes_log`, edit the message to "renewed until …".
  - Edit: opens the Mini App on that offer's edit screen. Price/quantity/limits/note are edited with local state and sent **once** on Save. No number-stepper buttons in chat.
  - If the user blocked the bot (403), mark it and show an in-app banner next time the app opens.
- Expired offers are kept (status `expired`) for 14 days so the merchant can re-publish, then purged weekly.
- Validation on every write: `min_limit ≤ max_limit ≤ amount`, price > 0, bank/currency consistent, note ≤ 300 chars.
- Publishing the first offer sets `merchants.links_locked = 1`.
- **Posting limits** come from the user's `account_types` row and use a rolling window of `post_limit_window_hours` (default 24 h). Offers created by any of the user's stores in the window count, **cancelled ones included** (so delete-and-repost does not bypass the limit); renewals do not count (§18, decision 5). Enforce atomically in the same statement that inserts the offer:
```sql
INSERT INTO offers (...)
SELECT ... WHERE
  (SELECT COUNT(*) FROM offers o JOIN merchants m ON m.id = o.merchant_id
    WHERE m.owner_user_id = :user AND o.created_at >= :now - :window_seconds)
  < (SELECT t.max_offers_per_day FROM users u JOIN account_types t ON t.id = u.account_type_id WHERE u.id = :user);
-- affected rows = 0  →  reject with a clear Arabic message
```
  The same pattern enforces `max_active_offers` and `max_stores`. No separate counter table. Verified on SQLite: 3 inserts succeed, the 4th is rejected; the query uses `idx_offers_merchant_created`.

## 9. Merchant profile, links and follows
- Registration works like creating a store: name, picture, description. The Telegram account is the manager.
- Avatar: resized on the device to ~128 px WebP (a few KB), stored as BLOB, served at a versioned URL with long cache headers.
- **Contact links** (`merchant_links`): https only, domain allowlist (e.g. `wa.me`, `t.me`, `instagram.com`, `facebook.com`), `rank` = preferred order, opened with `Telegram.WebApp.openLink`.
  - Links are entered while creating the store and are **locked** at the first published offer. Afterwards the merchant can neither edit nor hide them; they are always visible.
  - Only staff with the `links.edit` permission can change them: directly, or by approving a `link_change_requests` row the merchant submits from the app. All changes go to `audit_log`.
  - `hide_telegram` hides **only** the Telegram handle; if it is set, at least one other link is required.
- Offer `note` (terms, contact hours) and min/max limits are per offer.
- The store's public number is `merchants.public_id` (10 digits, class by first digit, §6); the badge next to the name shows the owner's current account type.
- `hide_last_seen` lets the merchant hide the last-seen time (§10).
- **Follow**: a Follow button on the store card and on offer details writes one `follows` row (limit = `account_types.max_follows`, default 100) and updates `merchants.followers_count` in the same batch. `GET /api/me` returns the followed merchant ids; the client caches them and the "Followed stores" filter runs on the device with zero extra requests.
  - Notifications to followers on new offers are **off** in the first version (optional Phase 9): at most one digest message per follower per hour, sent at ≤ 30 msg/s with 429 handling, skipping users who blocked the bot.
- **Reports**: a user can report an offer or store; staff with `reports.view` get a bot message and handle it (§11); `suspended` hides a store's offers.

## 10. Presence (green = active, grey = inactive)
- Only **merchants** (store owners) have presence. Buyers are never tracked.
- One small integer level per merchant: `0` active now (≤ 10 min) · `1` ≤ 1 h · `2` today · `3` yesterday · `4` 2+ days · `5` hidden / unknown.
  UI: green dot + "نشط الآن" for 0; grey dot + "آخر ظهور …" for 1–4; **grey dot with no text for 5**.
- **Hiding last seen**: a merchant can set `merchants.hide_last_seen = 1`. The server then returns only `0` (while active) or `5` and must **never** send the real bucket for that merchant; hiding only in the UI is not acceptable.
- **Write path (Phases 1–5)**: the merchant's client already polls while the app is visible; it adds a header `X-Presence: 1`. The Worker runs a conditional `UPDATE merchants SET last_active_at = ? WHERE owner_user_id = ? AND (last_active_at IS NULL OR last_active_at < ? - 480)` → at most **one D1 write per merchant per ~8 minutes** and **zero extra Worker requests**. Never write per heartbeat. Publish/renew/edit also refresh it.
- **Read path**: `GET /api/markets/:market/presence` → `[[merchantId, level], …]` only for merchants with active offers in that market, cached ~120 s; the client refreshes it every 120 s while visible and merges it into the in-memory snapshot (~6–8 bytes per merchant).
- **Phase 6**: the market's Durable Object keeps the online set in memory (open WebSocket = active) and pushes tiny `[merchantId, level]` events; it writes `last_active_at` to D1 once when the merchant's last connection closes.
- Cost estimates (verify): 50 merchants visible 4 h/day ≈ 1,500 D1 writes/day; 200 merchants visible 8 h/day ≈ 12,000 writes/day (12 % of the budget). Reads ≈ number of merchants with active offers per cache refresh per market — measure `rows_read`.
- Cost scales with merchants online, not with buyers.
## 11. Staff, roles, permissions and the support center
- Staff = a `staff` row. They sign in through Telegram like everyone else; the staff section of the Mini App appears only if `GET /api/staff/me` returns permissions.
- The **admin** is designated **only by Telegram id** (the secret `ADMIN_TELEGRAM_ID`, which the agent can print from the first `/start` to the owner's bot). The other staff are appointed **by invitation**: the admin sends only the person's account number (`account_no`) and chooses the permissions; the bot sends that person an invitation with Accept / Decline; the permissions apply only once the person accepts (`staff.status` = `active`). The admin can cancel the membership at any time (`revoked`, permissions removed immediately). No phone number is needed. Pending invitations expire after `staff_invite_ttl_hours` (default 168 h).
  Permissions are stored **per member** in `staff_permissions`. `roles` / `role_permissions` are only presets (admin, moderator, support) copied when a member is created and adjustable afterwards.
- Guard rails: nobody can grant a permission they do not hold; nobody can modify or restrict a member whose permissions include everything the actor holds; the last holder of `staff.manage` can never be removed or reduced; every change is written to `audit_log`.
- Permission codes (fixed list in code) and the default presets:

| Permission | Meaning | admin | moderator | support |
|---|---|:-:|:-:|:-:|
| `reports.view` | see complaints | ✓ | ✓ | ✓ |
| `reports.resolve` | assign / resolve / reply to complaints | ✓ | ✓ | |
| `offers.remove` | remove an offer | ✓ | ✓ | |
| `merchants.suspend` | suspend / restore a store | ✓ | ✓ | |
| `users.restrict` | restrict a user (e.g. no publishing) | ✓ | ✓ | |
| `users.ban` | ban a user (permanent bans: admin only) | ✓ | | |
| `users.set_type` | change a user's account type | ✓ | | |
| `links.edit` | edit store links / handle link-change requests | ✓ | | ✓ |
| `phone.reveal` | decrypt a phone number (always audited; admin only) | ✓ | | |
| `ref.manage` | currencies, banks, payment methods, logos | ✓ | | |
| `settings.manage` | edit `app_settings` and `account_types` limits | ✓ | | |
| `staff.manage` | appoint staff, set their permissions | ✓ | | |
| `audit.view` | read `audit_log` | ✓ | | |

- **Restrictions and bans**: `users.status` (`active` / `restricted` / `banned`) is read together with the identity lookup on every request, so it costs no extra query. `banned` → every call is rejected with a clear Arabic message. `restricted` → `user_restrictions` rows decide: `no_publish` blocks creating/editing/renewing offers, `no_report` ignores that user's new reports. Temporary restrictions default to 7 days (`expires_at`) and are lifted lazily. Each restriction records who, why (≤ 300 chars) and when.
- Every staff mutation writes an `audit_log` row (actor, action, target, short details).

### Support center (reports and link-change requests)
- The **record** lives in D1 (`reports`, `link_change_requests`, `case_messages`). Staff work in a **Support screen** inside the Mini App: open cases oldest first (`idx_reports_open`), filters, assignment, resolution.
- A **private staff channel** (config `STAFF_CHANNEL_ID`) only receives short notices ("new report", "link request") with an "open in app" button. It is a doorbell, not the workspace, so nothing piles up there.
- **Conversation relay** (`case_messages`): staff write in the app → the bot sends it to the account owner → the owner **replies to that bot message** → the webhook maps `reply_to_message` to the case through `tg_message_id`, stores it, and staff see it. A message that is not a reply gets a short hint. One thread per (case, user); the reporter's identity is never revealed to the reported account.
- Limits: 1,000 characters per message, at most 20 messages per day per user to support, a user can reopen a resolved case within 7 days, a blocked bot (403) shows an in-app banner instead.
- **No automatic pause** by report count (the owner's recommendation accepted): staff get a notice when **3 distinct reporters** hit the same target and decide.
- Cost: each message = 1 webhook request + 1 D1 write + 1 bot message.
- Appeals by banned users (they cannot open the app) are an optional later extra (Phase 9).
## 12. Reference data, currencies, prices and branding
- `currencies`, `banks` and `payment_methods` (plus the static wilaya list) are managed by staff with `ref.manage`. Currency and bank logos are added later and stored **in the tables** as small WebP BLOBs (~64 px, a few KB) with a `logo_v` version. `currencies.decimals` defines the scale of every `*_minor` amount in that currency.
- **Currencies**: the base (pricing) currency is the dinar (`app_settings.quote_currency`, code `DZD` pending confirmation); the default market for new users is the euro (`default_currency` = EUR); each user can pick a preferred currency (kept in preferences) that decides which offers they see first.
- **Reference prices are computed from the offers** (no external source). `market_stats` holds, per market, the best price and the median of active offers. A cron (every ~5 min) refreshes only markets whose `changes_log` advanced. The UI shows a reference price only if the market has at least `ref_price_min_offers` (default 5) active offers, otherwise "غير متاح". Manipulation resistance: median instead of average, a minimum count, suspended stores and removed offers excluded; outlier trimming can be added later. The home screen reads `GET /api/prices` (all markets, cached ~60 s); an open market can also compute best/median locally from its snapshot at no cost. Median query (tested): `... ORDER BY price_minor LIMIT 1 OFFSET (SELECT COUNT(*)/2 ...)`.
- **Delivery**: one bundle, `GET /api/ref` = `{v, currencies, banks, payment_methods, logos as base64 data URIs}`. The app keeps it on the device and compares `ref_version` (returned by `GET /api/me`); it downloads the bundle again only when the version changed. Never fetch logos one by one: that would burn the Worker request budget. Estimate: ~40 logos × ~3 KB ≈ 120 KB once per version change per user; if the bundle passes ~300 KB, split logos into a second, lazily loaded bundle.
- Every staff change to a reference row bumps `app_settings.ref_version`. Until a logo exists, show a neutral initials badge.
- **Brand — DinarSwap**: `assets/brand/logo-640.jpg`. Colours measured from the logo: black `#000000`, turquoise `#27F2DF`, white `#FFFFFF`; tokens are in `assets/design-tokens.css`.
  - Dark look = the logo's own look and the default. Follow Telegram's `colorScheme` and `themeParams`; brand colours are the accent layer.
  - Turquoise on black is 14.85:1 and black text on a turquoise button is 14.85:1. Turquoise on white is only 1.41:1 and **fails**: on light surfaces use the darker teal `#087d72` (5.02:1 on white).
  - Presence: green = active, grey = inactive, always paired with a text label (or, for hidden last seen, only the dot); green is not reused for buy/sell.
  - The logo sits in the top bar, which stays black (`--header-bg`) in both light and dark schemes, so the opaque JPG is enough and no transparent version is needed. Also set Telegram's header colour to black (`Telegram.WebApp.setHeaderColor`; VERIFY the API in the current docs). RTL-first layout.
## 13. Client behaviour
1. Start: show the local snapshot immediately (if any) → request `changes?since=cursor` → merge → persist.
2. Filters (bank, currency, wilaya, payment method, amount range, followed stores) run on the device. Filter state is saved in preferences.
3. While visible: refresh every N s (default 10; Phase 6 replaces polling with a WebSocket). Pause when hidden.
4. Preferences: server is the source of truth (`PUT /api/me/prefs`, debounced); device copy is a cache; `CloudStorage` mirror optional.
5. Telegram storage can vanish at any time → rebuild from the server silently.
6. Offer details (fetched on tap) show note, contact links, presence, disclaimer, Follow and Report buttons.
7. Default market: the user's preferred currency (kept in preferences); new users get `app_settings.default_currency` (EUR).

## 14. API (all requests carry `initData`)
- User: `GET /api/me` (account type, limits, `ref_version`) · `PUT /api/me/prefs` · `POST /api/identity/phone` (bot-verified)
- Merchants: `POST/PATCH /api/merchants` (includes `hide_telegram`, `hide_last_seen`) · `PUT /api/merchants/:id/avatar` · `PUT /api/merchants/:id/links` (only while unlocked) · `POST /api/merchants/:id/link-requests` · `PUT/DELETE /api/merchants/:id/follow`
- Offers: `GET /api/markets/:market/snapshot|changes|presence` · `GET /api/offers/:id` · `POST /api/offers` · `PATCH /api/offers/:id` · `POST /api/offers/:id/renew|pause|cancel`
- Other: `GET /api/ref` (versioned reference bundle, §12) · `GET /api/stores/search?number=` (§6) · `GET /api/prices` (reference prices, §12) · `POST /api/reports` · `POST /bot/webhook`
- Staff only (`/api/staff/*`; every route checks exactly one permission, §11): `GET /api/staff/me` (permissions, drives the staff UI) · `GET /api/staff/reports` [reports.view] · `POST /api/staff/reports/:id/assign|resolve` [reports.resolve] · `POST /api/staff/cases/report/:id/messages` [reports.resolve] · `POST /api/staff/cases/link_request/:id/messages` [links.edit] · `POST /api/staff/offers/:id/remove` [offers.remove] · `POST /api/staff/merchants/:id/suspend|restore` [merchants.suspend] · `POST /api/staff/users/:id/restrict|lift` [users.restrict] · `POST /api/staff/users/:id/ban` [users.ban] · `POST /api/staff/users/:id/account-type` [users.set_type] · `GET /api/staff/link-requests`, `POST /api/staff/link-requests/:id/approve|reject` and `PUT /api/staff/merchants/:id/links` [links.edit] · `POST /api/staff/users/:id/reveal-phone` [phone.reveal] · `PUT /api/staff/ref/*` [ref.manage] · `PUT /api/staff/settings/:key` [settings.manage] · `POST /api/staff/invitations` (by account number), `POST /api/staff/members/:id/revoke` and `PUT /api/staff/members/:id/permissions` [staff.manage] (Accept / Decline arrive through `/bot/webhook`) · `GET /api/staff/audit` [audit.view]
## 15. Security & privacy
See `AGENTS.md`. Highlights: server-side `initData` validation per request, ownership checks on every mutation, permission checks from `staff` + `role_permissions` on every `/api/staff/*` route, ban/restriction check on every request, no internal ids or phone numbers in public responses, phone encrypted and hashed with separate secrets, prepared statements, link allowlist, audit log for staff actions.

## 16. Backup & recovery
- D1 Time Travel (7 days on the free plan — VERIFY).
- Daily cron exports SQL and sends it as a file to a private Telegram chat owned by the admin (check the current Bot API file-size limit). The export contains only the encrypted phone values.
- Weekly manual download by the owner.
- Write and test a restore drill in the README before launch.
- No absolute guarantee exists; these layers reduce the risk.

## 17. Phases (tick as you go; one phase at a time)
**Tasks and parallel work.** The owner may run several agent chats at once, each in its **own git worktree and branch** (rules in `AGENTS.md`, "Parallel work"). One chat = one task. Run tasks in parallel only if the table says so; the Phase 0 audit must confirm or correct this table (estimate).

| Task | Phase | Depends on | May run in parallel with |
|---|---|---|---|
| T0 Audit | 0 | none | nothing (run alone) |
| T1 Foundation: schema, `initData`, users, `account_no`, staff check | 1 | T0 | nothing (everything depends on it) |
| T2 Merchants, links, reference data | 2 | T1 | T5, T6 |
| T5 Phone verification and re-link | 7 | T1 | T2, T6 |
| T6 Support center, reports, staff invitations | 8 (first half) | T1 | T2, T5 |
| T3 Offers, snapshot, `market_stats` | 3 | T2 | T6 |
| T4 Mini App client | 4 | T3 API contract | T7 |
| T7 Lifecycle, reminders, presence | 5 | T3 | T4 |
| T8 Backups and hardening | 8 (second half) | all of the above | nothing |
| T9 Realtime (optional) | 6 | T3, T7 | nothing |

Merge in dependency order, run the checks after every merge, and tick the checkboxes below only after the merge (the owner ticks them).

**Phase 0 — Audit (no code changes)**
- [ ] Read the whole template; list its structure, framework, auth, existing tables, commands.
- [ ] Fill "Deviations" (§21) and update the commands and layout in `AGENTS.md`.
- [ ] Confirm current free-tier limits from official pages; note any difference.
- [ ] Ask the owner (in Arabic) for the URL of the owner's GitHub repository, set it as `origin` (the template stays as `upstream`) and push `main`; check that the local secrets file is in `.gitignore`.

**Phase 1 — Foundation**
- [ ] Apply `0001_init.sql` locally (adapt to existing tables; never drop existing data without asking).
- [ ] `initData` validation middleware + tests (valid, tampered, expired).
- [ ] User creation with the account type chosen in the bot chat; 10-digit `account_no` generator (class digit, 8 random digits, Luhn, never prefix 77) + tests; `GET /api/me` (type, limits, `ref_version`) and prefs endpoints.
- [ ] Staff/permission check (`ADMIN_TELEGRAM_ID` bootstrap, per-member `staff_permissions`, `GET /api/staff/me`) and the ban/restriction check on every request.

**Phase 2 — Merchants, links, reference data**
- [ ] Create/edit store (`public_id` from the same generator), avatar upload (client-side resize), links with allowlist, `hide_telegram`, `hide_last_seen`.
- [ ] Links editable until the first offer is published, with a confirmation warning before that publish; locked afterwards; link-change requests (1 per 7 days) and staff endpoints, `audit_log`.
- [ ] Reference data: `currencies`/`banks` tables, staff logo upload (WebP BLOB), versioned `/api/ref` bundle, `ref_version` bump (§12).

**Phase 3 — Offers, snapshot, prices**
- [ ] Create/edit/pause/cancel offers (validation), `changes_log` in the same batch; phone verified before the first publish; links locked on first publish; posting limits (24 h window, active offers, stores) enforced atomically per account type.
- [ ] Snapshot + changes endpoints; cache/invalidate; `EXPLAIN QUERY PLAN` evidence.
- [ ] `market_stats` cron (dirty markets only) and `GET /api/prices`.

**Phase 4 — Mini App client**
- [ ] Market page with the user's preferred currency (default EUR), local filters, bank logo + name, merchant card with type badge, offer details (note, links, disclaimer from `app_settings.disclaimer_ar`, Follow, Report).
- [ ] Reference-price display ("not available" below the minimum offers); presence dot + last-seen text.
- [ ] Share link (`startapp=s<public_id>` for a store, `o<offer id>` for an offer) and search by account number.
- [ ] Local cache + rebuild-from-server path; preferences sync.

**Phase 5 — Lifecycle, presence, bot**
- [ ] Reminder cron, Renew/Delete callbacks, "Edit" deep link to the Mini App.
- [ ] Expiry sweep, 429/403 handling.
- [ ] Throttled presence write via `X-Presence`, presence endpoint with ~120 s cache, server-side enforcement of `hide_last_seen`; record measured writes/day.

**Phase 6 — Realtime (optional)**
- [ ] Durable Object per market + WebSocket Hibernation (changes + presence events); keep polling as fallback.
- [ ] Measure Worker requests and duration against the free limits before enabling by default.

**Phase 7 — Phone verification and re-link**
- [ ] Phone verification through the bot, `phone_enc` + `phone_hash`, re-link rules, `relink_log`, staff reveal with audit.

**Phase 8 — Support center, reports, backups and hardening**
- [ ] Report flow with assignment and resolution; `case_messages` relay (staff-channel notice, bot messages, reply mapping); notice at 3 distinct reporters.
- [ ] Restrictions and bans, staff invitations by account number (pending → active, decline, expiry, revoke) with per-member permissions and presets, audit view.
- [ ] Daily export to Telegram, restore drill, rate limiting on mutating endpoints, final security review.

**Phase 9 — Optional extras (only if the owner asks)**
- [ ] Follow notifications (opt-in digest with caps); appeals by banned users through the bot; an approval step for the merchant type.
## 18. قرارات المالك وما بقي مفتوحاً (على الوكيل أن يسأل بالعربية ولا يخمّن)

### قرارات محسومة (لا يسأل الوكيل عنها)
1. اسم المنصة: **DinarSwap**.
2. عملة التسعير: **الدينار** (`quote_currency`، الرمز DZD بانتظار التأكيد). العملة الافتراضية للسوق: **اليورو EUR**، ويغيّرها المستخدم إلى عملته المفضلة التي تظهر عروضها له أولاً.
3. إخلاء المسؤولية يظهر **عند فتح العرض** فقط، ونصه في `app_settings.disclaimer_ar` يعدّله الفريق.
4. الأدمن الأول يُعيَّن **بمعرّف تيليجرام فقط** (`ADMIN_TELEGRAM_ID`)، وهو يعيّن بقية الفريق ويحدد صلاحيات كل عضو.
5. الحدود: **3 عروض لكل 24 ساعة** لكل نوع حساب (نافذة متحركة من وقت النشر)، و**100 متابعة**.
6. يختار المستخدم **نوع حسابه** (عادي، عامل حر، تاجر) في بداية الدردشة مع البوت.
7. أرقام الحسابات والمتاجر **10 خانات**: يبدأ التاجر بـ**7** والعامل الحر بـ**3** وبقية الأرقام للمستخدم العادي.
8. توثيق الهاتف **قبل نشر أول عرض**.
9. الروابط تُعدَّل قبل نشر أول عرض مع رسالة تحذير، وتُقفل بعده. التغيير بعد ذلك بطلب إلى الفريق (طلب واحد كل 7 أيام افتراضياً).
10. الأسعار المرجعية **تُحسب من العروض نفسها** (أكّد المالك ذلك)، ولا مصدر خارجي.
11. الحضور: **أخضر** للنشط و**رمادي** لغيره، ويستطيع التاجر إخفاء «آخر ظهور». ⚠ لم يؤكد المالك اللون الرمادي ولا الإخفاء بعد؛ على الوكيل أن يسأل قبل المرحلة 4.
12. البلاغات: السجل في قاعدة البيانات، شاشة دعم داخل التطبيق، قناة فريق للتنبيه فقط، والبوت يرحّل المحادثة بين الفريق وصاحب الحساب.
13. أرقام الحسابات والمتاجر التي تبدأ بـ**77** (من 7700000000 إلى 7799999999) محجوزة لاحقاً ولا تُصدر.
14. أعضاء الفريق **لا يحتاجون رقم هاتف**: يرسل الأدمن رقم حساب الشخص فقط، فيصله من البوت طلب قبول، وبعد قبوله يصبح عضواً، ويستطيع الأدمن إلغاءه في أي وقت.
15. يُشارَك المتجر برابط يحمل رقمه، ويُبحث عن المتجر برقمه كما في باينانس.

### توصيات طُبّقت لأن المالك لم يعترض (يمكنه تغييرها)
- كشف رقم الهاتف للأدمن وحده مع تسجيل كل كشف، ولا شارة «رقم موثّق» (كل ناشر موثّق أصلاً).
- العربية فقط الآن. لا إشعارات للمتابعين. لا إيقاف تلقائي بعدد البلاغات، بل تنبيه للفريق عند 3 مبلّغين مختلفين.
- التقييد 7 أيام افتراضياً، والحظر الدائم للأدمن وحده. قوالب الأدوار: أدمن، مشرف، دعم.

### أسئلة ما زالت مفتوحة
1. البيانات الأولية: العملات (غير EUR وDZD)، البنوك (الأسماء)، طرق الدفع، وقائمة الولايات. لا تعطّل المرحلة 0، والفريق يضيف الباقي لاحقاً من لوحة الإدارة، والشعارات لاحقاً.
2. هل الدينار هو **الجزائري** (DZD)؟ إن لم يكن فما رمز العملة؟
3. هل يحق للفريق تغيير نوع حساب المستخدم بعد التسجيل؟ (الافتراضي: نعم، ويبقى الرقم كما هو وتتبع الشارة النوع الحالي.)
4. هل رقم هاتف الأدمن وأعضاء الفريق اختياري؟ (الافتراضي: نعم، لأنهم لا ينشرون عروضاً.)
5. هل نشر منصة كهذه وحفظ أرقام الهواتف مسموح في بلدك، وما التزامات حماية البيانات؟ (قرار قانوني تتحقق منه أنت، وليس الوكيل.)
## 19. Verification checklist (acceptance for each phase)
- [ ] Lint + typecheck + unit tests pass.
- [ ] Migrations apply on a fresh local D1.
- [ ] Every new query has an `EXPLAIN QUERY PLAN` showing an index (SEARCH, not SCAN) and a recorded `rows_read`.
- [ ] Playwright (mocked `window.Telegram.WebApp`, correctly signed test `initData`): open market → filter by bank/wilaya/payment/currency/followed (no network request on filter change) → open offer details (disclaimer, presence, links visible) → follow → create offer → renew → edit → report.
- [ ] Tampered or expired `initData` is rejected; a non-owner cannot modify a store or offer; a merchant cannot edit links after the lock; a non-staff user cannot call `/api/staff/*`.
- [ ] No response to non-staff users ever contains a phone number, `phone_enc`, `phone_hash`, `telegram_id`, `users.id` or `users.account_no`.
- [ ] Account numbers: 10 digits, class digit matches the chosen type (7 / 3 / others), valid Luhn check, unique, never derived from `telegram_id`.
- [ ] Presence: throttled writes (one merchant polling for an hour → at most ~8 writes); a merchant with `hide_last_seen = 1` never receives a level other than 0 or 5 in any response.
- [ ] Reference prices come from `market_stats`, appear only with at least `ref_price_min_offers` active offers, and exclude suspended stores and removed offers.
- [ ] Posting limits: 3 offers in 24 h for every type and the 4th is rejected (also under concurrent requests); cancelled offers still count; `max_active_offers` and `max_stores` are enforced the same way.
- [ ] A banned user's every request is rejected; a `no_publish` user can browse but cannot create, edit or renew offers; re-creating the Telegram account with the same verified phone leads to the same banned user.
- [ ] Each staff route rejects a member who lacks its permission and every staff mutation writes `audit_log`; a member cannot grant a permission they do not hold or modify a member whose permissions include all of theirs; the last `staff.manage` holder cannot be removed.
- [ ] Support relay: a staff message reaches the account owner through the bot; the owner's reply to that bot message appears in the case; the reporter's identity is never shown to the reported account.
- [ ] Account numbers never start with 77 (generator and CHECK); store search: an invalid check digit is rejected without a DB read, unknown numbers and users without a store get the same answer, searches are rate-limited, and a share link `startapp=s<public_id>` opens the store.
- [ ] Staff invitation: the invited user must accept; decline or expiry grants nothing; revoke removes the permissions at once; no phone number is required.
- [ ] Clearing local storage rebuilds the app from the server with no data loss.
- [ ] Estimated daily cost (requests, rows read, rows written) recorded for the phase.
## 20. Approval
Owner: write `APPROVED` and the date here to allow Phase 0 to start: ____________________
APPROVED 02-12-2026
## 21. Deviations (agent fills during Phase 0 and later)
### T0 (Phase 0 audit, 2026-12-03)

- **Paths / المسارات:** `0001_init.sql`, `design-tokens.css`, `logo-640.jpg` and `glossary.md` are at the repository root, not in `migrations/`, `assets/` or `docs/`; `docs/guide-ar.md` does not exist. Owner decision: keep the files where they are until a move into the project folder is requested. / الملفات المذكورة في جذر المستودع، وتبقى كما هي حتى يطلب المالك نقلها.
- **Project location / مكان المشروع:** the Worker project is inside `template/`, not at the repo root. Every `npm`/`wrangler` command therefore runs after `cd template`; `AGENTS.md` §Commands was updated accordingly.
- **Template vs target / القالب مقابل الخطة:** `template/` is a complete e-commerce app with 7 tables (`settings`, `categories`, `banners`, `products`, `customers`, `orders`, `order_items`), cart/checkout/order flows, JWT sessions, an admin cookie login and `ADMIN_IDS`. T1 must replace them with the 24-table listing-only model from the root `0001_init.sql`; `template/drizzle/0000_init.sql` is obsolete and must not be used.
- **Tests / الاختبارات:** the template has no test runner and no Playwright config. Owner decision: add Vitest and Playwright (both free) in T1/T4; `npm test` and `npx playwright test` are not available yet.
- **Observability / السجلات:** `wrangler.jsonc` enables Observability. Since 2026-12-01 the Workers Free plan includes 0.5 GB ingestion/day and 7-day retention, so no paid service is needed.
- **Git:** local `main` and `origin/main` had diverged (local added `APPROVED`, remote had a different commit message). T0 merged `origin/main` into `main`, kept the local `APPROVED` line and pushed `main`. No `upstream` remote was added (owner decision); `origin` is the owner's repository.
- **Presence / الحضور:** `AGENTS.md` said green/red; owner confirmed green/grey and that `hide_last_seen` is final. `AGENTS.md` was corrected; the warning in §18 item 11 is resolved.
- **Currency / العملة:** owner confirmed `DZD` (ISO) as the quote currency; the earlier `DZ` suggestion is rejected, and the seed/`app_settings.quote_currency` stay `DZD`.
- **Status line / سطر الحالة:** the header still says "Status: DRAFT …" although §20 contains `APPROVED 02-12-2026`; left unchanged on purpose (only the owner edits that line).
- **Parallel work / التوازي:** owner decided to serialize T2 → T5 → T6 and keep T4/T7 parallel; the §17 table is left unchanged (only the owner edits it).
- **Free-tier limits / الحدود:** verified on official Cloudflare pages on 2026-12-03. All §3 numbers match: Workers 100k requests/day and 5 cron triggers/account, D1 5M rows read / 100k rows written / 5 GB, KV 100k reads / 1k writes / 1 GB, Durable Objects 100k requests / 13k GB-s. Static asset requests are free and unlimited; D1 Time Travel is 7 days on the free plan.
