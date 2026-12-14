---
name: opaque-token-auth
description: Add opaque-token (non-JWT) session auth with an in-memory cache backed by a DB table — login/logout, rolling expiry, per-session revoke, "revoke all for user", admin impersonation, and an admin session-management dashboard (live stats, IP/device tracking, force-logout). Use when asked to add session/login auth, "who's logged in" admin tooling, force-logout, impersonation, or to port this auth system from another project.
---

# Opaque-token session auth + admin session management

A session system built and proven on Bun/Elysia + Drizzle/Postgres: random
opaque tokens (not JWTs) validated by an O(1) in-memory cache, with the DB
table as the source of truth for restart-survival and audit. Includes
admin-facing session management (list/search active sessions, live stats,
force-logout one/many/all, impersonation with a return-to-admin path) and
correct client-IP capture behind a reverse proxy. The shape generalizes to
any stack with a request/response cycle and a relational DB — re-derive
against the target project's actual framework and ORM. Don't copy files
verbatim; use this as the algorithm + checklist.

Why opaque tokens instead of JWTs: revocation is instant and free (delete
from a Map) instead of requiring a blocklist, denylist TTL, or short-lived
access+refresh token pair. The tradeoff is every request needs a lookup
against shared state — solved here by keeping that state in one process's
memory, loaded at boot and mirrored to a DB table asynchronously. This only
works cleanly on a single-process (or single-writer) backend; a
horizontally-scaled API needs a shared cache (Redis) instead of an
in-process `Map` — same algorithm, swap the storage.

## 0. Before writing anything

Research the target project first, in parallel if possible:
- **Existing user/auth model**: is there already a users table, password
  hashing, roles? This skill assumes those exist — it only adds the
  session layer on top of a working credential check.
- **Reverse proxy topology**: does the app sit behind nginx/Caddy/a load
  balancer in every environment that matters, or can it be hit directly?
  This decides whether trusting `X-Forwarded-For` unconditionally is safe
  (see §6) — if the API is ever reachable directly, gate that trust behind
  an `IS_PROD`-style flag or a "trusted proxy count" check, otherwise any
  caller can spoof their logged IP.
- **How many backend processes/instances** will run concurrently? More
  than one means the in-memory cache design (§2) needs a shared store
  (Redis `Map`-equivalent) instead of a local `Map`, or every instance
  needs to hit the DB per request instead.
- **Existing admin panel conventions**: table/pagination/search patterns,
  a TOTP/2FA step-up gate on destructive admin actions (mirror it onto
  the revoke endpoints below rather than leaving them bare).

## 1. DB schema — one `auths` (sessions) table

```
auths
  id              serial/uuid PK
  userId          FK -> users, cascade delete
  token           text, unique, not null      -- the opaque secret itself
  state           enum('active','revoked','expired'), default 'active'
  device          text, default 'unknown'     -- reserved; parse UA if you want more than "unknown"
  ip              text, nullable
  details         jsonb, nullable             -- { userAgent?: string }
  expiresAt       timestamp, not null
  createdAt       timestamp, default now()
  lastSeenAt      timestamp, nullable         -- bumped on every authenticated request (throttled write)
  impersonatorId  FK -> users, nullable       -- set only on impersonation sessions
  impersonatorToken text, nullable            -- the admin's own token, to restore on "return to admin"
  endedAt         timestamp, nullable         -- stamped when a session (esp. impersonation) is explicitly ended
```

Token format: `crypto.getRandomValues` into 32 bytes, hex-encode, prefix
with something greppable (`wv_...`) so leaked tokens are recognizable in
logs. Never a JWT, never derived from user-guessable data.

A second table, `user_activity_days` (`userId`, `day` (date, app timezone),
`firstSeenAt`), composite PK `(userId, day)`, insert-on-conflict-do-nothing
on every request. This is what makes exact DAU/WAU/MAU cheap later —
`auths.lastSeenAt` alone only tells you a session's *latest* activity, not
distinct active days.

## 2. Backend service — one class, in-memory cache + DB mirror

```ts
class CoreAuthService {
  #cache = new Map<Token, CacheEntry>();          // token -> session
  #userTokens = new Map<UserId, Set<Token>>();     // userId -> active tokens (for "count/revoke all for user")
  #recentlyRevoked = new Map<Token, RevokedEntry>(); // short TTL, see below

  async initialize() {
    // load every row where state='active' AND expiresAt > now into #cache/#userTokens
    // load today's rows from user_activity_days into an in-memory Set for activeTodayCount
  }

  async issueToken(userId, opts?: { ip?, userAgent? }) {
    // generate token, insert a row, add to #cache + #userTokens, record activity
  }

  validateToken(token): UserId | null {
    // O(1) map lookup; if expired, delete + async DB update to state='expired', return null
  }

  extendToken(token): Date | null {
    // rolling expiry: bump in-memory expiresAt/lastSeenAt on every request immediately;
    // only write the DB row once per N minutes per token (throttle — see FLUSH_INTERVAL below)
  }

  async revokeToken(token) { /* delete from cache, state='revoked' in DB */ }
  async revokeAllForUser(userId, reason?, kind?) { /* kill every active token for one user */ }
  async revokeSessionById(rowId) { /* admin panel never sees raw tokens, only row ids */ }
  async revokeAll(opts: { keepAdmins, keepToken, reason }) { /* "log everyone out" */ }

  getRecentRevocation(token) { /* see §5 */ }
  countForUser(userId) { /* #userTokens.get(userId)?.size */ }
  getLiveStats(multiDeviceThreshold) { /* see §7 */ }
}
```

