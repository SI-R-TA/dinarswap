# docs/ — map of the project files

**One fact lives in one place.** When a decision changes, edit `plan.md` first (and the schema or dictionary if data changes). Never keep two versions of the same rule.

| File | For | Purpose | Source of truth for |
|---|---|---|---|
| `AGENTS.md` (root) | agent | working rules: free-tier limits, security, data, git, parallel work | how to work |
| `plan.md` (root) | owner + agent | goal, scope, architecture, flows, API, phases, decisions, open questions | what to build and what was decided |
| `migrations/0001_init.sql` | agent | database schema and seed data | the database |
| `tables-ar.md` (root) | owner | Arabic dictionary of every table and column | explanation only; update it whenever the schema changes |
| `assets/design-tokens.css`, `assets/brand/logo-640.jpg` | agent | brand colours and logo | visual identity |
| `docs/glossary.md` | agent | English ↔ Arabic terms for the UI and bot messages | wording |
| `docs/guide-ar.md` | owner | step-by-step process: git, prompts per task, push and tags | the owner's workflow |

## What to read for each task (an estimate; the T0 audit may correct it)
Always read `AGENTS.md` first and the section "Deviations" in `plan.md` (§21). Then:

| Task | Read in `plan.md` | Read elsewhere |
|---|---|---|
| T0 Audit | everything | the template's README and source code |
| T1 Foundation | §3–§6, §11 (staff check, restrictions), §14 (`/api/me`, prefs, `/api/staff/me`), §15 | schema: `account_types`, `users`, `identities`, `relink_log`, `user_prefs`, `staff*`, `user_restrictions`, `app_settings` |
| T2 Merchants, links, reference data | §6 (account numbers), §9, §12, §14 | schema: `merchants`, `merchant_links`, `link_change_requests`, `currencies`, `banks`, `payment_methods` |
| T3 Offers, snapshot, prices | §7, §8, §12 (prices), §14 | schema: `offers`, `changes_log`, `market_stats`, `account_types`; `AGENTS.md` data rules |
| T4 Mini App client | §7, §9, §10, §12 (branding), §13, §14 | `assets/design-tokens.css`, logo, `docs/glossary.md` |
| T5 Phone verification and re-link | §6, §15 | schema: `users`, `identities`, `relink_log`, `user_restrictions` |
| T6 Support center, reports, staff invitations | §9 (reports, link requests), §11, §14 (staff routes) | schema: `reports`, `case_messages`, `link_change_requests`, `staff*`, `user_restrictions`, `audit_log` |
| T7 Lifecycle, reminders, presence | §8, §10, §13 | schema: `offers`, `merchants.last_active_at` |
| T8 Backups and hardening | §15, §16, §19 | everything touched so far |
| T9 Realtime (optional) | §3, §4, §7, §10 | measured numbers from earlier tasks |

## Keeping the docs healthy
- Schema change → update `migrations/0001_init.sql` **and** `tables-ar.md` in the same change (the owner approves schema changes).
- New user-visible wording → add the term to `docs/glossary.md`.
- Never leave a contradiction between `plan.md` and `AGENTS.md`: stop and ask the owner.
