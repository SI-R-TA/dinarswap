# AGENTS.md — P2P Telegram Mini App (Cloudflare, free tier)

## What this project is
A Binance-P2P-style marketplace that runs **only inside Telegram** as a Mini App.
Merchants ("stores") publish buy/sell offers; users filter offers and **contact merchants directly**; the bot sends reminders and notifications.
The platform is **listing-only**: it is not a party to any transaction, holds no funds and gives no guarantee. Do **not** build escrow, deals/orders, quantity reservation, payments, or deal-based ratings.
Base template: `github.com/motalim-ai/free-web-telegram-pwa` (Cloudflare Workers + D1 + KV store template).
**Read `plan.md` before doing any work.** If this file and `plan.md` disagree, stop and ask the owner.

## Hard constraints
- **Free plans only.** Never add a paid service or a dependency that needs one.
- Free-tier numbers (VERIFY on the official pricing pages before relying on them; they change):
  Workers 100k requests/day · D1 5M rows read/day, 100k rows written/day, 5 GB · KV 100k reads/day, 1k writes/day · Durable Objects 100k requests/day, 13k GB-s/day.
  When a limit is exceeded, operations fail until reset (00:00 UTC) — treat the limits as hard walls.
- Every feature description (commit/PR) must state its cost: Worker requests, D1 rows read, D1 rows written.
- Telegram bot rate limits: ~1 message/s per chat, ~30 messages/s overall. Handle HTTP 429 using `retry_after`. Bots can message users at no cost; only the rate is limited.

## Architecture rules
- D1 is the single source of truth (users, merchants, offers, reports, preferences). Anything on the device is a **cache**.
- Offers are served as a compact **snapshot + deltas** (see `plan.md` §7). Filtering (bank, currency, wilaya, payment method, amount) runs **on the device**. The server re-validates offer status and expiry whenever offer details are fetched.
- Never call D1 per keystroke, per filter change, or per button tap in a stepper. Editing happens in the Mini App with local state and **one** submit.
- Poll only while the page is visible, at the interval defined in `plan.md`. Realtime (Durable Objects) is a later phase and must stay optional.

## Security rules
- Validate `initData` **server-side on every request**: HMAC with the bot token, and reject stale `auth_date`. Never trust `initDataUnsafe` or any user id sent by the client. No JWT and no payment providers in this project.
- Check ownership in the Worker for every mutation (merchant → `owner_user_id`; offer → merchant owner).
- Never expose `telegram_id`, internal `users.id` or phone numbers in public responses. Use `merchants.public_id`.
- Phone numbers are saved but **never shown** to other users: store `phone_enc` (AES-GCM, key in a Worker secret) and `phone_hash` (HMAC-SHA256, a different secret). Never include either, or the plain number, in any public/profile response or log. Decrypt only inside a support-only endpoint and write an `audit_log` row for every reveal. SQL exports contain only the encrypted value.
- Staff authorization (RBAC): a user is staff only if they have a `staff` row; each `/api/staff/*` route checks exactly one permission in that member's `staff_permissions` (roles are only presets; see `plan.md` §11). The first admin is bootstrapped from the secret `ADMIN_TELEGRAM_ID`; every other member is appointed by invitation (the admin sends only the person's `account_no`, the bot asks the person to Accept/Decline, `staff.status` goes pending -> active, the admin can revoke at any time, no phone number needed). Nobody can grant a permission they do not hold, nobody can modify or restrict a member whose permissions include all of theirs, and the last holder of `staff.manage` can never be removed or reduced. Every staff mutation writes `audit_log`.
- Bans and restrictions: read `users.status` (`active`/`restricted`/`banned`) in the same query as the identity lookup on every request, with no extra query. `banned` is rejected everywhere; `restricted` is resolved through `user_restrictions` (`no_publish`, `no_report`).
- Merchants cannot edit or hide contact links once `merchants.links_locked = 1`; only staff with `links.edit` can (directly or by approving a `link_change_requests` row).
- Support conversations are recorded in `case_messages`; the bot only relays them (staff write in the app, the user replies to the bot message). Never reveal a reporter's identity to the reported account.
- Secrets: `wrangler secret put` only. Never commit tokens. `.dev.vars` is gitignored.
- External links: `https` only + domain allowlist; open with `Telegram.WebApp.openLink`.
- SQL: prepared statements only. Dynamic column/sort names come from an allowlist, never from input.

