#!/bin/sh
# OpenRouter credits as a deskdash meter: what is left of the credits bought, as a balance.
#
# UNVERIFIED: written from OpenRouter's API reference (GET /api/v1/credits, read 2026-12-02) and checked only against
# the made-up response beside it (openrouter-credits.fixture.json); it has not been run against a real account. If it
# fails, `--fixture` and the notes below show where to look.
#
#   GET https://openrouter.ai/api/v1/credits    Authorization: Bearer <key>
#   -> {"data": {"total_credits": 100.5, "total_usage": 25.75}}   ("Total credits purchased", "Total credits used")
#
# Notes from the docs:
#   - It needs a MANAGEMENT key (OpenRouter's settings → Management keys), not the key your apps use for inference:
#     the docs say "Management key required", and other keys get 403 "Only management keys can perform this operation".
#   - The docs do not say the figures are US dollars; their example values look like it, so this writes "USD". If your
#     account shows something else, change `unit` below.
#
# The key, never written anywhere by this script and never on a command line (curl reads the header from stdin):
#   - $OPENROUTER_MANAGEMENT_KEY, or else
#   - your login Keychain item "deskdash-openrouter". Create it once; `security` asks for the key without echoing it:
#         security add-generic-password -a "$USER" -s deskdash-openrouter -w
#
# Writes ~/.local/state/deskdash/meters/openrouter.json ($DESKDASH_METERS_DIR to write elsewhere), atomically.
# Run it on a timer: local.deskdash.meter.example.plist. Needs curl and jq (both in macOS 15 and later).
#
#   openrouter-credits.sh                     fetch and write
#   openrouter-credits.sh --fixture FILE      write from a saved response instead, without a key or the network
set -eu

name=openrouter
dir=${DESKDASH_METERS_DIR:-$HOME/.local/state/deskdash/meters}

if [ "${1:-}" = --fixture ]; then
  response=$(cat "$2")
else
  key=${OPENROUTER_MANAGEMENT_KEY:-$(security find-generic-password -s deskdash-openrouter -w 2>/dev/null || true)}
  [ -n "$key" ] || { echo "no key: set OPENROUTER_MANAGEMENT_KEY or create the Keychain item deskdash-openrouter" >&2; exit 1; }
  response=$(printf 'Authorization: Bearer %s\n' "$key" |
    curl --silent --show-error --fail-with-body --max-time 30 -H @- https://openrouter.ai/api/v1/credits) ||
    { echo "OpenRouter: $response" >&2; exit 1; }
fi

meter=$(printf '%s' "$response" | jq --argjson now "$(date +%s)" '
  .data as $d
  | if ($d.total_credits | type) != "number" or ($d.total_usage | type) != "number"
    then error("unexpected response: no data.total_credits / data.total_usage") else . end
  | {id: "openrouter", name: "OpenRouter", label: "Credits", kind: "balance",
     value: (($d.total_credits - $d.total_usage) * 100 | round / 100),
     unit: "USD", updatedAt: $now}
  + (if $d.total_credits > 0 then {limit: $d.total_credits} else {} end)')

mkdir -p "$dir"
printf '%s\n' "$meter" > "$dir/.$name.tmp.$$"
mv "$dir/.$name.tmp.$$" "$dir/$name.json"
