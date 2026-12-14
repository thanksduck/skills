#!/usr/bin/env bash
# The one Proton Pass token GitHub Actions uses ("ci-github", viewer on vault
# CI), kept in Dev Keys / CI / "Proton Pass CI token (github)" with fields
# token, pat_id, repos (comma list of owner/repo that hold it). Never printed.
#
#   pass-token.sh add-repo <owner/repo>   environment `production` (default branch
#                                         + v* tags), token created if missing,
#                                         PROTON_PASS_TOKEN set, repo recorded
#   pass-token.sh rotate                  renew for 1y, re-set it on every recorded repo
#   pass-token.sh status                  expiry, grants, recorded repos
#
# Needs pass-cli login and a gh account with admin on each repo.
set -euo pipefail

NAME="${PAT_NAME:-ci-github}"
VAULT="${CI_VAULT:-CI}"
TITLE="Proton Pass CI token (github)"
REF="pass://Dev Keys/$TITLE"
HERE="$(cd "$(dirname "$0")" && pwd)"

has_token() { pass-cli item view "$REF/token" >/dev/null 2>&1; }
repos() { pass-cli item view "$REF/repos" 2>/dev/null | tr ',' '\n' | sed '/^$/d' || true; }

save_token() { # $1 = JSON from pat create/renew (on stdin)
  local out tok id
  out=$(cat); tok=$(jq -r '.env_var // .token // empty' <<<"$out"); id=$(jq -r '.pat_id // empty' <<<"$out")
  case "$tok" in pst_*::*) ;; *) echo "✗ unexpected token output from pass-cli" >&2; exit 1 ;; esac
  TOK="$tok" PAT_ID="$id" bash "$HERE/pass-item.sh" --vault "Dev Keys" --folder CI --title "$TITLE" \
    --note "Proton Pass personal access token '$NAME', viewer on vault '$VAULT'. GitHub secret PROTON_PASS_TOKEN (environment production) on the repos in 'repos'. Rotate yearly: pass-token.sh rotate." \
    token=env:TOK pat_id=env:PAT_ID "expires=text:$(date -v+1y +%F 2>/dev/null || date -d '+1 year' +%F)" >/dev/null
  echo "✓ token saved in Dev Keys / CI / $TITLE"
}

set_secret() { # $1 = owner/repo
  pass-cli item view "$REF/token" | tr -d '\n' | gh secret set PROTON_PASS_TOKEN --env production -R "$1"
  echo "✓ PROTON_PASS_TOKEN set on $1 (production)"
}

admin_on() { [[ "$(gh api "repos/$1" -q .permissions.admin 2>/dev/null)" == true ]]; }

case "${1:-}" in
  add-repo)
    R="${2:?owner/repo}"
    admin_on "$R" || { echo "✗ active gh account ($(gh api user -q .login)) is not an admin on $R; gh auth switch" >&2; exit 1; }
    if ! has_token; then
      pass-cli personal-access-token create --name "$NAME" --expiration 1y --output json | save_token
      pass-cli personal-access-token access grant --personal-access-token-name "$NAME" --vault-name "$VAULT" --role viewer >/dev/null
      echo "✓ $NAME: viewer on vault $VAULT"
    fi
    DEF=$(gh api "repos/$R" -q .default_branch)
    gh api -X PUT "repos/$R/environments/production" \
      -F "deployment_branch_policy[protected_branches]=false" -F "deployment_branch_policy[custom_branch_policies]=true" >/dev/null
    existing=$(gh api "repos/$R/environments/production/deployment-branch-policies" -q '.branch_policies[] | .type + ":" + .name')
    grep -qx "branch:$DEF" <<<"$existing" || gh api -X POST "repos/$R/environments/production/deployment-branch-policies" -f name="$DEF" -f type=branch >/dev/null
    grep -qx 'tag:v*' <<<"$existing" || gh api -X POST "repos/$R/environments/production/deployment-branch-policies" -f name='v*' -f type=tag >/dev/null
    echo "✓ environment production on $R ($DEF, v* tags)"
    set_secret "$R"
    list=$( (repos; echo "$R") | sort -u | paste -sd, -)
    pass-cli item update --vault-name "Dev Keys" --item-title "$TITLE" --field-type text --field "repos=$list" >/dev/null
    echo "✓ recorded repos: $list"
    ;;
  rotate)
    has_token || { echo "✗ no token item yet; run add-repo first" >&2; exit 1; }
    pass-cli personal-access-token renew --personal-access-token-name "$NAME" --expiration 1y --output json | save_token
    fail=0
    while read -r R; do
      if admin_on "$R"; then set_secret "$R"; else echo "✗ $R: not admin with $(gh api user -q .login); switch account and run: pass-token.sh add-repo $R"; fail=1; fi
    done < <(repos)
    exit $fail
    ;;
  status)
    pass-cli personal-access-token list | grep -F "$NAME" | sed -E 's/\[[^]]+\]/[id]/' || echo "no token named $NAME"
    pass-cli personal-access-token access list-access --personal-access-token-name "$NAME" 2>/dev/null | sed -E 's/\[[^]]+\]/[id]/' | grep -v '^$' || true
    echo "repos: $(repos | paste -sd, -)"
    ;;
  *) sed -n 2,13p "$0"; exit 2 ;;
esac
