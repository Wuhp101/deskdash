#!/bin/sh
# The Anthropic API's cost this calendar month (UTC) as a deskdash meter: spent against your budget, as a budget.
#
# UNVERIFIED: written from Anthropic's Admin API reference (GET /v1/organizations/cost_report, read 2026-12-02) and
# checked only against the made-up response beside it (anthropic-api-cost.fixture.json); it has not been run against
# a real account.
#
#   GET https://api.anthropic.com/v1/organizations/cost_report?starting_at=<RFC 3339>&bucket_width=1d&limit=31[&page=]
#   -> {"data": [{"starting_at", "ending_at", "results": [{"amount": "123.45", "currency": "USD", ...}]}],
#       "has_more": false, "next_page": null}
#
# Notes from the docs, where they leave room for doubt:
#   - `amount` is "in lowest currency units (e.g. cents) as a decimal string": "123.45" is $1.23. This divides by 100.
#   - The page is marked legacy and points new integrations to GET /v1/organizations/analytics/cost, whose response
#     this script does not read. If cost_report stops answering, that is the endpoint to move to.
#   - The page's example authenticates with "Authorization: Bearer"; earlier Admin API docs used "x-api-key". This
#     sends Bearer. It needs an Admin key (sk-ant-admin..., Console → Settings → Admin keys); an ordinary API key is
#     not expected to read organization costs, though this page does not say so in words.
#
# The key, never written anywhere by this script and never on a command line (curl reads the headers from stdin):
#   - $ANTHROPIC_ADMIN_KEY, or else
#   - your login Keychain item "deskdash-anthropic-admin". Create it once; `security` asks for the key without echoing:
#         security add-generic-password -a "$USER" -s deskdash-anthropic-admin -w
# The budget: $ANTHROPIC_BUDGET_USD (for example 100), for the bar and the "/ $100"; without it, the amount alone.
#
# Writes ~/.local/state/deskdash/meters/anthropic-api.json ($DESKDASH_METERS_DIR to write elsewhere), atomically.
# Run it on a timer: local.deskdash.meter.example.plist. Needs curl and jq (both in macOS 15 and later); `date -v` is
# macOS's.
#
#   anthropic-api-cost.sh                     fetch and write
#   anthropic-api-cost.sh --fixture FILE      write from a saved response instead, without a key or the network
set -eu

name=anthropic-api
dir=${DESKDASH_METERS_DIR:-$HOME/.local/state/deskdash/meters}
start=$(date -u +%Y-%m-01T00:00:00Z)
next=$(date -u -v1d -v+1m +%Y-%m-01T00:00:00Z)
seconds=$(( $(date -u -j -f %Y-%m-%dT%H:%M:%SZ "$next" +%s) - $(date -u -j -f %Y-%m-%dT%H:%M:%SZ "$start" +%s) ))

if [ "${1:-}" = --fixture ]; then
  pages=$(cat "$2")
else
  key=${ANTHROPIC_ADMIN_KEY:-$(security find-generic-password -s deskdash-anthropic-admin -w 2>/dev/null || true)}
  [ -n "$key" ] || { echo "no key: set ANTHROPIC_ADMIN_KEY or create the Keychain item deskdash-anthropic-admin" >&2; exit 1; }
  pages="" page=""
  for _ in 1 2 3 4 5; do  # a month is one page of 31 daily buckets; a few more in case the API pages sooner
    url="https://api.anthropic.com/v1/organizations/cost_report?starting_at=$start&bucket_width=1d&limit=31"
    [ -z "$page" ] || url="$url&page=$(printf '%s' "$page" | jq -sRr @uri)"
    response=$(printf 'Authorization: Bearer %s\nanthropic-version: 2023-06-01\n' "$key" |
      curl --silent --show-error --fail-with-body --max-time 30 -H @- "$url") ||
      { echo "Anthropic: $response" >&2; exit 1; }
    pages="$pages$response"
    page=$(printf '%s' "$response" | jq -r 'if .has_more == true then .next_page // "" else "" end')
    [ -n "$page" ] || break
  done
fi

# Every page's buckets (a fixture may hold one response or several, one after another).
meter=$(printf '%s' "$pages" | jq -s --argjson now "$(date +%s)" --arg next "$next" --argjson seconds "$seconds" \
  --arg budget "${ANTHROPIC_BUDGET_USD:-}" '
  if all(.[]; (.data | type) == "array") | not then error("unexpected response: no data array") else . end
  | [.[].data[].results[]?] as $results
  | if any($results[]; (.currency // "USD" | ascii_upcase) != "USD")
    then error("a cost in a currency other than USD: not summed") else . end
  | (([$results[].amount | tonumber] | add // 0) / 100) as $usd  # cents to dollars
  | {id: "anthropic-api-month", name: "Anthropic API", label: "This month", kind: "budget",
     value: ($usd * 100 | round / 100), unit: "USD", resetsAt: $next, windowSeconds: $seconds, updatedAt: $now}
  + (if ($budget | test("^[0-9]+(\\.[0-9]+)?$")) and ($budget | tonumber) > 0 then {limit: ($budget | tonumber)} else {} end)')

mkdir -p "$dir"
printf '%s\n' "$meter" > "$dir/.$name.tmp.$$"
mv "$dir/.$name.tmp.$$" "$dir/$name.json"
