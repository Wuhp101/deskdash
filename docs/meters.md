# Meters: show any limit on the limits widget

A **meter** is one number you watch run down or fill up: a plan's window that resets, prepaid credits, a monthly
budget. deskdash's limits widget draws every meter it finds. Claude's and Codex's plan limits are built in; anything
else is a small JSON file you write, with a script of your own, into

    ~/.local/state/deskdash/meters/

Every `*.json` file there holding one meter object, or an array of them, is shown on the desktop widgets within a
minute (the feeder, `deskdash widgets`, reads the folder each time it writes the widgets' feed: every 10 s on power,
30 s on battery). deskdash never sees your keys or passwords: your script calls your provider with your credentials
and writes only the numbers.

Check what deskdash makes of your files:

    deskdash meters

It prints every meter as the widget would show it, and what is wrong with any file. The feeder logs the same problems
once per version of a file, in `~/Library/Logs/deskdash-widgets.log`. `deskdash meters --dir DIR` reads another
folder instead, to try a script out before it writes into the real one.

deskdash Widgets.app's **Meters** tab lists every meter found, where it came from (built in, or which file) and when it
last reported, and keeps your choices for the widgets: hide a meter or a whole group, put groups and meters in order,
rename a header or a meter, and choose which meter of a group the small sizes show (the tightest, or one you pick).
The choices are kept in `~/.local/state/deskdash/widgets/meters.json`, beside `pages.json`; the feed still carries
every meter, so a hidden one is only hidden, and `deskdash meters` marks it.

## Measured plan alerts

Choose a remaining percentage or Off in **Sources → Limits**. The default is 20%.
A plan window must report strictly less than the threshold. A projection alone does
not trigger an alert. The Mac dashboard and foreground iPhone app baseline their
first reading and suppress repeats through brief gaps. They rearm after recovery
or a new window. Readings older than six hours and expired windows do not trigger.
The alert names the affected window. Meter colors retain their own display rules.

When sharing plan readings, the Mac includes the result of its threshold comparison.
For the same subscription across Macs, use matching thresholds. The iPhone follows
the source of the selected reading. Legacy built-in readings use 20%. Custom meters
on iPhone alert at their measured critical level.

## Sharing plan limits across Macs

In **Sources → Limits**, use the same account number for Macs sharing a Claude or Codex allowance.
The default is 1 for each provider. If another Mac uses a separate subscription, change its number for that
provider. This labels the readings already on disk. It does not sign in, switch accounts, identify a user,
or distinguish simultaneous logins in different local homes. The corresponding settings are
`limits.claudeAccount` and `limits.codexAccount`.

The newest compatible reading wins for a given ID and slot. Slots 2 through 99 append a suffix such as
`#2` to the ID, group and display name. Reserve these suffixes when writing your own IDs.
When sharing, use generic IDs, names and group labels. A file's basename is the default ID, so provide
an explicit ID if its name is sensitive. The receiving Mac and iPhone can show which Mac supplied a reading.
The time of the reading stays unchanged when another Mac relays it.

## The fields

