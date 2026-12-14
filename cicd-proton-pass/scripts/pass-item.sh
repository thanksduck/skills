#!/usr/bin/env bash
# Creates (if needed) a note item in a Proton Pass vault folder and sets its
# fields without printing any value. Re-running updates fields in place.
#
# Usage:
#   pass-item.sh [--vault CI] --folder <folder> --title <item title> [--note <text>] FIELD...
# FIELD forms (secret fields are stored hidden):
#   name=file:<path>     the file, base64 on one line (keystores, .p8, .p12)
#   name=env:<VAR>       value of an environment variable
#   name=pass://v/i/f    copied from another Proton Pass field
#   name=prompt          typed by the user, hidden
#   name=text:<value>    non-secret, stored as a text field
# Ends by printing each field's length, never its value.
set -euo pipefail

VAULT=CI FOLDER="" TITLE="" NOTE="Read by GitHub Actions. See the project's docs/ci-cd.md."
FIELDS=()
while [[ $# -gt 0 ]]; do
  case "$1" in
    --vault) VAULT="$2"; shift 2 ;;
    --folder) FOLDER="$2"; shift 2 ;;
    --title) TITLE="$2"; shift 2 ;;
    --note) NOTE="$2"; shift 2 ;;
    *=*) FIELDS+=("$1"); shift ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done
[[ -n "$TITLE" && ${#FIELDS[@]} -gt 0 ]] || { sed -n 2,14p "$0"; exit 2; }
[[ "$TITLE" != */* ]] || { echo "✗ no '/' in titles (breaks pass:// refs)" >&2; exit 2; }

pass-cli info >/dev/null 2>&1 || { echo "✗ run pass-cli login first" >&2; exit 1; }

if ! grep -qE ": $VAULT\$" <<<"$(pass-cli vault list)"; then
  pass-cli vault create --name "$VAULT" >/dev/null && echo "▸ created vault $VAULT"
fi

folder_id() {
  pass-cli folder list --vault-name "$VAULT" --output json |
    jq -r --arg n "$1" '.[] | select(.content.name == $n) | .id' | head -1
}
FID=""
if [[ -n "$FOLDER" ]]; then
  FID=$(folder_id "$FOLDER")
  if [[ -z "$FID" ]]; then
    pass-cli folder create --vault-name "$VAULT" --name "$FOLDER" >/dev/null
    FID=$(folder_id "$FOLDER"); echo "▸ created folder $VAULT/$FOLDER"
  fi
fi

if ! pass-cli item view --vault-name "$VAULT" --item-title "$TITLE" >/dev/null 2>&1; then
  pass-cli item create note --vault-name "$VAULT" ${FID:+"--folder-id=$FID"} \
    --title "$TITLE" --note "$NOTE" >/dev/null
  echo "▸ created item $VAULT/$TITLE"
fi

hidden=() text=() names=()
for f in "${FIELDS[@]}"; do
  name="${f%%=*}" spec="${f#*=}"
  case "$spec" in
    file:*) p="${spec#file:}"; [[ -f "$p" ]] || { echo "✗ $p not found" >&2; exit 1; }
            hidden+=(--field "$name=$(base64 -i "$p" | tr -d '\n')") ;;
    env:*) var="${spec#env:}"; v="${!var:-}"; [[ -n "$v" ]] || { echo "✗ \$$var is empty" >&2; exit 1; }
           hidden+=(--field "$name=$v") ;;
    pass://*) hidden+=(--field "$name=$(pass-cli item view "$spec")") ;;
    prompt) read -rsp "  $TITLE / $name (hidden): " v; echo
            [[ -n "$v" ]] || { echo "✗ empty" >&2; exit 1; }
            hidden+=(--field "$name=$v") ;;
    text:*) text+=(--field "$name=${spec#text:}") ;;
    *) echo "✗ $name: use file:, env:, pass://, prompt or text:" >&2; exit 2 ;;
  esac
  names+=("$name")
done
unset v
[[ ${#hidden[@]} -eq 0 ]] || pass-cli item update --vault-name "$VAULT" --item-title "$TITLE" --field-type hidden "${hidden[@]}" >/dev/null
[[ ${#text[@]} -eq 0 ]] || pass-cli item update --vault-name "$VAULT" --item-title "$TITLE" --field-type text "${text[@]}" >/dev/null

for n in "${names[@]}"; do
  echo "✓ pass://$VAULT/$TITLE/$n  ($(pass-cli item view "pass://$VAULT/$TITLE/$n" | tr -d '\n' | wc -c | tr -d ' ') chars)"
done
