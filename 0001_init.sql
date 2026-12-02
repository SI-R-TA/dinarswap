-- 0001_init.sql — P2P Telegram Mini App (Cloudflare D1 / SQLite) — 24 tables
-- Listing-only platform: no deals, no escrow, no payments.
-- Conventions: money = integer minor units, time = epoch seconds (UTC), booleans = 0/1.
-- Partial-index WHERE clauses are constant on purpose (no bound params, no now()).
-- VERIFY foreign-key enforcement behaviour in the current D1 docs before relying on it.

-- ───────── Account types and limits ─────────
-- Three kinds of account: regular user (mostly buys), freelancer (earns online), merchant (high activity).
-- Limits live here so staff can change them without a deploy.
CREATE TABLE account_types (
  id                 INTEGER PRIMARY KEY,
  code               TEXT NOT NULL UNIQUE,                  -- 'user','freelancer','merchant'
  name_ar            TEXT NOT NULL,
  name_en            TEXT,
  max_offers_per_day INTEGER NOT NULL DEFAULT 3 CHECK (max_offers_per_day >= 0),  -- rolling window = app_settings.post_limit_window_hours
  max_active_offers  INTEGER NOT NULL DEFAULT 3 CHECK (max_active_offers >= 0),
  max_stores         INTEGER NOT NULL DEFAULT 1 CHECK (max_stores >= 0),
  max_follows        INTEGER NOT NULL DEFAULT 100 CHECK (max_follows >= 0),
  id_first_digits    TEXT NOT NULL,                         -- allowed first digit(s) of account / store numbers of this class: merchant '7', freelancer '3', user '1245689'
  active             INTEGER NOT NULL DEFAULT 1,
  sort               INTEGER NOT NULL DEFAULT 0
);

-- ───────── Identity ─────────
CREATE TABLE users (
  id          INTEGER PRIMARY KEY AUTOINCREMENT,
  phone_hash  TEXT UNIQUE,     -- HMAC-SHA256(E.164 phone, secret A): matching / re-link only
  phone_enc   TEXT,            -- AES-GCM(phone, key = secret B), base64(iv||ciphertext). NEVER in any public or profile response.
                               -- Decrypted only by a support-only endpoint, and every reveal writes an audit_log row.
  status      TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active','restricted','banned')),
                               -- read on EVERY request together with the identity lookup (no extra query).
                               -- restricted = limited by user_restrictions (e.g. no_publish); banned = blocked entirely.
  restricted_until INTEGER,    -- NULL = no expiry; once passed the Worker treats the user as active and clears the flag lazily
  account_type_id INTEGER NOT NULL DEFAULT 1 REFERENCES account_types(id),   -- posting/store/follow limits come from here
  account_no INTEGER NOT NULL UNIQUE CHECK (account_no BETWEEN 1000000000 AND 9999999999 AND account_no NOT BETWEEN 7700000000 AND 7799999999),   -- prefix 77 is reserved, never issued
                               -- PRIVATE 10-digit number (shown to the user and staff only): digit 1 = class, digits 2-9 random, digit 10 = Luhn check.
                               -- The class is fixed when issued; the badge always reads the CURRENT type from account_type_id.
  created_at  INTEGER NOT NULL
);

-- One internal user can have several Telegram ids over time (account deleted and re-created).
CREATE TABLE identities (
  telegram_id INTEGER PRIMARY KEY,
  user_id     INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  first_seen  INTEGER NOT NULL,
  last_seen   INTEGER NOT NULL
);
CREATE INDEX idx_identities_user ON identities(user_id);

CREATE TABLE relink_log (
  id              INTEGER PRIMARY KEY AUTOINCREMENT,
  user_id         INTEGER NOT NULL REFERENCES users(id),
  old_telegram_id INTEGER,
  new_telegram_id INTEGER NOT NULL,
  at              INTEGER NOT NULL
);

-- Server-side backup of preferences (the device copy is only a cache).
CREATE TABLE user_prefs (
  user_id    INTEGER PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
  prefs      TEXT NOT NULL CHECK (length(prefs) <= 4096),   -- JSON
  updated_at INTEGER NOT NULL
);

