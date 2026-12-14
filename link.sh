#!/usr/bin/env bash
# Link every skill in this repo into ~/.claude/skills (or $1), one symlink per skill folder, so skills that
# Claude syncs into that folder itself stay out of the repo. Safe to re-run; a real folder of the same name is
# moved to <dest>-backup/<name>-<date> first (outside the skills folder, so Claude doesn't load it twice).
set -euo pipefail
repo=$(cd "$(dirname "$0")" && pwd)
dest=${1:-$HOME/.claude/skills}
mkdir -p "$dest"
for d in "$repo"/*/; do
  name=$(basename "$d"); [[ -f $d/SKILL.md ]] || continue
  t="$dest/$name"
  if [[ -e $t && ! -L $t ]]; then mkdir -p "$dest-backup"; mv "$t" "$dest-backup/$name-$(date +%Y%m%d%H%M%S)"; fi
  ln -sfn "${d%/}" "$t"
  echo "✔ $name"
done
