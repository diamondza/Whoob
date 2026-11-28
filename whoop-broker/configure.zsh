#!/bin/zsh
set -eu
umask 077

destination="$HOME/.config/geniemax"
printf 'WHOOP Client ID: '
IFS= read -r client_id
printf 'WHOOP Client Secret (hidden): '
IFS= read -rs client_secret
printf '\n'
if [[ -z "$client_id" || -z "$client_secret" ]]; then
  printf 'Both fields are required.\n' >&2
  exit 1
fi

mkdir -p "$destination"
temporary="$(mktemp "$destination/whoop.XXXXXX")"
trap 'rm -f "$temporary"' EXIT
printf 'WHOOP_CLIENT_ID=%s\nWHOOP_CLIENT_SECRET=%s\n' "$client_id" "$client_secret" > "$temporary"
mv -f "$temporary" "$destination/whoop.env"
printf 'Saved the WHOOP credentials for the local broker.\n'