## Data rules
- Money = integer minor units. Time = epoch seconds (UTC) integers. Booleans = 0/1.
- Partial-index `WHERE` clauses must be constant: no bound parameters, no `now()`; otherwise SQLite will not use the index.
- For every new query run `EXPLAIN QUERY PLAN` and check `rows_read` in the D1 result meta. No full scans on `offers`.
- `offers.amount_minor` is edited only by the merchant. Validate `min_limit <= max_limit <= amount` and `price > 0` in the Worker on every write.
- Posting limits come from `account_types` (via `users.account_type_id`) and are enforced atomically in the same statement that inserts the offer (`INSERT ... SELECT ... WHERE (SELECT COUNT(*) ...) < limit`) over a rolling window of `post_limit_window_hours`. Cancelled offers still count; renewals do not. No separate counter table. Same pattern for `max_active_offers` and `max_stores`.
- Account numbers: `users.account_no` (private) and `merchants.public_id` (public) are 10-digit numbers: digit 1 from `account_types.id_first_digits` (7 merchant, 3 freelancer, 1/2/4/5/6/8/9 regular), digits 2-9 random, digit 10 a Luhn check; the prefix 77 (7700000000-7799999999) is reserved and never issued (the generator skips it and the schema CHECKs it). Store search by number validates the Luhn digit first, returns only a store card, gives the same answer for unknown numbers and for users without a store, never accepts `account_no`, and is rate-limited (`store_search_per_hour`). Share links carry `public_id` (`startapp=s<public_id>`). Generate with `crypto.getRandomValues`, unique with retry, never derived from `telegram_id`. The class is fixed at creation; the badge reads the current type.
- Reference prices come from `market_stats` (computed from the offers by a cron for changed markets only), shown only above `ref_price_min_offers`; never from an external source. Default market currency is `app_settings.default_currency` (EUR); the user's preferred currency lives in preferences.
- Every offer mutation writes its `changes_log` row in the **same** `db.batch`. Presence is never written to `changes_log`.
- Presence: only merchants have it. Write `merchants.last_active_at` with a conditional `UPDATE` at most once per ~8 minutes per merchant, piggybacked on the existing poll (`X-Presence: 1`), never per heartbeat and never for buyers. Send presence as one small integer level per merchant (see `plan.md` §10). A merchant with `hide_last_seen = 1` only ever gets level 0 (active) or 5 (hidden); never send their real bucket.
- Follows: update `follows` and `merchants.followers_count` in the same batch; the "followed stores" filter runs on the device. No follower notifications unless the owner approves Phase 9.
- Migrations: forward-only, numbered files in `/migrations`. Never edit an applied migration.

## Client rules
- Mini App is RTL-first (Arabic default); keep strings in a dictionary so other languages can be added.
- Colours come from `assets/design-tokens.css` (brand: black `#000000`, turquoise `#27F2DF`, white). Never put turquoise text on a light background (use `--accent-on-light`). Follow Telegram's `colorScheme`/`themeParams`. Presence green/grey is always paired with a text label and never reused for buy/sell.
- Local copy: `DeviceStorage`/`localStorage` = cache only. `CloudStorage` (Telegram cloud, per user per bot: ≤1024 keys, key ≤128 chars, value ≤4096 chars) is an optional mirror of small preferences/drafts. Never store secrets there.
- Reference data (currencies, banks, payment methods) lives in D1, is managed by staff with `ref.manage`, and reaches the app as ONE versioned bundle (`GET /api/ref`) with logos inlined as small base64 WebP. Re-download it only when `ref_version` changes. Never fetch logos one by one. Wilayas stay a static JSON list.
- Telegram storage may be cleared at any time: the app must rebuild itself from the server.