-- ───────── Reference data (managed by staff with ref.manage; delivered to the app as ONE versioned bundle with logos inlined as base64) ─────────
-- Wilayas are a static JSON list; offers.wilaya_id points into it.
CREATE TABLE currencies (
  code      TEXT PRIMARY KEY,                       -- 'EUR','USD','USDT'
  name_ar   TEXT NOT NULL,
  name_en   TEXT,
  symbol    TEXT,
  decimals  INTEGER NOT NULL DEFAULT 2 CHECK (decimals BETWEEN 0 AND 8),  -- scale of *_minor amounts in this currency
  logo      BLOB,                                   -- small WebP (~64px, a few KB); added later by staff
  logo_v    INTEGER NOT NULL DEFAULT 0,
  active    INTEGER NOT NULL DEFAULT 1,
  sort      INTEGER NOT NULL DEFAULT 0
);

CREATE TABLE banks (
  id       INTEGER PRIMARY KEY,
  name     TEXT NOT NULL,
  currency TEXT NOT NULL REFERENCES currencies(code),   -- one row per (bank, currency) pair
  logo     BLOB,                                         -- small WebP (~64px, a few KB); added later by staff
  logo_v   INTEGER NOT NULL DEFAULT 0,
  active   INTEGER NOT NULL DEFAULT 1,
  sort     INTEGER NOT NULL DEFAULT 0,
  UNIQUE (name, currency)
);

CREATE TABLE payment_methods (
  id       INTEGER PRIMARY KEY,
  bit      INTEGER NOT NULL UNIQUE CHECK (bit BETWEEN 0 AND 30),  -- position in offers.pay_mask
  code     TEXT NOT NULL UNIQUE,
  label_ar TEXT NOT NULL,
  label_en TEXT,
  active   INTEGER NOT NULL DEFAULT 1
);

