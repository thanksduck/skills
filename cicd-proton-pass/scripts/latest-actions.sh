#!/usr/bin/env bash
# Prints `uses: owner/repo@<sha> # <version>` for the latest release of each
# action, ready to paste. Proton's actions: their release tags ship without
# dist/, so they are pinned to the newest main commit that has dist/index.js.
#
# Usage: latest-actions.sh [owner/repo ...]   (default: the usual set)
set -euo pipefail

DEFAULT=(
  actions/checkout oven-sh/setup-bun actions/setup-node actions/setup-java
  gradle/actions actions/upload-artifact actions/download-artifact actions/cache
  google-github-actions/auth tailscale/github-action
  protonpass/load-secret-action protonpass/install-cli-action
)
REPOS=("$@"); [[ ${#REPOS[@]} -gt 0 ]] || REPOS=("${DEFAULT[@]}")

has_dist() { gh api "repos/$1/contents/dist/index.js?ref=$2" -q .size >/dev/null 2>&1; }

for r in "${REPOS[@]}"; do
  tag=$(gh release view -R "$r" --json tagName -q .tagName 2>/dev/null || gh api "repos/$r/tags" -q '.[0].name')
  sha=$(gh api "repos/$r/commits/$tag" -q .sha)
  note="$tag"
  if [[ "$r" == protonpass/* ]] && ! has_dist "$r" "$sha"; then
    sha=""
    for c in $(gh api "repos/$r/commits?per_page=20" -q '.[].sha'); do
      if has_dist "$r" "$c"; then sha=$c; break; fi
    done
    [[ -n "$sha" ]] || { echo "# $r: no recent main commit with dist/index.js" >&2; continue; }
    note="main $(gh api "repos/$r/commits/$sha" -q '.commit.author.date[:10]'); $tag has no dist/"
  fi
  echo "uses: $r@$sha # $note"
done