## Workflow
1. Work on **one task at a time** from `plan.md` §17 (a task is a phase or half a phase). Do not start another task without the owner's OK; tasks run in parallel only in separate worktrees (see "Parallel work").
2. Before coding a phase, write a short task list. If the repo differs from what `plan.md` assumes, record it under "Deviations" in `plan.md` and ask.
3. Smallest possible change; one commit per task; tick the checkbox in `plan.md`.
4. **Verify before saying "done"**: lint/typecheck, unit tests, apply migrations to a local D1, run the Playwright flows listed in `plan.md` §19. Report evidence (commands and results). If something cannot be verified, say so plainly.
5. For parallel tasks use separate git worktrees so work does not collide.
6. Do not guess business rules (moderation, fees, limits, legal wording): see the open questions in `plan.md` §18 and ask the owner.
7. **Ask the owner every question in Arabic.** Code, identifiers and commit messages stay in English.
8. The UI must show the Arabic listing-only disclaimer on every offer-details screen (text from `app_settings.disclaimer_ar`) and a Report button on every offer and store.

## Git conventions
Git does not save anything by itself: files stay uncommitted until someone runs `git commit`. So the agent commits its own work.
- Start every task on its own branch: `git switch -c task/<id>-<short-name>` (for example `task/T1-foundation`). In a parallel worktree the branch already exists.
- Commit small, logical steps. Every message has an **English title and its Arabic translation** (same meaning, same task id):
  line 1 = `T<id>: <short English summary>` (at most ~70 characters), then a blank line, then line 3 = `T<id>: <الترجمة العربية للعنوان>`.
  Example:
  ```
  T1: add initData validation middleware

  T1: إضافة وسيط التحقق من initData
  ```
- Commit only after the checks for that step pass. Never commit secrets (`.dev.vars` or any token). Never force-push and never rewrite history.
- **Remote.** If `origin` is not the owner's own repository, ask for its URL **in Arabic** (once, during T0), keep the template as `upstream`, set `origin`, and push `main` (if the local default branch is not called `main`, rename it with `git branch -M main` first). Never ask for or handle passwords or tokens; if a push fails because of authentication, tell the owner in Arabic to sign in to GitHub on their machine and retry.
- **After finishing a task**: push the task branch (`git push -u origin task/<id>-<name>`) and send the report. Merge into `main` **only after the owner writes «اعتمد T<id>»** in the chat. Then: merge, create the tag `T<id>` (annotated; English title plus Arabic translation) and push, then delete the merged branch.
  `git switch main && git merge task/T1-foundation` · `git tag -a T1 -m "T1: foundation" -m "T1: الأساس"` · `git push origin main --follow-tags`
- In parallel worktrees the task agents only push their own branch; the owner (or one integrator chat in the main folder) merges, in dependency order.
- If the work is interrupted, leave the branch in a consistent state and say in the report what is unfinished.

## Parallel work (git worktrees)
The owner may run several chats at once. To avoid collisions:
- One chat = one task from `plan.md` §17 = one branch `task/<id>-<name>` in its **own worktree folder** next to the main one (`../dinarswap-bot-<id>`). Never work inside the main folder.
- Touch only the files of your task. Prefer adding new files over editing shared ones (router/entry file, `package.json` and lockfile, `wrangler` config, shared types, the i18n dictionary). If a shared file must change, keep the edit minimal and list it in your final report.
- Do **not** edit `plan.md` checkboxes or `AGENTS.md` in a task branch; the owner ticks boxes after merging. Put deviations and open questions in your final report.
- Do **not** create migration files. The schema is `0001_init.sql` at the repository root; if it needs a change, stop and ask the owner so changes are applied one at a time.
- Local setup in a new worktree: copy `.dev.vars` from the main folder (it is gitignored), run `npm install`, and start `wrangler dev` on a port different from the other worktrees. Local D1 state is per worktree.
- Before finishing: merge or rebase the latest `main` into your branch, run the verification steps, commit. Do not merge into `main` yourself unless the owner asks.
- Final report (in Arabic for the owner): what changed, files touched, commands run with results, shared files touched, open questions.

