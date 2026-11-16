---
name: support-ticket-system
description: Design and rules for a generic support/helpdesk ticket system with an admin-gated chat — data model, status lifecycle, API surface, business rules, read receipts, notifications, image attachments, admin inbox, and polling-based UI. Use when asked to build, extend, debug, review, or port a ticketing / support / helpdesk / customer-chat feature in any stack.
---

# Support Ticket System (stack-agnostic)

Users raise a ticket in a category; staff triage it, **explicitly open the chat**, and converse with the user until it is resolved. Works with any backend/frontend; examples are conceptual.

## Architecture overview

```
User UI ──► User API  ──┐
                        ├─► Ticket service (all rules) ─► DB (tickets, ticket_messages)
Admin UI ─► Admin API ──┘          │
                                   ├─► Notification service (in-app + push, fire-and-forget)
Upload API ─► Object storage ◄─────┘   (images uploaded first, paths referenced later)
```

Keep controllers/handlers thin (auth, validation, error mapping). Put **every rule in one service layer** so user and admin paths cannot drift.

## Data model

**tickets**
- `id` (uuid, time-ordered preferred), `userId` (FK, cascade)
- `type` enum: a small fixed set of categories (e.g. `order | account | payment | other`)
- `status` enum: `open → in_progress ⇄ awaiting_user → resolved → closed`
- `priority` enum: `low | medium | high | urgent` (default medium)
- `subject`, `description`
- `referenceId` — optional FK to a domain entity (e.g. an order); **required for the category that needs it**, validated to belong to the user
- `attachments` — JSON array of storage paths, set at creation (cap ~5)
- `assignedTo`, `assignedAt` — staff owner
- `adminRemarks` — short note shown to the user, defaulted per status
- `chatStartedAt`, `chatStartedBy` — **chat gate** (null = user cannot message)
- `createdAt`, `updatedAt`

**ticket_messages**
- `id`, `ticketId` (FK, cascade), `senderId`, `message` (1–2000 chars), `imagePath?`
- `isAdminMessage` boolean (who sent it — drives unread logic)
- `readAt` nullable (read receipt, set when the *other side* opens the thread)
- `createdAt`

Index suggestions: `tickets(userId, status)`, `tickets(status, createdAt desc)`, `ticket_messages(ticketId, createdAt)`.

## API surface

User (authenticated):
- `POST /tickets` create · `GET /tickets` own list (+ per-ticket `messageCount`, `unreadCount`, `lastMessageAt`)
- `GET /tickets/reference-options` recent entities for the picker (e.g. last 20 orders)
- `GET /tickets/:id` detail with messages (marks staff messages read)
- `POST /tickets/:id/messages` · `PATCH /tickets/:id/cancel`
- `POST /uploads/tickets` image upload (≈5 MB, `image/*`) → `{ imagePath }`

Admin (staff-only):
- `GET /admin/tickets` inbox: filters `status|"active"`, `type`, `priority`, `search`, pagination → `{ list, statusCounts, pagination }`
- `GET /admin/tickets/:id` (marks user messages read)
- `GET /admin/tickets/:id/context` profile + history of the submitter
- `POST /admin/tickets/:id/start-chat` · `POST /admin/tickets/:id/reply`
- `PATCH /admin/tickets/:id` status / priority / assignee / remarks (≤500 chars)

Response envelope: `{ success, message, data }`; 400 for rule violations, 404 for not found (also for another user's ticket — never reveal existence).

## Business rules

1. **Active statuses** = `open, in_progress, awaiting_user`. Define once, reuse everywhere.
2. **One active ticket per user** — creating a second throws a clear message. Keeps the queue clean.
3. If the category requires a reference entity, require it and verify ownership.
4. Subject optional: auto-generate from the first ~60 chars of the description.
5. **Chat gate:** a user cannot send messages until staff starts the chat. User can only message their own ticket while it is in an active status.
6. `startChat` is idempotent; needs an active status; sets `chatStartedAt/By`, moves `open → in_progress`, auto-assigns the staff member if unassigned, notifies the user.
7. A staff reply is an **implicit startChat**; staff cannot reply on a `closed` ticket (reopen first).
8. User reply while `awaiting_user` → back to `in_progress`.
9. User cancel: blocked if already resolved/closed; sets `closed` with remark "Cancelled by user".
10. Staff status change: default remark per status unless one is supplied; assigning stamps `assignedAt`; notify the user on status change.
11. **Read receipts:** opening a thread marks the other side's unread messages read (fire-and-forget). Unread count = messages from the *other* side with `readAt is null`.
12. **Admin inbox search:** ticket-id prefix, subject, description, reference id, numeric user id, user name/email/phone. Escape LIKE wildcards; strip a leading `#`.
13. **Status counts ignore the status filter** so tab badges stay meaningful while filtering.
14. **Context panel** (profile, account state, history, recent related entities) loads once per ticket view, not on the polling loop.
15. Use the **database clock** (`now()`) for chat-start and read timestamps so they compare reliably with message `createdAt`.

## Notifications (fire-and-forget)

Never block the request or fail it if notifying fails: `notify(...).catch(log)`.

| Event | To | Deep link |
|---|---|---|
| Ticket created | staff | admin ticket page |
| User replies | staff | admin ticket page |
| Chat started | user | user ticket page |
| Staff replies | user | user ticket page |
| Status changed | user | user ticket page |

Give each a push/notification category so users and staff can opt out per category (store only disabled keys; default enabled).

## Images

Two-step: upload via a dedicated endpoint (auth, size and MIME limits) → receive a storage path → pass that path in the create/message payload. Same endpoint serves creation attachments and chat images. Validate on the server that paths are well-formed; never accept raw files in the ticket endpoints.

## Frontend

- **User:** support page = create form (category, reference picker, description, up to N image previews) + own tickets list; detail page = meta + chat + cancel. Show "waiting for support to start the chat" while `chatStartedAt` is null and disable the composer.
- **Admin:** inbox with status tabs + counts, type/priority filters, search; filters live in the **URL** so they survive navigating into a ticket and back. Detail page = chat, start-chat button, status/priority/assignee controls, context sidebar.
- **Polling instead of websockets** (simple, robust):
  - user detail: ~8s once chat started, ~30s before, off when ticket inactive
  - admin detail: ~8s only when chat started and ticket active
  - admin inbox ~30s, user list ~60s
  - keep previous data on paginated lists to avoid flicker
- After any mutation, invalidate both the detail query and the list queries.
- Keep a shared enum module (types/status/priority values) used by forms, filters and badges.

## Gotchas

- Keep enum values in sync across DB, validation schemas, admin PATCH body, default-remark map and UI badge maps when adding a status.
- Returning rows from insert/update can be empty — null-check before using.
- Don't let a user-side lookup distinguish "not yours" from "doesn't exist".
- A backfill is needed when introducing the chat gate onto existing data: open the chat for tickets where staff already replied (`first staff message per ticket`).
- Large `with` joins in the admin list are fine, but compute message stats (count, unread, last activity) with one grouped query for the page's ticket ids — not per row.

## Porting checklist

1. Enums + tables + relations + indexes → migration.
2. Validation schemas (create, message, admin update, list query).
3. Ticket service implementing rules 1–15.
4. User and admin routes; register in the router.
5. Upload endpoint + storage.
6. Notification categories, deep links, opt-out preferences.
7. Shared enums, user pages, admin pages, shared chat component, polling intervals.
8. Tests: one-active-ticket, chat gate, implicit start-chat, `awaiting_user` flip, read receipts, cancel rules, search/count behaviour.
