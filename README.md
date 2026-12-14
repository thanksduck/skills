# skills

Personal Claude Code skills. Clone anywhere and run `./link.sh` to link each one into `~/.claude/skills`
(skills Claude syncs into that folder on its own are left alone).

- `cicd-proton-pass/`: Set up or extend GitHub Actions CI/CD for any app (backend, web, Android, iOS) with Proton Pass as the only secret keeper.
- `instant-route-feedback/`: Make every route tap respond instantly in a React + TanStack Router (+ TanStack Query) app.
- `listing-page/`: Scaffold a full-stack paginated/sortable/filterable listing page in a Bun monorepo (Elysia + Drizzle API, TanStack Router web app).
- `opaque-token-auth/`: Add opaque-token (non-JWT) session auth with an in-memory cache backed by a DB table.
- `passkey-auth/`: Add WebAuthn/passkey admin login and passkey-based step-up verification (as an alternative to a TOTP/OTP code on sensitive actions) using @passwordless-id/webauthn.
- `pg-r2-backup/`: Set up scheduled PostgreSQL backups to Cloudflare R2 on any server (local or via ssh). Installs rclone, writes the R2 rclone config, generates a backup script with rolling retention, installs the cron job and runs a test.
- `support-ticket-system/`: Design and rules for a generic support/helpdesk ticket system with an admin-gated chat.
- `tanstack-forms/`: Build or refactor React forms the performant way.
- `team-graph-viz/`: Build a lazy-loading, pan/zoom tree visualization for a referral/team/org downline (a "team graph" or "org chart" feature) adapted to the current project's data shape and design system.