## Repository layout (this repository is `dinarswap-bot`)
The Worker project (bot + Mini App API + static app) lives in `template/`. The plan, rules and brand/dictionary files stay at the repository root; the owner may later ask to move them into the project folder.
```
dinarswap-bot/
├─ AGENTS.md                  working rules (this file)
├─ plan.md                    approved plan; deviations recorded in §21
├─ tables-ar.md               Arabic data dictionary (for the owner)
├─ glossary.md                EN↔AR terms (at the root, not docs/)
├─ README.md                  docs map + per-task reading list
├─ docs/                      template's original stages 1-idea.md … 5-deploy.md (guide-ar.md not present yet)
├─ 0001_init.sql              canonical 24-table schema + seed (at the root, NOT migrations/)
├─ design-tokens.css          brand tokens (at the root, NOT assets/)
├─ logo-640.jpg               brand logo (at the root, NOT assets/brand/)
├─ .gitignore                 ignores .dev.vars, .wrangler, node_modules, dist, projects/
└─ template/                  Cloudflare Worker project (all npm/wrangler commands run here)
   ├─ wrangler.jsonc, package.json, package-lock.json, vite.config.ts, tsconfig*.json, drizzle.config.ts, index.html
   ├─ src/worker/             index.ts, auth.ts, env.ts, telegram.ts, images.ts, imageKeys.ts, db/schema.ts, routes/{store,admin,bot}.ts
   ├─ src/client/             App.tsx, main.tsx, state.tsx, types.ts, lib/*, components/*, shop/*, admin/*
   ├─ drizzle/0000_init.sql   obsolete e-commerce schema (do NOT use; replaced by root 0001_init.sql in T1)
   ├─ seed/seed.sql           template demo data (to be replaced for DinarSwap)
   ├─ public/                 sw.js, _headers, favicon.svg, icons/, demo/, brand/
   └─ scripts/                setup, init-local, dev-vars, bot-check, bot:setup, secrets:push, pwa-icons, demo-art, brand-art
```
T0 audit confirmed this layout. Older references to `migrations/`, `assets/` or `docs/guide-ar.md` mean the files listed above until the owner approves a move.

## Commands (T0 audit: run all of them inside `template/`)
```
cd template
npm install
npm run setup                 # .dev.vars + local DB (template demo data)
npm run dev                   # local app at http://localhost:5174
npm run typecheck             # tsc -b
npm run build                 # tsc -b && vite build
npm run deploy                # build + wrangler deploy
npm run db:migrate:local      # wrangler d1 migrations apply DB --local
npm run db:migrate:remote
npm run db:seed:local
npm run db:seed:remote
npm run bot:check
npm run bot:setup -- https://<worker>.<account>.workers.dev
npm run secrets:push
npx wrangler d1 execute DB --local --command "EXPLAIN QUERY PLAN <query>"
npm test                      # to be added in T1 (Vitest)
npx playwright test           # to be added in T4 (Playwright)
```
`wrangler.jsonc` still has zero placeholders for the D1/KV ids and the Worker name `my-app`; fill them from the owner's Cloudflare account before deploy.

## Do not
- Poll faster than `plan.md` allows, or add background loops that burn Worker requests.
- Store images beyond the avatar spec, log secrets or phone numbers, or use local storage for security decisions.
- Rename or restructure existing template files without recording it in `plan.md`.