Key design points, all load-bearing:
- **The cache is the fast path; the DB is truth for restart + audit.**
  Every mutating call updates the in-memory `Map` synchronously and fires
  the DB write without the caller awaiting more than it has to (issue can
  await the insert since login is already a DB round trip; extend should
  NOT await its throttled write on the request's critical path).
- **Rolling-expiry writes are throttled**, not per-request. A `flushedAt`
  timestamp per cache entry gates the DB write to at most once per
  `FLUSH_INTERVAL_MS` (5 minutes is a good default). This is the
  difference between "every authenticated request in the app does a DB
  write" and "every authenticated request touches only memory." The
  tradeoff: after an unclean restart, a session's DB `expiresAt` can lag
  reality by up to that interval — irrelevant against a session lifetime
  measured in days.
- **`#userTokens` (userId -> Set<token>) is what makes "how many sessions
  does this user have" and "kill all of this user's sessions" O(1)/O(k)
  instead of a table scan.** Keep it in sync with `#cache` in one place
  (private `#add`/`#del` helpers), never mutate either map directly
  elsewhere.
- **Impersonation is a normal session row with two extra columns set.**
  `issueImpersonationToken(targetUserId, impersonatorId, impersonatorToken)`
  mints a session whose `userId` is the *target* (so every existing
  permission check "just works" against the impersonated identity) but
  tags `impersonatorId`/`impersonatorToken` for audit and for restoring the
  admin's own session afterward. `getLiveStats`/`revokeAll` must treat the
  *owner* of an impersonation session as the impersonator, not the target,
  when deciding e.g. "keep admin sessions alive."
- **Activity recording is once-per-user-per-day**, gated by an in-memory
  `Set` reset at local-midnight (compute "today" in one consistent
  timezone, not server-local time, if the app has a specific home market).
  Skip recording activity for impersonation sessions — an admin browsing
  as a user isn't that user being active.

## 3. Request-time middleware (derive/guard)

One `derive` that runs on every protected route:
1. Resolve the token from, in priority order: an impersonation cookie (if
   you support impersonation), the normal session cookie, then an
   `Authorization: Bearer` header (so the same backend serves both a
   cookie-based web app and a token-based mobile/API client).
2. `coreAuthService.validateToken(token)` → 401 if null, including a short
   explanation code (`ACCOUNT_BLOCKED` / `LOGGED_OUT_BY_ADMIN`) from
   `getRecentRevocation` so a stale open tab gets a real reason instead of
   a generic "please log in again" (see §5).
3. Load the user (cache this lookup too, short TTL ~30s, with an
   `invalidate(id)` escape hatch for anything that mutates a user's role/
   block-status/password — call it right after that mutation).
4. Any account-state gate the app needs (maintenance mode, forced
   app-version, blocked-user) belongs here, after the token is valid and
   before the route handler runs.
5. `extendToken` (rolling expiry) and re-set the session cookie with the
   new expiry.
6. Expose `{ user }` (and `{ impersonated: boolean }` if relevant) to
   the route.

Layer role-specific guards on top of this one `derive` (admin-only,
specific-role-only, permission-table-backed sub-roles) rather than
duplicating the token-resolution logic per guard — every variant in this
codebase is "the same `derive` + a role check in `onBeforeHandle`."

## 4. Login/logout endpoints

- `POST /auth/login`: verify credentials (password hash compare — never
  roll your own; use the runtime's built-in password hashing, e.g.
  `Bun.password.hash`/`verify` or `bcrypt`/`argon2`), then
  `coreAuthService.issueToken(user.id, { userAgent, ip: getClientIp(...) })`
  (see §6), set the session cookie (`httpOnly`+`secure` in prod, `sameSite:
  "lax"`, `maxAge` matching the session lifetime), return the user (never
  the password hash).
- `POST /auth/logout`: if an impersonation cookie is set, end the
  impersonation session specifically (`endImpersonation` — stamps
  `endedAt` for audit, distinct from a normal revoke); otherwise revoke
  the normal session token. Clear both cookies regardless.
- Rate-limit or at least don't leak which half of `userId`/`password` was
  wrong — one generic "Invalid ID or password" message for both.

## 5. Distinguishing "expired" from "kicked out" for the client

A stale browser tab whose token was force-revoked (user got blocked, an
admin logged them out) shouldn't show the same generic "please sign in"
as a token that merely aged out naturally — the UI can show "your account
was blocked" or "an admin logged you out" instead. Keep a short-TTL
(~10 min) `Map<token, { kind, reason, at }>` of recently-revoked tokens,
written whenever `revokeAllForUser`/`revokeSessionById`/`revokeAll` fires,
read (not deleted — several in-flight requests from the same tab may race)
by the auth `derive` right after `validateToken` returns null, and surface
the `kind`/`reason` in the 401 body.

## 6. Client IP capture — get this right the first time

```ts
export function getClientIp(
  headers: Record<string, string | undefined>,
  socketAddress?: string | null,
): string | null {
  const forwarded = headers["x-forwarded-for"]?.split(",")[0]?.trim();
  return forwarded || headers["x-real-ip"] || socketAddress || null;
}
```
Call with `getClientIp(headers, server?.requestIP(request)?.address)` (Bun)
or the framework's equivalent socket-address accessor (Node: `req.socket
.remoteAddress`; most frameworks expose one). Proxy headers win over the
socket address, because behind a reverse proxy the socket address is just
the proxy itself.

**This only returns a trustworthy value if every path that reaches your
app goes through a proxy that sets these headers itself** (verify the
actual nginx/Caddy config: `proxy_set_header X-Real-IP $remote_addr;
proxy_set_header X-Forwarded-For $proxy_add_x_forwarded_for;`). If the
backend is ever reachable directly (no proxy in front — common in dev, and
a real risk in prod if the origin port isn't firewalled), anyone can send
a fake `X-Forwarded-For` and have it recorded as their login IP, silently
defeating any "new IP address" security notification you build on top of
this. Harden it if that matters: only trust the forwarded headers when a
flag like `IS_PROD` is set (assuming prod is the only environment actually
behind the proxy), or check the immediate socket peer is your known proxy
IP before trusting its `X-Forwarded-For` at all.

Don't test this only with `curl` from the same machine as the server —
localhost loopback (`::1` / `127.0.0.1`) is a valid IP and will make the
capture look broken-but-isn't if you're expecting a routable address; it's
only "wrong" in the sense that it's not useful for a geo/security feature,
which is expected in local dev.

## 7. Admin session-management surface

Read-side service (`adminSessionService`), separate from `coreAuthService`
(that one owns mutation + the in-memory cache; this one owns admin-facing
reads/aggregation), backed by joining `auths` + `users` (+ optionally the
impersonator aliased a second time):

- **`listSessions(query)`**: paginated, filterable (`userId`, free-text
  `search` across user id/name/email/ip, `role`, `onlineOnly`,
  `impersonatedOnly`), sortable (`createdAt`/`lastSeenAt`/`expiresAt`).
  For each row, prefer `coreAuthService.getLiveLastSeen(token)` over the
  DB column when present — the in-memory value is fresher than the
  throttled DB write from §2.
- **`getStats(days)`**: composes `coreAuthService.getLiveStats()` (active
  session count, unique users, impersonation-session count, "online now"
  = active within a short window like 5 min, sessions expiring in 24h,
  users with more concurrent sessions than a configurable threshold) with
  DB-derived history (DAU/WAU/MAU from `user_activity_days`, a day-by-day
  login trend with zero-filled gaps so the chart has no holes, session
  counts grouped by role).
- **`getUserSessionSummary(userId)`**: one user's active session count +
  last active day, for an admin "look up this user" panel.
- Force-logout endpoints — one session by row id, all sessions for one
  user, or everyone (with a `keepAdmins` default-true and always excluding
  the calling admin's own session, so an admin can't lock themselves out)
  — should sit behind whatever step-up/2FA gate the project already uses
  for destructive admin actions. Never accept a raw token from the admin
  UI; look sessions up by row id.

Timezone note if the app has one canonical business timezone: `created_at`
written by the DB's own `now()` lands in the DB session's timezone while
JS-written timestamp columns (`expires_at`, `last_seen_at`) are naive UTC
— cast the DB-written one to `timestamptz` before comparing/bucketing by
day, or you'll get an off-by-however-many-hours error in daily trend
charts that only shows up near midnight.

## 8. Frontend admin session table

Columns: user (id/name/email), role, IP (fall back to "IP unknown" —
`ip ?? "IP unknown"` — for historical rows that predate this feature or a
proxy misconfiguration, don't crash on null), device/user-agent (parse the
stored UA string client-side for a friendly label — "iPhone", "Chrome on
Mac" — rather than showing the raw string), created/last-seen/expires
timestamps, an "online now" badge, an impersonation badge naming the
admin, and a force-logout action gated by the same step-up the backend
endpoint requires.

## 9. Verification

- Fresh login → confirm the DB row has the session cookie set, `ip`
  populated (not null, not literally the string `"unknown"`), and
  `device`/`details.userAgent` populated.
- Force-logout one session → confirm that token immediately 401s on its
  next request with the right `code`/`reason`, and that other sessions
  for the same user are untouched.
- "Revoke all for user" and "revoke all" (with `keepAdmins: true`) →
  confirm the calling admin's own session survives both.
- Restart the process → confirm still-valid sessions from before the
  restart are still accepted (proves the DB-load-at-boot path works, not
  just the happy path of a session created after boot).
- If the app is deployed behind a reverse proxy: from a machine *not* on
  the server, hit login and confirm the recorded IP is the real client IP,
  not the proxy's own address — this is the one part that can't be fully
  verified from `localhost`.
