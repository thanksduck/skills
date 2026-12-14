---
name: passkey-auth
description: Add WebAuthn/passkey admin login and passkey-based step-up verification (as an alternative to a TOTP/OTP code on sensitive actions) using @passwordless-id/webauthn. Use when asked to add passkey/WebAuthn login, "sign in with passkey", biometric login, or to let a passkey substitute for a 2FA/OTP code on admin actions, or when porting this feature from another project.
---

# Passkey (WebAuthn) admin login + step-up verification

A pattern for adding passkey login for privileged users (usually admins),
plus using a passkey as an alternative to a TOTP/OTP code on individual
sensitive actions ("step-up verification"). Built and proven on a Bun/Elysia
+ Drizzle backend with a TanStack Router + Zustand frontend, using
`@passwordless-id/webauthn` (client + server modules) for the protocol
plumbing. The shape generalizes to any stack — re-derive against the target
project's actual framework, ORM, and component library. Do not copy files
verbatim between projects; use this as the algorithm + checklist.

## 0. Before writing anything

Research the target project first, in parallel if possible:
- **Existing auth**: how is a session established today (cookie token,
  JWT, etc.)? Find the login endpoint and the function that issues a
  session on success — passkey login must call the exact same
  session-issuing path, not invent a second one.
- **Existing 2FA/OTP**: is there already a TOTP/OTP step-up check on
  sensitive actions? Find every call site (grep for the verify function,
  e.g. `verifyOtp`/`verifyTotp`). You'll be adding passkey as an
  alternative at each site, not replacing OTP.
- **ORM/DB conventions**: table naming, migration tool, how other
  auth-adjacent tables are structured (session/token tables are usually the
  closest analog — mirror their column/enum style).
- **Frontend**: router style, API client style (typed RPC vs REST+fetch),
  state library, component/theme conventions.
- Confirm domain(s) for dev and prod — WebAuthn's Relying Party ID (`rpId`)
  must exactly equal the browser's hostname (no scheme/port), and the
  origin check is exact-match including scheme. `localhost` covers any
  `http://localhost:*` port in dev; a prod apex domain covers `www.<apex>`
  as a subdomain automatically.