-- ───────── Merchants (stores) ─────────
CREATE TABLE merchants (
  id               INTEGER PRIMARY KEY AUTOINCREMENT,
  public_id        INTEGER NOT NULL UNIQUE CHECK (public_id BETWEEN 1000000000 AND 9999999999 AND public_id NOT BETWEEN 7700000000 AND 7799999999),   -- prefix 77 is reserved, never issued;  -- PUBLIC 10-digit store number, same scheme as users.account_no (class of the owner's type at creation)
  owner_user_id    INTEGER NOT NULL REFERENCES users(id),   -- NOT unique: one account may own several stores
  name             TEXT NOT NULL CHECK (length(name) BETWEEN 2 AND 40),
  bio              TEXT CHECK (bio IS NULL OR length(bio) <= 500),
  avatar           BLOB,                            -- ~128px WebP, a few KB
  avatar_v         INTEGER NOT NULL DEFAULT 0,      -- bump on change; used in the cacheable URL
  hide_telegram    INTEGER NOT NULL DEFAULT 0,      -- hides ONLY the Telegram handle
  hide_last_seen   INTEGER NOT NULL DEFAULT 0,      -- 1 = never reveal the last-seen bucket (server returns only 'active' or 'hidden')
  links_locked     INTEGER NOT NULL DEFAULT 0,      -- set to 1 when the first offer is published; afterwards only support can edit links
  followers_count  INTEGER NOT NULL DEFAULT 0,      -- denormalised; updated in the same batch as follows writes
  last_active_at   INTEGER,                         -- presence; written at most once per ~8 min per merchant (throttled)
  status           TEXT NOT NULL DEFAULT 'active' CHECK (status IN ('active','suspended')),
  created_at       INTEGER NOT NULL
);
CREATE INDEX idx_merchants_owner ON merchants(owner_user_id);

-- Contact links are ALWAYS visible (no visible flag). Merchants cannot edit them once links_locked = 1.
CREATE TABLE merchant_links (
  id          INTEGER PRIMARY KEY AUTOINCREMENT,
  merchant_id INTEGER NOT NULL REFERENCES merchants(id) ON DELETE CASCADE,
  kind        TEXT NOT NULL,                        -- 'whatsapp','instagram','facebook','telegram', ...
  url         TEXT NOT NULL,                        -- https only; domain allowlist enforced in the Worker
  rank        INTEGER NOT NULL DEFAULT 0,           -- preferred contact order
  created_at  INTEGER NOT NULL
);
CREATE INDEX idx_links_merchant ON merchant_links(merchant_id, rank);

-- A merchant asks support to change a link after the lock.
CREATE TABLE link_change_requests (
  id                  INTEGER PRIMARY KEY AUTOINCREMENT,
  merchant_id         INTEGER NOT NULL REFERENCES merchants(id) ON DELETE CASCADE,
  requester_user_id   INTEGER NOT NULL REFERENCES users(id),
  link_id             INTEGER REFERENCES merchant_links(id),      -- NULL = request to add a new link
  kind                TEXT NOT NULL,
  new_url             TEXT,                                        -- NULL = request to remove
  reason              TEXT CHECK (reason IS NULL OR length(reason) <= 300),
  status              TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open','approved','rejected')),
  reviewed_by_user_id INTEGER REFERENCES users(id),
  reviewed_at         INTEGER,
  created_at          INTEGER NOT NULL
);
CREATE INDEX idx_linkreq_open ON link_change_requests(created_at) WHERE status = 'open';

-- A buyer follows a store.
CREATE TABLE follows (
  user_id     INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  merchant_id INTEGER NOT NULL REFERENCES merchants(id) ON DELETE CASCADE,
  notify      INTEGER NOT NULL DEFAULT 0,           -- opt-in bot notifications (later phase)
  created_at  INTEGER NOT NULL,
  PRIMARY KEY (user_id, merchant_id)
);
CREATE INDEX idx_follows_merchant ON follows(merchant_id);

-- ───────── Offers ─────────
CREATE TABLE offers (
  id               INTEGER PRIMARY KEY AUTOINCREMENT,
  merchant_id      INTEGER NOT NULL REFERENCES merchants(id),
  side             INTEGER NOT NULL CHECK (side IN (0,1)),         -- 0 = buy, 1 = sell
  currency         TEXT NOT NULL REFERENCES currencies(code),
  bank_id          INTEGER REFERENCES banks(id),
  price_minor      INTEGER NOT NULL CHECK (price_minor > 0),
  amount_minor     INTEGER NOT NULL CHECK (amount_minor > 0),      -- quantity currently available; edited only by the merchant
  min_limit_minor  INTEGER NOT NULL DEFAULT 0,
  max_limit_minor  INTEGER NOT NULL,                               -- Worker also validates max <= amount
  wilaya_id        INTEGER,                                         -- NULL = not location specific
  pay_mask         INTEGER NOT NULL DEFAULT 0,                      -- bit i = payment_methods.bit i
  note             TEXT CHECK (note IS NULL OR length(note) <= 300),-- terms, contact hours
  status           TEXT NOT NULL DEFAULT 'active'
                   CHECK (status IN ('active','paused','expired','cancelled')),
  expires_at       INTEGER NOT NULL,
  reminded_at      INTEGER,
  renewals         INTEGER NOT NULL DEFAULT 0,
  created_at       INTEGER NOT NULL,
  updated_at       INTEGER NOT NULL,
  CHECK (min_limit_minor <= max_limit_minor)
);
-- Market browsing: WHERE currency=? AND side=? AND status='active' ORDER BY price_minor
CREATE INDEX idx_offers_browse   ON offers(currency, side, price_minor) WHERE status = 'active';
-- Reminder / expiry sweeps (compare expires_at to a bound value in the query, not in the index)
CREATE INDEX idx_offers_expiry   ON offers(expires_at)                  WHERE status = 'active';
CREATE INDEX idx_offers_merchant ON offers(merchant_id, status);
-- Daily posting limit: count a user's offers created inside the rolling window (reads at most `limit` rows)
CREATE INDEX idx_offers_merchant_created ON offers(merchant_id, created_at);

-- ───────── Change log (drives snapshot deltas; offers only — presence is NOT logged here) ─────────
CREATE TABLE changes_log (
  id         INTEGER PRIMARY KEY AUTOINCREMENT,     -- global, monotonic cursor
  market     TEXT NOT NULL,                         -- e.g. 'EUR:1' (currency:side)
  offer_id   INTEGER NOT NULL,
  action     TEXT NOT NULL CHECK (action IN ('upsert','remove')),
  at         INTEGER NOT NULL
);
CREATE INDEX idx_changes_market ON changes_log(market, id);

-- ───────── Reference prices computed from the offers themselves ─────────
-- Refreshed by a cron (about every 5 min) only for markets whose changes_log advanced.
-- Shown only when offers_count >= app_settings.ref_price_min_offers, otherwise the UI says "not available".
CREATE TABLE market_stats (
  market             TEXT PRIMARY KEY,               -- 'EUR:1' (currency:side)
  best_price_minor   INTEGER,                        -- lowest price for sell offers (side 1), highest for buy offers (side 0)
  median_price_minor INTEGER,
  offers_count       INTEGER NOT NULL DEFAULT 0,
  updated_at         INTEGER NOT NULL
);

-- ───────── Reports (abuse / scam / wrong price) ─────────
CREATE TABLE reports (
  id               INTEGER PRIMARY KEY AUTOINCREMENT,
  reporter_user_id INTEGER NOT NULL REFERENCES users(id),
  target_type      TEXT NOT NULL CHECK (target_type IN ('offer','merchant')),
  target_id        INTEGER NOT NULL,
  reason           TEXT NOT NULL CHECK (reason IN ('scam','wrong_price','abusive','other')),
  details          TEXT CHECK (details IS NULL OR length(details) <= 300),
  status           TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open','reviewed','dismissed','actioned')),
  assigned_to_user_id INTEGER REFERENCES users(id),     -- staff member handling the complaint
  resolved_by_user_id INTEGER REFERENCES users(id),
  resolved_at      INTEGER,
  resolution       TEXT CHECK (resolution IS NULL OR length(resolution) <= 300),
  created_at       INTEGER NOT NULL,
  UNIQUE (reporter_user_id, target_type, target_id)   -- one report per user per target
);
CREATE INDEX idx_reports_open ON reports(created_at) WHERE status = 'open';

-- Support conversations. The record lives here; the bot only relays messages (staff writes in the app -> bot message to the
-- account owner; the owner replies to that bot message -> stored here and shown to staff).
CREATE TABLE case_messages (
  id            INTEGER PRIMARY KEY AUTOINCREMENT,
  case_type     TEXT NOT NULL CHECK (case_type IN ('report','link_request')),
  case_id       INTEGER NOT NULL,
  user_id       INTEGER NOT NULL REFERENCES users(id),   -- the non-staff participant of this thread (reporter, or the account staff contacted)
  from_side     TEXT NOT NULL CHECK (from_side IN ('user','staff')),
  staff_user_id INTEGER REFERENCES users(id),            -- set when from_side = 'staff'
  body          TEXT NOT NULL CHECK (length(body) BETWEEN 1 AND 1000),
  tg_message_id INTEGER,                                 -- Telegram id of the bot message, used to map a user's reply back to the case
  created_at    INTEGER NOT NULL
);
CREATE INDEX idx_case_thread ON case_messages(case_type, case_id, user_id, id);
CREATE INDEX idx_case_tgmsg  ON case_messages(user_id, tg_message_id) WHERE tg_message_id IS NOT NULL;

-- ───────── Audit log (staff actions) ─────────
-- Who may do what is defined by staff / roles / role_permissions below. The first admin is bootstrapped from the Worker secret ADMIN_TELEGRAM_ID; the admin appoints the others and sets their permissions.
CREATE TABLE audit_log (
  id            INTEGER PRIMARY KEY AUTOINCREMENT,
  actor_user_id INTEGER NOT NULL REFERENCES users(id),
  action        TEXT NOT NULL,                      -- 'link_edit','link_request_approve','phone_reveal','suspend','restore', ...
  target_type   TEXT NOT NULL,
  target_id     INTEGER NOT NULL,
  details       TEXT CHECK (details IS NULL OR length(details) <= 300),
  at            INTEGER NOT NULL
);
CREATE INDEX idx_audit_target ON audit_log(target_type, target_id);


-- ───────── Staff, roles and permissions (RBAC) ─────────
-- Permission codes are a fixed list in code (see plan.md §11). roles/role_permissions are only PRESETS (templates);
-- the permissions actually enforced live per member in staff_permissions and are chosen by the admin.
CREATE TABLE roles (
  id      INTEGER PRIMARY KEY,
  code    TEXT NOT NULL UNIQUE,              -- 'admin','moderator','support'
  name_ar TEXT NOT NULL,
  name_en TEXT
);

CREATE TABLE role_permissions (
  role_id    INTEGER NOT NULL REFERENCES roles(id) ON DELETE CASCADE,
  permission TEXT NOT NULL,                  -- e.g. 'users.ban'
  PRIMARY KEY (role_id, permission)
);

-- Staff are normal users appointed BY INVITATION: the admin enters only the person's account_no and the permissions,
-- the bot sends the person an invitation with Accept / Decline, and the member becomes active only after accepting.
-- Staff need no phone number. The admin can revoke at any time; revoking removes the member's permissions immediately.
CREATE TABLE staff (
  user_id             INTEGER PRIMARY KEY REFERENCES users(id),
  role_id             INTEGER REFERENCES roles(id),            -- preset label only; real permissions are in staff_permissions
  status              TEXT NOT NULL DEFAULT 'pending' CHECK (status IN ('pending','active','revoked')),
  invited_by_user_id  INTEGER REFERENCES users(id),
  invited_at          INTEGER NOT NULL,                        -- pending invitations expire after app_settings.staff_invite_ttl_hours
  accepted_at         INTEGER,
  revoked_at          INTEGER,
  revoked_by_user_id  INTEGER REFERENCES users(id)
);

-- Actual permissions of each staff member (copied from a preset when the member is created, then adjustable by the admin).
CREATE TABLE staff_permissions (
  user_id    INTEGER NOT NULL REFERENCES staff(user_id) ON DELETE CASCADE,
  permission TEXT NOT NULL,
  PRIMARY KEY (user_id, permission)
);

-- History of restrictions and bans (users.status is the fast flag; this table keeps who/why/until when).
CREATE TABLE user_restrictions (
  id                 INTEGER PRIMARY KEY AUTOINCREMENT,
  user_id            INTEGER NOT NULL REFERENCES users(id),
  type               TEXT NOT NULL CHECK (type IN ('ban','no_publish','no_report')),
  reason             TEXT NOT NULL CHECK (length(reason) <= 300),
  created_by_user_id INTEGER NOT NULL REFERENCES users(id),
  created_at         INTEGER NOT NULL,
  expires_at         INTEGER,                -- NULL = permanent
  revoked_at         INTEGER,
  revoked_by_user_id INTEGER REFERENCES users(id)
);
CREATE INDEX idx_restrictions_user   ON user_restrictions(user_id);
CREATE INDEX idx_restrictions_active ON user_restrictions(user_id) WHERE revoked_at IS NULL;

-- Settings editable by staff with settings.manage (so limits can change without a deploy).
CREATE TABLE app_settings (
  key                TEXT PRIMARY KEY,
  value              TEXT NOT NULL,
  updated_by_user_id INTEGER REFERENCES users(id),
  updated_at         INTEGER NOT NULL
);

-- ───────── Seed ─────────
-- Currencies known so far (the owner supplies the rest). DZD is the base (pricing) currency; EUR is the default market.
-- 'DZD' = Algerian dinar is an ASSUMPTION to confirm (plan.md §18).
INSERT INTO currencies (code, name_ar, name_en, symbol, decimals, sort) VALUES
  ('DZD','دينار جزائري','Algerian dinar','DA',2,0),
  ('EUR','يورو','Euro','€',2,1);

-- Account types: the owner decided 3 offers per rolling 24 h for EVERY type and 100 follows; stores = 1 for now (placeholder).
INSERT INTO account_types (id, code, name_ar, name_en, max_offers_per_day, max_active_offers, max_stores, max_follows, id_first_digits, sort) VALUES
  (1,'user','مستخدم عادي','Regular user',3,3,1,100,'1245689',1),
  (2,'freelancer','عامل حر','Freelancer',3,3,1,100,'3',2),
  (3,'merchant','تاجر','Merchant',3,3,1,100,'7',3);

-- Role presets (templates only). The admin chooses each member's real permissions.
INSERT INTO roles (id, code, name_ar, name_en) VALUES
  (1,'admin','أدمن','Admin'),
  (2,'moderator','مشرف','Moderator'),
  (3,'support','دعم','Support');

INSERT INTO role_permissions (role_id, permission) VALUES
  (1,'reports.view'),(1,'reports.resolve'),(1,'offers.remove'),(1,'merchants.suspend'),
  (1,'users.restrict'),(1,'users.ban'),(1,'users.set_type'),(1,'links.edit'),(1,'phone.reveal'),
  (1,'ref.manage'),(1,'settings.manage'),(1,'staff.manage'),(1,'audit.view'),
  (2,'reports.view'),(2,'reports.resolve'),(2,'offers.remove'),(2,'merchants.suspend'),(2,'users.restrict'),
  (3,'reports.view'),(3,'links.edit');

INSERT INTO app_settings (key, value, updated_at) VALUES
  ('offer_ttl_hours','24',0),
  ('post_limit_window_hours','24',0),
  ('quote_currency','DZD',0),
  ('default_currency','EUR',0),
  ('ref_price_min_offers','5',0),
  ('ref_version','1',0),
  ('staff_invite_ttl_hours','168',0),
  ('store_search_per_hour','30',0),
  ('presence_active_minutes','10',0),
  ('presence_write_throttle_seconds','480',0),
  ('disclaimer_ar','المنصة تعرض إعلانات المستخدمين فقط، وليست طرفاً في أي اتفاق بينهم، ولا تحتفظ بأموال، ولا تضمن صحة أي عرض أو إتمامه. تحقق من الطرف الآخر، ولا تحوّل أي مبلغ قبل التأكد.',0);
