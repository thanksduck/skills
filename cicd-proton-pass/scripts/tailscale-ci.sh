#!/usr/bin/env bash
# Tailnet side of CI, with a short-lived Tailscale API key the user gave:
#   1. tags the server tag:prod (keeps its other tags)
#   2. creates an OAuth client (scope auth_keys, tag tag:ci) straight into
#      Proton Pass: Dev Keys / Tailscale / "Tailscale <tailnet> GitHub CI"
#      — skipped when that item already has oauth_secret
#   3. copies it to CI / tailscale / "tailscale-<tailnet>" (what workflows read)
#   4. checks the client can get a token
# The tailnet POLICY (tag:ci owner + ssh rule) is edited separately, by hand
# on the HuJSON (see SKILL.md), so comments survive. This script only checks it.
# No secret is printed.
#
# Usage: tailscale-ci.sh --key-file <file with tskey-api-…> --server <hostname> [--skip-tag]
set -euo pipefail

KEYFILE="" SERVER="" SKIP_TAG=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --key-file) KEYFILE="$2"; shift 2 ;;
    --server) SERVER="$2"; shift 2 ;;
    --skip-tag) SKIP_TAG=1; shift ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done
[[ -f "$KEYFILE" && -n "$SERVER" ]] || { sed -n 2,15p "$0"; exit 2; }
K=$(tr -d '[:space:]' < "$KEYFILE")
API=https://api.tailscale.com/api/v2
ts() { curl -fsS -u "$K:" "$@"; }

# Tailnet name from the server's MagicDNS name: server.tail1234ab.ts.net → tail1234ab
DEV=$(ts "$API/tailnet/-/devices" | jq -c --arg h "$SERVER" '.devices[] | select(.hostname == $h or (.name | startswith($h + ".")))' | head -1)
[[ -n "$DEV" ]] || { echo "✗ no device named $SERVER on this tailnet" >&2; exit 1; }
TAILNET=$(jq -r '.name | split(".")[1]' <<<"$DEV")
NODE=$(jq -r .nodeId <<<"$DEV")
echo "▸ tailnet $TAILNET, server $SERVER ($(jq -r '.addresses[0]' <<<"$DEV")), tags $(jq -c '.tags // []' <<<"$DEV")"

# Policy check (JSON view; edit the HuJSON itself to change it)
POL=$(ts -H 'Accept: application/json' "$API/tailnet/-/acl")
jq -e '.tagOwners["tag:ci"]' <<<"$POL" >/dev/null && echo "✓ policy: tag:ci has an owner" || echo "✗ policy: add \"tag:ci\" to tagOwners"
jq -e '[.ssh[]? | select((.src | index("tag:ci")) and (.dst | index("tag:prod")) and .action == "accept")] | length > 0' <<<"$POL" >/dev/null \
  && echo "✓ policy: ssh rule tag:ci → tag:prod" || echo "✗ policy: add ssh rule {action: accept, src: [tag:ci], dst: [tag:prod], users: [root]}"
jq -e '[.acls[]? | select((.src | index("*")) and (.dst | index("*:*")))] | length > 0' <<<"$POL" >/dev/null \
  && echo "! policy: allow-all ACL present — tag:ci nodes can reach every device"

if [[ -z "$SKIP_TAG" ]] && ! jq -e '(.tags // []) | index("tag:prod")' <<<"$DEV" >/dev/null; then
  TAGS=$(jq -c '(.tags // []) + ["tag:prod"] | unique' <<<"$DEV")
  ts -X POST -H 'Content-Type: application/json' -d "{\"tags\":$TAGS}" "$API/device/$NODE/tags" >/dev/null
  echo "✓ $SERVER tagged $TAGS"
fi

MASTER_TITLE="Tailscale $TAILNET GitHub CI"
MASTER="pass://Dev Keys/$MASTER_TITLE"
HERE="$(cd "$(dirname "$0")" && pwd)"
if pass-cli item view "$MASTER/oauth_secret" >/dev/null 2>&1; then
  echo "✓ OAuth client already in Dev Keys / Tailscale / $MASTER_TITLE"
else
  umask 077
  TMP=$(mktemp); trap 'rm -P "$TMP" 2>/dev/null || rm -f "$TMP"' EXIT
  code=$(curl -sS -u "$K:" -X POST -H 'Content-Type: application/json' \
    -d '{"keyType":"client","description":"GitHub Actions CI","scopes":["auth_keys"],"tags":["tag:ci"]}' \
    "$API/tailnet/-/keys" -o "$TMP" -w '%{http_code}')
  [[ "$code" == 200 ]] || { echo "✗ creating OAuth client: HTTP $code $(jq -r .message "$TMP" 2>/dev/null)" >&2; exit 1; }
  TS_ID=$(jq -r .id "$TMP") TS_SECRET=$(jq -r .key "$TMP") \
    bash "$HERE/pass-item.sh" --vault "Dev Keys" --folder Tailscale --title "$MASTER_TITLE" \
      --note "Tailscale OAuth client, tailnet $TAILNET. Scope auth_keys, tag:ci. Master copy; CI reads pass://CI/tailscale-$TAILNET." \
      oauth_client_id=env:TS_ID oauth_secret=env:TS_SECRET \
      "tailnet=text:$TAILNET" scopes=text:auth_keys tags=text:tag:ci
fi

bash "$HERE/pass-item.sh" --vault CI --folder tailscale --title "tailscale-$TAILNET" \
  --note "Copy of Dev Keys / Tailscale / $MASTER_TITLE (the master). Update both when rotating." \
  "oauth_client_id=$MASTER/oauth_client_id" "oauth_secret=$MASTER/oauth_secret"

code=$(curl -sS -o /dev/null -w '%{http_code}' \
  -d "client_id=$(pass-cli item view "pass://CI/tailscale-$TAILNET/oauth_client_id")" \
  -d "client_secret=$(pass-cli item view "pass://CI/tailscale-$TAILNET/oauth_secret")" \
  "$API/oauth/token")
[[ "$code" == 200 ]] && echo "✓ OAuth client works (token exchange 200)" || { echo "✗ token exchange HTTP $code" >&2; exit 1; }
echo
echo "Workflow refs: pass://CI/tailscale-$TAILNET/oauth_client_id, pass://CI/tailscale-$TAILNET/oauth_secret"
echo "known_hosts:   $(ssh-keyscan -t ed25519 "$SERVER" 2>/dev/null | head -1)"