- Ask/decide: is passkey **login** an OR-alternative to password login
  (a full standalone way to establish a session), or gated behind
  password+TOTP? Is passkey **step-up verification** an OR-alternative to
  the OTP code on each sensitive action, or an AND requirement? (OR is the
  simpler, proven default in both cases — it mirrors how a password
  manager or platform passkey UI already works, and doesn't require
  rebuilding every existing form's validation as a hard requirement.)

## 1. Library

`@passwordless-id/webauthn` — dependency-free, exports `client` (browser:
`register`, `authenticate`) and `server` (any JS runtime with WebCrypto:
`randomChallenge`, `verifyRegistration`, `verifyAuthentication`). Install it
in both the backend package (server verification) and the frontend package
(browser registration/authentication calls). Docs: passwordless.id and its
GitHub repo — fetch them if unfamiliar; the shape below assumes v2's API
(`server.verifyAuthentication(credential, credentialKey, expected)` takes
the stored credential as its own object, not merged into `expected`).

## 2. Env config

Add three values wherever the target project keeps env config:
```ts
export const RP_ID = process.env.RP_ID || (IS_PROD ? "yourapp.com" : "localhost");
export const RP_NAME = process.env.RP_NAME || "Your App";
export const RP_ALLOWED_ORIGINS: string[] | null = IS_PROD
  ? ["https://yourapp.com", "https://www.yourapp.com"]
  : null; // dev: null means "accept any http://localhost:* origin"
```
An origin-check helper used by every verify call:
```ts
const checkOrigin = (origin: string) =>
  RP_ALLOWED_ORIGINS ? RP_ALLOWED_ORIGINS.includes(origin) : origin.startsWith("http://localhost");
```

## 3. DB schema — one `passkeys` table

Mirror whatever style the project's existing session/token table uses
(uuid PK, FK cascade to the user table). Columns:
- `id` (uuid PK)
- `userId` (FK → users, cascade delete)
- `credentialId` (text, **globally unique** — this is looked up directly
  during login, before the owning user is known)
- `publicKey` (text)
- `algorithm` (text, e.g. `"ES256"`)
- `transports` (jsonb string array, nullable/default `[]`)
- `counter` (integer, default 0 — signature counter for clone detection;
  stays 0 for most synced/cloud passkeys, that's normal)
- `title` (text — admin-chosen label, e.g. "MacBook Touch ID")
- `state` (enum `active`/`revoked`, default `active`)
- `createdAt`, `lastUsedAt` timestamps

Decide and enforce a per-user passkey cap (2 is a reasonable default) at
the service layer, not the DB — check the active-row count before
registering, and re-check right before the insert (a second registration
can race in between).

## 4. Backend service — one class, one in-memory challenge store

A WebAuthn ceremony is always: server issues a random challenge → client
signs/attests it → server verifies the signed payload matches the
challenge it issued. The challenge only needs to survive a few seconds, so
a **pure in-memory** `Map<challengeId, entry>` is enough — no DB table,
no Redis. Same spirit as an in-memory session-token cache if the project
already has one.

```ts
type ChallengeEntry = {
  challenge: string;
  purpose: "register" | "login" | "stepup";
  userId?: UserId; // present for "register" and "stepup" - both scoped to a known user
  expiresAt: number;
};
```
One-time-use: delete on read inside a `#consumeChallenge(id, purpose, userId?)`
helper that also checks purpose match, expiry, and — for `register`/`stepup`
— that the challenge's stored `userId` matches the caller (prevents one
admin's in-flight challenge being consumed by a different admin's request).

Methods on the service:
- `beginRegistration(userId, displayName)` — enforce the cap, mint a
  `register` challenge, return `{ challengeId, challenge, rpId, rpName, user }`.
- `completeRegistration(userId, challengeId, credential, title)` — consume
  the challenge, `server.verifyRegistration(credential, { challenge, origin: checkOrigin, domain: RP_ID })`,
  re-check the cap, insert the row.
- `beginLogin()` — mint a `login` challenge with **no** `userId` (the
  credential itself is what identifies the user — this is what makes
  discoverable/resident-key login work: the browser's native picker shows
  every passkey registered for the domain, the admin doesn't type a
  username first). Return `{ challengeId, challenge, rpId }`.
- `completeLogin(challengeId, credential)` — consume the challenge, look
  up the passkey row by `credentialId` alone (`state: "active"`), run the
  shared verify+bump helper below, return `passkey.userId` to the caller
  (which then issues a normal session exactly like password login does).
- `beginStepUp(userId)` / `verifyStepUp(userId, challengeId, credential)` —
  identical to login except the challenge and the passkey lookup are both
  scoped to the known `userId` (ownership check: a passkey may only
  step-up-verify its own owner). Unlike `completeLogin`, this should
  **swallow every failure and return `boolean`** instead of throwing — it
  needs to be a drop-in replacement for whatever the existing
  `verifyOtp(code, userId): Promise<boolean>` function returns, so every
  existing call site changes by exactly one line.
- Shared private helper (`#verifyAssertion(credential, passkeyRow, challenge)`):
  ```ts
  await server.verifyAuthentication(
    credential,
    { id: passkeyRow.credentialId, publicKey: passkeyRow.publicKey,
      algorithm: passkeyRow.algorithm, transports: passkeyRow.transports ?? [] },
    { challenge, origin: checkOrigin, userVerified: true,
      counter: passkeyRow.counter, domain: RP_ID },
  );
  // then bump lastUsedAt (and persist any counter change if you track it)
  ```
- `listForUser(userId)` / `revoke(userId, passkeyId)` — self-service
  management, ownership-checked on revoke.

### Step-up: one shared verification function

Introduce a single function that composes OTP-or-passkey, and make it the
**only** thing every sensitive-action call site invokes:
```ts
type StepUpInput = { otp?: string; passkeyChallengeId?: string; passkeyCredential?: unknown };

async function verifyStepUp(userId: UserId, input: StepUpInput): Promise<boolean> {
  if (input.passkeyChallengeId && input.passkeyCredential)
    return passkeyService.verifyStepUp(userId, input.passkeyChallengeId, input.passkeyCredential);
  if (input.otp) return existingOtpService.verify(input.otp, userId);
  return false;
}
```
This is the key move that keeps the rollout mechanical: every existing
call site that currently does `const ok = await verifyOtp(otp, userId)`
becomes `const ok = await verifyStepUp(userId, body)` (one line), and every
request-body schema that currently requires `otp` becomes a shared
"either/or, both optional" fields bundle spread into the schema instead of
a single required `otp` field. Do this across **every** existing OTP call
site in one pass, not just one endpoint — an inconsistent subset is
confusing for users and for future maintainers. If a couple of endpoints
had a looser/inconsistent OTP validation than the rest, fix that
inconsistency while you're touching them anyway (near-zero marginal cost).

## 5. Backend endpoints

- Self-service enroll/manage, behind whatever admin-only guard the project
  already has:
  - `POST /admin/passkeys/register/options`
  - `POST /admin/passkeys/register/verify`
  - `GET /admin/passkeys` (list own)
  - `DELETE /admin/passkeys/:id` (revoke own)
  - `POST /admin/passkeys/step-up/options`
- Public (unauthenticated, same tier as the password login endpoint):
  - `POST /auth/passkey/login/options`
  - `POST /auth/passkey/login/verify` — on success, issue a session
    **exactly** the way password login does (same cookie/token issuance
    call, same response shape), after re-checking the resolved user is
    still allowed to log in (role check, not-blocked check — whatever the
    password path already checks).

## 6. Frontend

### Registration/authentication calls
```ts
import { client } from "@passwordless-id/webauthn";

// register a new passkey (admin already logged in)
const credential = await client.register({ user: { id, name }, challenge });
// authenticate (login or step-up) - omit allowCredentials for the native
// "show me every passkey for this domain" picker
const credential = await client.authenticate({ challenge });
```
Wrap each in try/catch — a cancelled native prompt throws, that's not a
real error, just show "cancelled or unavailable".

### Login UI
- A "Sign in with passkey" button next to the existing password form:
  fetch login options → `client.authenticate({ challenge })` → post the
  result to the verify endpoint → on success, refresh whatever client-side
  "who am I" query the app already uses and route based on role.
- A small persisted (localStorage) store tracking whether this browser has
  ever succeeded with passkey login — once true, show the passkey button
  as the primary action and the password form as secondary, instead of
  the other way around. Purely a UX nicety, not required for correctness.

### Step-up UI: one shared component, everywhere

Every existing "type your OTP" input on a sensitive-action form becomes a
shared toggle component: **Authenticator Code** (the existing 6-digit
input, unchanged) vs. **Passkey** (a "Verify with Passkey" button that
fetches step-up options, calls `client.authenticate`, and stores
`{ passkeyChallengeId, passkeyCredential }` once verified — showing a
"Verified ✓" state). It's a controlled component:
```tsx
type StepUpVerification = { otp?: string; passkeyChallengeId?: string; passkeyCredential?: unknown };
<StepUpVerifier value={verification} onChange={setVerification} />
```
Swap this in for every hand-rolled OTP input in the codebase, and replace
every payload's `otp: value.otp` with `...value.verification` (spread).
Expect this to touch many forms if OTP step-up is used widely — that's
normal; each swap is small (new state var + component swap + spread), do
them all in one pass so the app doesn't end up half-migrated. Where
several buttons on one page already shared a single OTP input/state,
keep sharing one `StepUpVerifier`/state for all of them (don't add
per-button verification if the app didn't have it before).

### Admin passkey management page

A simple list (title, added date, last used) + "Add passkey" (disabled at
the cap) + delete-with-confirm, under whatever admin settings/nav section
already exists. Registration flow: prompt for a short label, fetch
register options, `client.register(...)`, post to verify.

## 7. Security notes

- **Origin/domain checks are not optional.** `checkOrigin` must reject
  anything not in the allowed list — this is what stops a phishing site on
  a different domain from replaying a captured assertion.
- **Challenges are one-time-use and short-lived** (~2 minutes is plenty) —
  delete on read, check expiry.
- **Ownership matters for step-up, not for login.** Login legitimately
  doesn't know the user until the credential arrives (that's the point of
  discoverable credentials). Step-up already knows `userId` from the
  caller's session, so the passkey row lookup must be scoped to that
  `userId` — otherwise any registered passkey could step-up-verify any
  user's action.
- **`userVerified: true`** in the expected-assertion checks requires the
  authenticator to have actually done biometric/PIN verification, not just
  presence. This is what gives passkey step-up comparable strength to a
  TOTP code — don't loosen it without a reason.
- Don't try to validate the exact WebAuthn JSON payload shape yourself in
  your request-body schema — accept it as an opaque object/any and let
  `server.verifyRegistration`/`verifyAuthentication` do the real
  validation. Re-declaring that schema by hand just duplicates the
  library's job and drifts out of sync with it.

## 8. Verification

- Typecheck both packages after the backend refactor (call-site signature
  changes are exactly where a mismatch would show up) and again after the
  frontend swap.
- Manually test: register a passkey, log out, sign in with it (confirm the
  native picker shows every passkey for the domain, not just one). Then
  pick 2-3 sensitive actions and confirm both the OTP path and the passkey
  path still work, and that a passkey belonging to a different user is
  rejected for step-up on this user's action.
