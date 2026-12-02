#!/bin/sh
# The OpenAI API's cost this calendar month (UTC) as a deskdash meter: spent against your budget, as a budget.
#
# UNVERIFIED: written from OpenAI's API reference (GET /v1/organization/costs, read 2026-12-02) and checked only
# against the made-up response beside it (openai-api-cost.fixture.json); it has not been run against a real account.
#
#   GET https://api.openai.com/v1/organization/costs?start_time=<unix s>&bucket_width=1d&limit=31[&page=]
#   -> {"object": "page", "data": [{"object": "bucket", "start_time", "end_time",
#        "results": [{"object": "organization.costs.result", "amount": {"value": 0.06, "currency": "usd"}, ...}]}],
#       "has_more": false, "next_page": null}
#
# Notes from the docs, where they leave room for doubt:
#   - `amount.value` is "the monetary value in its associated currency"; the docs do not say dollars rather than
#     cents in words. Their example (0.06 usd) reads as dollars, and this takes it so. Compare the first figure with
#     the usage page of your OpenAI dashboard: if it is 100 times too large, divide by 100 below.
#   - The example authenticates with "Authorization: Bearer $OPENAI_ADMIN_KEY": an Admin key (platform settings →
#     Admin keys), not a project key.
#
# The key, never written anywhere by this script and never on a command line (curl reads the header from stdin):
#   - $OPENAI_ADMIN_KEY, or else
#   - your login Keychain item "deskdash-openai-admin". Create it once; `security` asks for the key without echoing:
#         security add-generic-password -a "$USER" -s deskdash-openai-admin -w
# The budget: $OPENAI_BUDGET_USD (for example 100), for the bar and the "/ $100"; without it, the amount alone.
#
# Writes ~/.local/state/deskdash/meters/openai-api.json ($DESKDASH_METERS_DIR to write elsewhere), atomically.
# Run it on a timer: local.deskdash.meter.example.plist. Needs curl and jq (both in macOS 15 and later); `date -v` is
# macOS's.
#
#   openai-api-cost.sh                        fetch and write
#   openai-api-cost.sh --fixture FILE         write from a saved response instead, without a key or the network
set -eu

name=openai-api
dir=${DESKDASH_METERS_DIR:-$HOME/.local/state/deskdash/meters}
start=$(date -u +%Y-%m-01T00:00:00Z)
next=$(date -u -v1d -v+1m +%Y-%m-01T00:00:00Z)
from=$(date -u -j -f %Y-%m-%dT%H:%M:%SZ "$start" +%s)
seconds=$(( $(date -u -j -f %Y-%m-%dT%H:%M:%SZ "$next" +%s) - from ))

if [ "${1:-}" = --fixture ]; then
  pages=$(cat "$2")
else
  key=${OPENAI_ADMIN_KEY:-$(security find-generic-password -s deskdash-openai-admin -w 2>/dev/null || true)}
  [ -n "$key" ] || { echo "no key: set OPENAI_ADMIN_KEY or create the Keychain item deskdash-openai-admin" >&2; exit 1; }
  pages="" page=""
  for _ in 1 2 3 4 5; do  # a month is one page of 31 daily buckets; a few more in case the API pages sooner
    url="https://api.openai.com/v1/organization/costs?start_time=$from&bucket_width=1d&limit=31"
    [ -z "$page" ] || url="$url&page=$(printf '%s' "$page" | jq -sRr @uri)"
    response=$(printf 'Authorization: Bearer %s\n' "$key" |
      curl --silent --show-error --fail-with-body --max-time 30 -H @- "$url") ||
      { echo "OpenAI: $response" >&2; exit 1; }
    pages="$pages$response"
    page=$(printf '%s' "$response" | jq -r 'if .has_more == true then .next_page // "" else "" end')
    [ -n "$page" ] || break
  done
fi

# Every page's buckets (a fixture may hold one response or several, one after another).
meter=$(printf '%s' "$pages" | jq -s --argjson now "$(date +%s)" --arg next "$next" --argjson seconds "$seconds" \
  --arg budget "${OPENAI_BUDGET_USD:-}" '
  if all(.[]; (.data | type) == "array") | not then error("unexpected response: no data array") else . end
  | [.[].data[].results[]?.amount | select(. != null)] as $amounts
  | if any($amounts[]; (.currency // "usd" | ascii_downcase) != "usd")
    then error("a cost in a currency other than USD: not summed") else . end
  | ([$amounts[].value | tonumber] | add // 0) as $usd
  | {id: "openai-api-month", name: "OpenAI API", label: "This month", kind: "budget",
     value: ($usd * 100 | round / 100), unit: "USD", resetsAt: $next, windowSeconds: $seconds, updatedAt: $now}
  + (if ($budget | test("^[0-9]+(\\.[0-9]+)?$")) and ($budget | tonumber) > 0 then {limit: ($budget | tonumber)} else {} end)')

mkdir -p "$dir"
printf '%s\n' "$meter" > "$dir/.$name.tmp.$$"
mv "$dir/.$name.tmp.$$" "$dir/$name.json"
