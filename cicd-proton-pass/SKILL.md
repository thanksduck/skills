---
name: cicd-proton-pass
description: Set up or extend GitHub Actions CI/CD for any app (backend, web, Android, iOS) with Proton Pass as the only secret keeper — one PROTON_PASS_TOKEN per repo environment, everything else in Proton Pass vault "CI" (folder per project), deploys over Tailscale SSH via an ephemeral tag:ci node. Asks for a short-lived Tailscale API key to set up the tailnet side (policy, server tag, OAuth client) when it isn't already in Proton Pass. Use when asked to add CI/CD, deploy on push, auto-deploy, Play/TestFlight upload from CI, move GitHub secrets to Proton Pass, add a secret to CI, reach a server from GitHub Actions over Tailscale, or rotate the Proton Pass CI token.
---

# CI/CD with Proton Pass as the secret keeper

Every push to the default branch ships what it touched, after a no-secrets CI
job passes. GitHub holds **one** secret per repo (`PROTON_PASS_TOKEN`, in the
`production` environment). Everything else is a field in Proton Pass, or lives
on the server (`.env` next to the app), whichever suits the project.

A full example has `.github/workflows/{ci,deploy,mobile-release}.yml` and `docs/ci-cd.md`.

## Where things live

| What | Where |
| --- | --- |
| App secrets CI needs (signing keys, API keys, store creds) | Vault **CI** → folder `<project>` → item `<project>-<thing>`, one hidden field per value |
| Tailscale OAuth client, master copy | Vault **Dev Keys** → folder `Tailscale` → item `Tailscale <tailnet> GitHub CI` |
| Tailscale OAuth client, copy CI reads | Vault **CI** → folder `tailscale` → item `tailscale-<tailnet>` |
| The Proton Pass CI token | Vault **Dev Keys** → folder `CI` → item `Proton Pass CI token (github)`, fields `token`, `pat_id`, `repos` |
| GitHub | environment `production` (deployment branches: default branch + `v*` tags) → secret `PROTON_PASS_TOKEN`. Non-secret IDs (GCP WIF provider, Play service account) as repo **variables**. |
| Server runtime config (DB URL, SMTP, …) | the server's own `.env`; deploy scripts read it over SSH, never stored for CI |

Rules:
- `pass://` references have no folder: `pass://CI/<item title>/<field>`. Item
  titles are unique in the vault, hence the `<project>-` prefix. No `/` in titles.
- Field names lowercase `snake_case`, type hidden. Binary files (keystore, .p8,
  .p12) go in as one-line base64 (`base64 -i f | tr -d '\n'`) and are decoded in
  the job.
- One token, `ci-github`, viewer on vault CI, shared by all repos. Trade-off the
  user accepted: any repo's workflow can read every project's CI secrets. If a
  project needs isolation, give it its own vault + token instead.
- Per-item token grants (`--item-title`) failed with "Error decrypting item
  key" (Dec 2026); that is why masters are copied into vault CI instead of
  granted in place.
- Never print a secret. Values go Proton Pass → pipe/variable → destination.
  Check with lengths, `shasum` comparisons or presence, never `echo`. Use the
  scripts in `scripts/`; they follow this.
- What only the user can supply (Apple keys/certs, store accounts, keys that
  exist nowhere on disk): ask for it to be put into the named item/fields, or
  run `scripts/pass-item.sh` with `--prompt` so they type it hidden.

## Workflow shapes

- `ci.yml`: `pull_request`, `workflow_call`, `workflow_dispatch`. Install,
  lint, typecheck, tests. `permissions: contents: read`, no secrets,
  `persist-credentials: false`.
- `deploy.yml`: `push` to default branch with `paths:` for the deployable apps
  + `workflow_dispatch` (target choice). Jobs: `ci` (`uses: ./.github/workflows/ci.yml`)
  → `changes` (git diff `github.event.before..sha`, outputs per app; falls back
  to all when `before` is unusable) → `deploy` with `environment: production`,
  `concurrency: {group: deploy-production, cancel-in-progress: false}`.
- Mobile: push to default branch → Android to Play internal (WIF auth via
  `google-github-actions/auth`, no JSON key; versionCode = max(Play next free,
  repo)). iOS only on release / manual (macOS minutes). Each job
  `environment: production`.
- Never run secret jobs on `pull_request` / `pull_request_target`. Public repos
  have public logs: `::add-mask::` anything derived (DB URLs, passwords) and
  don't `tail` server logs in CI.

Loading secrets (outputs only, scoped to the steps that use them):

```yaml
- name: Load secrets (Proton Pass)
  id: pass
  uses: protonpass/load-secret-action@<sha> # main; see "Action versions"
  env:
    PROTON_PASS_PERSONAL_ACCESS_TOKEN: ${{ secrets.PROTON_PASS_TOKEN }}
    KEYSTORE_B64: pass://CI/myapp-android-upload-key/keystore_b64
- name: Use it
  env:
    KEYSTORE_B64: ${{ steps.pass.outputs.KEYSTORE_B64 }}
  run: echo "$KEYSTORE_B64" | base64 --decode > "$RUNNER_TEMP/upload.jks"
```

Reaching a server:

```yaml
- name: Load Tailscale client
  id: ts
  uses: protonpass/load-secret-action@<sha>
  env:
    PROTON_PASS_PERSONAL_ACCESS_TOKEN: ${{ secrets.PROTON_PASS_TOKEN }}
    TS_OAUTH_CLIENT_ID: pass://CI/tailscale-<tailnet>/oauth_client_id
    TS_OAUTH_SECRET: pass://CI/tailscale-<tailnet>/oauth_secret
- uses: tailscale/github-action@<sha> # vX.Y.Z
  with:
    oauth-client-id: ${{ steps.ts.outputs.TS_OAUTH_CLIENT_ID }}
    oauth-secret: ${{ steps.ts.outputs.TS_OAUTH_SECRET }}
    tags: tag:ci
    hostname: <project>-ci-${{ github.run_id }}
    ping: <server>
- name: SSH to <server>
  run: |
    mkdir -p ~/.ssh && chmod 700 ~/.ssh
    echo '<server> ssh-ed25519 AAAA…' >> ~/.ssh/known_hosts   # from: ssh-keyscan -t ed25519 <server>
    printf 'Host <server>\n  User root\n  StrictHostKeyChecking yes\n' >> ~/.ssh/config
    ssh <server> true
```

Then run the project's existing deploy scripts (make `REMOTE` overridable,
call them with `bash`, not `zsh`). Tailscale SSH means no SSH key is stored.

## Action versions

Always the latest release, pinned by commit SHA with the version in a comment:

```bash
bash ~/.claude/skills/cicd-proton-pass/scripts/latest-actions.sh
```

It prints ready `uses:` lines (add repos as arguments). Proton's
`load-secret-action` / `install-cli-action` release tags (v1, v1.1.0) ship
**without `dist/`** and fail with "File not found: …/dist/index.js"; the script
detects that and pins the newest `main` commit that has `dist/index.js`.

## Steps for a new project

Ask the user (AskUserQuestion) only for what you can't find: project slug,
server host (its tailnet name), which apps deploy, whether the repo is public.

1. **Read the project**: existing deploy scripts, how the server is reached,
   where runtime env lives, mobile signing. Reuse the scripts; CI calls them.
2. **Tailscale** (skip if `pass://CI/tailscale-<tailnet>/oauth_secret` exists
   and the server already accepts tag:ci):
   - Ask the user for a **short-lived Tailscale API key for the tailnet the
     server is on** (admin console → Settings → Keys → API key, e.g. 1–2 days
     expiry). Write it to a `umask 077` file in the scratchpad and pass the path;
     shred it at the end and tell them they can revoke it.
   - Policy: `GET /api/v2/tailnet/-/acl` (HuJSON, keep the `ETag`), save a
     backup, then edit the text (keep comments) so it has
     `"tag:ci"` in `tagOwners` and an `ssh` rule
     `{"action":"accept","src":["tag:ci"],"dst":["tag:prod"],"users":["root"]}`
     (or the project's deploy user). `POST /acl/validate`, then
     `POST /acl` with `If-Match: "<etag>"` and `Content-Type: application/hujson`.
     Only change what's missing; show the user the diff. If the policy has an
     allow-all ACL, say so (tag:ci can then reach every device) — don't change it unasked.
   - Then: `bash scripts/tailscale-ci.sh --key-file <f> --server <host>` tags
     the server `tag:prod` (keeping its tags), creates the OAuth client
     (`auth_keys`, `tag:ci`) straight into the Dev Keys master item unless it
     exists, and copies it to `CI/tailscale-<tailnet>`.
3. **Secrets into vault CI**: `scripts/pass-item.sh` per item (from files,
   env, another `pass://` ref, or `--prompt`). Verify by length / checksum.
4. **Token + GitHub**: `bash scripts/pass-token.sh add-repo <owner/repo>`
   creates the `production` environment (default branch + `v*` tags), creates
   the `ci-github` token if missing (viewer on vault CI, 1y, saved to Dev Keys),
   sets `PROTON_PASS_TOKEN` from Pass, and records the repo in the token item.
   Needs a `gh` account with admin on the repo (`gh auth switch`); if the active
   one isn't, ask the user to switch — don't probe other accounts' tokens.
5. **Workflows**: write them with `latest-actions.sh` output; `actionlint`.
   Delete old GitHub secrets the workflows no longer use (after the values are
   confirmed in Pass).
6. **Docs**: a `docs/ci-cd.md` in the project (what runs when, the `pass://`
   references, how to add a secret) and one line in its CLAUDE.md.
7. **Ship**: commit, push (only with the user's go-ahead — it deploys), watch
   the runs (`gh run watch <id> --exit-status` in the background), check the
   public log has no secrets, check the app is healthy.

## Adding a secret later

Add a field to the project's item in vault CI (`scripts/pass-item.sh`), add
one `NAME: pass://CI/<item>/<field>` line to the load step and read
`steps.pass.outputs.NAME`. Nothing changes in GitHub.

## Yearly rotation (developer's job)

```bash
bash ~/.claude/skills/cicd-proton-pass/scripts/pass-token.sh rotate
```

Renews `ci-github` for a year (the old value stops working at once), saves it
in Dev Keys and re-sets `PROTON_PASS_TOKEN` on every repo in the item's
`repos` field. `pass-cli personal-access-token list` shows the expiry.