| Field | Required | What it is |
|---|---|---|
| `kind` | yes | `"window"`, `"balance"` or `"budget"` (below) |
| `value` | yes | window: percent **used** (0-100). balance: what is **left**. budget: what is **spent** |
| `account` | no | Integer from 1 to 99. Default 1. Use matching numbers for the same allowance. |
| `id` | no | Stable and unique. Default: the file's name without `.json` (`name-2`, `name-3`... for the second and later meters in an array) |
| `name` | no | The header: `"OpenRouter"`. Default: the id. Meters of one group show the first one's name |
| `label` | no | Beside or above the figure: `"Credits"`, `"This month"` |
| `limit` | no | balance: what it started from (gives the bar). budget: the budget (gives the bar and "/ $100"). window: unused. Positive |
| `unit` | no | `"%"`, a three-letter currency code (`"USD"` → `$12.40`, `"EUR"` → `€12.40`, `"CHF"` → `12.40 CHF`), or a word (`"credits"` → `1,250 credits`). Display only. Default: `"%"` for a window |
| `resetsAt` | no | When the period ends: ISO 8601 (`"2026-12-31T16:00:00Z"`) or epoch seconds or milliseconds |
| `windowSeconds` | no | The period's length, with `resetsAt`: gives the even-pace tick, the "runs out" estimate, and the next reset once this one passes |
| `updatedAt` | no | When your source reported the numbers (same date forms). Default: the file's modification time. Shown when old |
| `group` | no | Meters with the same group share one header (an API's spend and its prepaid credits). Default: each meter alone |
| `plan` | no | Shown after the name in the header |
| `warnBelow`, `critBelow` | no | Amber and red below these amounts **left**, in the meter's own unit, in place of 20% and 10% (below) |

Numbers may be JSON numbers or strings holding one (`"12.40"`). Unknown fields are ignored, so a newer deskdash can add
fields without breaking your files. `null` is the same as leaving a field out.

### The three kinds

- **window**: a share of a period that resets (a plan's 5 hours or week, requests per day). The figure is the percent
  **left**; the bar is what is left, with a white tick where an even pace would leave it; the note says when it
  resets, or when it runs out first at the pace so far.
- **balance**: an amount left that only goes down until you top it up (prepaid credits). The figure is the amount left
  (`$12.40`, `1,250 credits`), never a percent. The bar appears only with a `limit`. With `resetsAt` and
  `windowSeconds` and a `limit` it is a grant that refills to `limit` at each reset (monthly free credits).
- **budget**: an amount spent against a ceiling for a period (API spend this month). The figure is what is spent, then
  `/ $100`; the bar shows what is **left** of the budget, like every other bar on the page, so all bars run down.

### Color

Each meter's share left decides its color, the same for all three kinds: green; **amber** under 20% left, or when at
the pace so far it runs out before the reset; **red** under 10% left, or a balance at or below zero. A balance or budget
without a `limit` has no share: it stays green unless you give `warnBelow`/`critBelow`. Those compare the amount left in
the meter's own terms: percent left for a window, the amount for a balance, the budget less what is spent for a budget.

### Notes under the bar

"Resets in 3h 12m" (or "Resets Fri 14:00" more than a day out), "Runs out in 5h" when the pace beats the reset,
"Awaiting fresh usage" when `resetsAt` has passed and nothing newer has been written (the previous reading stays
on file, with no figure, pace estimate or low-balance alert for the new period), and "Reported 12d ago" when there is nothing else to say and `updatedAt`
is more than 6 hours old.

The desktop display and widgets use the report timestamp to estimate when an allowance runs out.
They skip estimates for unknown sample times, timestamps over two minutes ahead, readings more than an
hour old, or projected exhaustion times that have already passed. Display refreshes do not advance the
estimate. Built-in Claude and Codex quota reports require a source timestamp. Codex log modification
times, unrelated quota IDs, and malformed percentages are not evidence of current plan usage.

### Which meters each size shows

Groups are ordered: the first (Claude's, when you have it; else your first file's) leads, and the others follow,
tightest first, unless you set an order in the app's Meters tab. The small widget shows the first group's tightest meter large and two more in a line each; the medium,
one group's first two meters, or two or three groups' tightest side by side; the large and extra large show one or two
groups whole, more as cards or a list. What does not fit is left out, never squeezed.

## Rules for writers

1. **Write atomically**: write to a temporary file in the same folder, then rename it over the old one (`mv` does), so
   deskdash never reads half a file. An empty file is skipped quietly; a half-written one is reported and skipped.
2. **Keep it small**: a few hundred bytes. Files over 64 KB are not read; at most 50 meters a file are shown.
3. **Update `updatedAt`** each time you fetch, with when the numbers were true, so stale numbers look stale.
4. **Keep `id` stable** and unique across your files. An id already shown (Claude's and Codex's are `claude-5h`,
   `claude-week`, `claude-week-<model>`, `chatgpt-5h`, `chatgpt-week`) is left out.
5. **No secrets in the file**: it is read by deskdash and copied into the widgets' feed. Numbers and names only.
6. To remove a meter, delete its file. Files are read in name order, which is also the order within the page.

## Worked examples

All numbers here are made up. Each writes one file by hand; in practice your script fetches the numbers from your
provider (with your own key, from your Keychain or environment) and runs on a timer, for example a LaunchAgent with
`StartInterval` 600.

### A subscription window

A plan that allows a share of requests a day, reset at midnight UTC:

```sh
dir=~/.local/state/deskdash/meters; mkdir -p "$dir"
cat > "$dir/.gemini.tmp" <<EOF
{
  "id": "gemini-daily",
  "name": "Gemini",
  "label": "Requests today",
  "kind": "window",
  "value": 63,
  "resetsAt": "$(date -u -v+1d +%Y-%m-%dT00:00:00Z)",
  "windowSeconds": 86400,
  "updatedAt": $(date +%s)
}
EOF
mv "$dir/.gemini.tmp" "$dir/gemini.json"
```

Shows "37%" left, a bar with the even-pace tick, and "Resets in …". (`date -v` is macOS's; on Linux use
`date -u -d tomorrow +%Y-%m-%dT00:00:00Z`.) The temporary file starts with a dot, so it is never read itself.

### A prepaid balance

Credits that only go down, $50 bought, amber under $10 and red under $5 left:

```sh
dir=~/.local/state/deskdash/meters; mkdir -p "$dir"
printf '{"id":"openrouter","name":"OpenRouter","label":"Credits","kind":"balance","value":12.40,"limit":50,"unit":"USD","warnBelow":10,"critBelow":5,"updatedAt":%s}\n' \
  "$(date +%s)" > "$dir/.openrouter.tmp" && mv "$dir/.openrouter.tmp" "$dir/openrouter.json"
```

Shows "$12.40" with a bar a quarter full. Leave out `limit` and it shows the amount alone, no bar.

### A monthly budget

API spend this month against a $100 budget, with the month's end as the reset, and the account's prepaid credits in
the same group, so they share one header:

```sh
dir=~/.local/state/deskdash/meters; mkdir -p "$dir"
start=$(date -u +%Y-%m-01T00:00:00Z)
end=$(date -u -v1d -v+1m +%Y-%m-%dT00:00:00Z)
seconds=$(( $(date -u -j -f %Y-%m-%dT%H:%M:%SZ "$end" +%s) - $(date -u -j -f %Y-%m-%dT%H:%M:%SZ "$start" +%s) ))
cat > "$dir/.api.tmp" <<EOF
[
  {"id": "api-spend", "group": "api", "name": "Example API", "label": "This month", "kind": "budget",
   "value": 31.20, "limit": 100, "unit": "USD", "resetsAt": "$end", "windowSeconds": $seconds, "updatedAt": $(date +%s)},
  {"id": "api-credits", "group": "api", "name": "Example API", "label": "Prepaid", "kind": "balance",
   "value": 1250, "unit": "credits", "updatedAt": $(date +%s)}
]
EOF
mv "$dir/.api.tmp" "$dir/api.json"
```

Shows "$31.20 / $100", a bar of what is left, the even-pace tick for the day of the month, and "Runs out …" in amber if
the month's spending so far would use it all before the month ends.

## Ready-made scripts

`examples/meters/` holds scripts for three providers. Each reads its key from your login Keychain (or an environment
variable), calls only the provider's documented endpoint, and writes one meter file atomically; the key never goes on
a command line or into the file. `local.deskdash.meter.example.plist` runs one every 15 minutes.

| Script | Meter | Endpoint (from the provider's docs, read 2026-12-02) | Key | Status |
|---|---|---|---|---|
| `openrouter-credits.sh` | balance: credits left of credits bought | `GET https://openrouter.ai/api/v1/credits` | a management key | **unverified** |
| `anthropic-api-cost.sh` | budget: this month's cost (UTC), against `ANTHROPIC_BUDGET_USD` | `GET https://api.anthropic.com/v1/organizations/cost_report` (marked legacy) | an Admin key | **unverified** |
| `openai-api-cost.sh` | budget: this month's cost (UTC), against `OPENAI_BUDGET_USD` | `GET https://api.openai.com/v1/organization/costs` | an Admin key | **unverified** |

**Unverified** means: none has been run against a real account. Each was checked only without a key: its shell
syntax, its `jq` filter against a made-up response saved beside it (`*.fixture.json`), the request it would send
(through a stand-in `curl`), and the file it writes read by `deskdash meters` without a problem.
`examples/meters/check.sh` repeats those checks. Each script's header names what its provider's docs leave open
(OpenRouter's unit; Anthropic's amounts in cents and the newer analytics endpoint; OpenAI's unit). If you run one
against your account, compare its figure with the provider's own dashboard, and please report what you find.

## For contributors

The model is `Meter` in `Sources/deskdash/Meter.swift` (Foundation only; compiled into the widget too), the parser
`MeterFile.parse`, the folder reader `MeterFiles` in `Sources/deskdash/Meters.swift`, and the Meters tab's choices
`MeterPrefs` (also in `Meter.swift`; tests in `Tests/deskdashTests/MeterPrefsTests.swift`). `swift test` runs the table of
cases in `Tests/deskdashTests/MeterTests.swift`: add a row there for any change to parsing or to how a meter reads.
Built-in adapters (`Meter.adapt`) are only for sources deskdash can read from disk without credentials; anything that
needs a login, a token or a private endpoint belongs in the user's own script and this file protocol.
