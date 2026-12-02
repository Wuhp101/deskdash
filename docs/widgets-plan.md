# deskdash Widgets: from one owner's tool to anyone's

Status doc for the desktop widgets (`Widget/`, `deskdash widgets`). Written 2026-12-02. Update the "State" section at
the end of every working session: what changed, what was verified, what is next, what waits for the owner.

## Goal

Anyone with a Mac can install deskdash Widgets in a few minutes and build the desk display they want, whatever AI
tools and plans they pay for: a subscription with windows that reset (Claude, ChatGPT), credits that run down
(OpenRouter, API prepaid balance), a monthly budget (API spend), or none at all (the clock, weather, system, markets
and photos alone are worth having).

Three things measure it:

1. **Installs without a developer account.** Today it needs Xcode and an Apple Development certificate.
2. **Shows any provider's usage.** Today Claude and Codex are built in and nothing else can be added.
3. **Arranged by its user.** Today the pages are fixed; only their order and a few settings can be chosen.

## What exists (branch `desktop-widget`)

- `deskdash widgets` (`WidgetFeeder.swift`): the dashboard's services with no window, sounds or display control; slows on
  battery, stops while nobody looks. Writes `~/.local/state/deskdash/widgets/feed.json` (`WidgetFeed`).
- The widget extension (`Widget/Extension/`): eight pages (clock, music, photos, agents, limits, tokens, system,
  markets) as widgets of their own, and a rotating widget (click to turn, pause, per-widget interval and symbols).
- deskdash Widgets.app (`Widget/Host/`): settings in six tabs; edits `~/.config/deskdash/config.json` and `pages.json`.
- `scripts/build-widget.sh`: builds with swiftc, signs with an Apple Development identity, installs app + LaunchAgent.
- `Widget/snapshot.swift`: every page in every size as PNGs, at the sizes macOS gives widgets, clipped as they are.

## What stands between that and the goal

| Gap | Why it stops a stranger |
|---|---|
| Build from source with a paid developer certificate | Most people have neither Xcode nor a certificate |
| Limits are `claude` and `codex`, each a 5-hour and a weekly percent | No place for credits, a budget, another vendor, or a third plan |
| Claude's limits in the desktop app depend on a line in the owner's `~/.claude/CLAUDE.md` | Nobody else has that line; nothing tells them |
| Tokens are counts only | An API user thinks in money, not tokens |
| Pages are fixed layouts | "My own dashboard" means choosing what is on it |
| No first run | A new user gets widgets saying "deskdash isn't running" and no next step |
| English and Traditional Chinese only, hard-coded pairs (`Words.t`, `t`) | Other languages need code changes |
| Compressed Codex logs need Homebrew's zstd; quotes come from Yahoo; weather from Open-Meteo | Undocumented dependencies and network calls |
| No tests | Contributors cannot change parsers safely |

## Design decisions

### 1. Meters: one model for every kind of limit

A **meter** is one number someone watches run down or fill up. Everything the limits page shows becomes a meter:

```json
{
  "id": "openrouter-credits",          // stable, unique; the file name by default
  "name": "OpenRouter",                // shown as the header
  "label": "Credits",                  // shown beside the figure ("LEFT WEEK", "Credits", "This month")
  "kind": "balance",                   // "window" | "balance" | "budget"
  "value": 12.4,                       // window: percent USED (0-100). balance: what is LEFT. budget: what is SPENT
  "limit": 50,                         // balance: what it started from (optional). budget: the budget. window: unused
  "unit": "USD",                       // "%", a currency code, "credits", "requests", "tokens"; display only
  "resetsAt": "2026-12-09T07:00:00Z",  // optional (ISO 8601 or epoch seconds/ms)
  "windowSeconds": 604800,             // optional, with resetsAt: gives the even-pace tick and "runs out" estimate
  "updatedAt": 1796150000000,          // when the source reported it; age is shown when it is old
  "group": "openrouter",               // optional: meters of one group share a header (Claude's week + Fable week)
  "plan": "pro"                        // optional, shown in the header
}
```

- `window`: a share used of a period that resets (today's Claude/ChatGPT limits). Shows percent left, the bar, the
  even-pace tick, resets/runs out.
- `balance`: an amount left that only goes down until topped up (prepaid credits). Shows the amount left; the bar only
  when `limit` is given; amber/red by share left, or under `warnBelow`/`critBelow` if the file gives them.
- `budget`: an amount spent against a ceiling for a period (API spend this month). Shows spent of limit, the bar, the
  even-pace tick when the period is known.

Color rule stays what it is (green; amber under 20% left or running out before the reset; red under 10%), computed
from "share left" for all three kinds.

### 2. Where meters come from: an open file protocol first, adapters second

**The protocol.** Any file `~/.local/state/deskdash/meters/*.json` holding one meter object, or an array of them, is
shown. That is the whole integration surface: a five-line shell script on a timer can feed any provider, with the
user's own key, and deskdash never sees a credential. Documented in `docs/meters.md` with a schema, three worked
examples, and the rules (written atomically, at most a few KB, numbers not strings).

**Built-in adapters** write into the same model, in code, for sources deskdash already reads without credentials:

- Claude Code status line (`hooks/claude-statusline.sh`) and the desktop app's `get_usage` (`hooks/claude-usage.sh`):
  group `claude`, a meter per window (5 hours, week, each model's week).
- Codex rollouts (`LimitsReader.codex`): group `chatgpt`, a meter per window.
- More only where a tool leaves its limits on disk in a documented place. Do not add an adapter that needs a login
  token, a cookie, or a private endpoint: those go through the file protocol, in the user's own script.

**Example scripts** in `examples/meters/` (OpenRouter credits, Anthropic API cost, OpenAI API cost): each reads its key
from the user's Keychain item or environment, calls the vendor's documented endpoint, writes a meter file. Mark every
one that has not been run against a real account as unverified, in the file's header and in `docs/meters.md`. No keys
exist on the development Mac to test them: say so, never claim they work.

**Compatibility.** `AgentLimits`/`UsageWindow` and the dock screen's limits page stay as they are (the dock app is in
"fix only what breaks" mode). `WidgetFeed.limits` stays for older widget builds; add `WidgetFeed.meters` beside it and
have the widget prefer `meters`. New fields are optional and decode when missing (see `WidgetFeed.System.Volume`).

### 3. Money beside tokens

`tokens.prices` in config: per agent or model, USD per million input/cached/output tokens, default empty. With prices
set, the tokens page shows the day's and month's estimated cost under the counts. Off by default: subscriptions do not
bill by token, and a wrong built-in price table is worse than none. Document where to find current prices rather than
shipping numbers that go stale.

### 4. A board the user composes

One new widget, **Board**, in every size: a grid of tiles chosen in deskdash Widgets.app (a "Boards" tab: pick a size,
pick a tile per slot, drag to reorder). Tiles reuse what the pages already draw:

`clock`, `date`, `weather`, `meter(<id>)`, `agents-summary`, `agent-list`, `tokens-today`, `tokens-heatmap`,
`cpu`, `gpu`, `memory`, `storage`, `battery`, `network`, `temperature`, `ticker(<symbol>)`, `now-playing`, `photo`.

Slots per size: small 2x2 of small tiles or 1 large; medium 4x2; large 4x4; extra large 8x4. A tile declares the spans
it supports (1x1, 2x1, 2x2, 4x2...). Stored in `boards.json` beside `pages.json`. The fixed pages stay: they are the
defaults and the rotating widget's content. The clock page's bottom strip becomes configurable from the same tile list.

### 5. First run

Opening deskdash Widgets.app with no feed or an empty config shows a welcome instead of the tabs: what was found on
this Mac (Claude Code, Codex, Gemini CLI, Music/Spotify, a battery), one switch per thing found, the weather's place,
and "how to add a widget" with a picture. For Claude Code in a terminal it offers to install the status line
(`scripts/install-claude-statusline.sh`, which already keeps an existing status line). For the Claude desktop app it
explains the limitation honestly (no status line there) and offers the text to paste into `~/.claude/CLAUDE.md`; it
never edits that file itself.

Widgets without a feed say what to do in one line and deep-link to the app (`deskdash-widgets://settings`).

### 6. Distribution

- `scripts/release-widget.sh`: a universal build (arm64 + x86_64), hardened runtime, Developer ID signing,
  notarization and stapling, zipped as `deskdash-Widgets-<version>.zip`, with the LaunchAgent installed by the app on
  first run (`SMAppService.agent`) instead of by a script. Versioned from a `VERSION` file.
- **The agent prepares; the owner signs and uploads.** Signing with a Developer ID certificate, notarizing, creating a
  GitHub release and pushing are the owner's (studio rule 4). The script must run end to end with one command for the
  owner and stop with a clear message when the certificate or the notary profile is missing.
- The from-source path (`scripts/build-widget.sh`) stays for contributors.
- `docs/privacy.md`: every network call (Open-Meteo for weather and city search, Yahoo Finance for symbols the user
  enters, Hyperliquid for the default tickers, iTunes/Spotify cover lookups if on), every file read, and that nothing
  else leaves the Mac.

### 7. Words

Move the widget's and the app's strings from inline `Words.t(en, zh)` pairs to `Localizable.strings` tables
(`en`, `zh-Hant` to start), looked up by key, so a language is a file and not a code change. Keep `feed.chinese` working
until then; replace it with `feed.language`.

## Phases

Each is at most a day, ends with something to look at, and is committed on its own. One phase at a time.

| # | Phase | Done when |
|---|---|---|
| 1 | **Meters**: the model, the file protocol, Claude and Codex as adapters, the limits page and widget drawing any number of meters of all three kinds; `docs/meters.md`; table-driven tests for parsing and for color/pace | Snapshots show a `window`, a `balance` and a `budget` meter in every size; a hand-written file in `meters/` appears on the desktop widget within a minute; `swift test` passes; the owner's current widgets look as before |
| 2 | **Meters in the app + examples**: a "Meters" tab (what was found, show/hide, order, rename, which one small sizes prefer: tightest or a chosen one); `examples/meters/*`; money on the tokens page (`tokens.prices`) | Screenshots of the tab; hiding a meter removes it from the widgets; examples documented with their verified/unverified status |
| 3 | **First run and empty states**: the welcome, detection, the status line offer, deep links from empty widgets | Screenshots from a scratch home folder with nothing configured, step by step |
| 4 | **Board**: the tile grid widget and its editor; the clock strip from tiles | Snapshots of three sample boards per size; a board edited in the app changes on the desktop |
| 5 | **Distribution**: release script, universal build, in-app LaunchAgent, `docs/privacy.md`, a user-facing README section with demo pictures | The script produces a zip up to the signing step on this Mac; a checklist for the owner's part; installing the zip on a clean user account works (or, if that cannot be tested, said so) |
| 6 | **Words**: strings tables; optional third language | Snapshots in each language; no inline pairs left in `Widget/` |

Order matters: 1 before 2 and 4 (tiles show meters), 3 before 5 (a release without a first run strands people).

## Rules for whoever works on this

- Read `CLAUDE.md` and `CLAUDE.local.md` first. On the MacBook: never install the full service (`local.deskdash`), never
  hold the displays awake, no sounds, no menu bar item.
- Nothing personal in the repository: sample data is made up; docs pictures come from `--demo`/sample renders.
- No dependencies beyond the macOS SDK. No credentials read by deskdash itself. Never read `~/.codex/auth.json`,
  `~/.ssh`, `.env` keys, or `~/.claude/sessions/*.key`; never edit `~/.codex/config.toml` or `~/.claude/CLAUDE.md`.
- The owner's desktop runs the installed build. Before `scripts/build-widget.sh`, render snapshots and look at them
  (`Widget/snapshot.swift`, built with `-D SNAPSHOT`); if an install goes wrong, check out `desktop-widget` and install
  that again. Keep `feed.json` readable by the previous widget build and the reverse.
- The dock screen's app (`deskdash` without `widgets`) keeps its behavior: changes there are additive only.
- Commit per phase on the working branch. Do not push, open PRs, sign with Developer ID, or notarize: those are the
  owner's. Report honestly what was rendered, what ran on the desktop, and what was not tested.

## Waiting for the owner

Filed as Paperclip issues (http://localhost:3100, label 等你處理): WUH-913 (1), WUH-914 (2), WUH-915 (3).

1. **How strangers install it** (decides phase 5): a notarized download needs the owner's Developer ID certificate and
   a notary profile on this Mac. Recommended: yes, notarized zip on GitHub Releases. Otherwise it stays build-from-source.
2. **Where it lives**: keep it in the fork `Wuhp101/deskdash` (recommended while it changes fast), offer it upstream to
   `xyzlabsplt/deskdash` as a PR, or split it into its own repository.
3. **Project status**: `deskdash` is `frozen` in `WORKSPACE/projects.yaml`. This work is new work; the owner asked for
   it in conversation. Recommended: mark it active (or add a separate `deskdash-widgets` entry) so other agents know.

## State

- 2026-12-02: plan written. Branch `desktop-widget` at `89edb29` (pause switch in the app) is what the owner's desktop
  runs; `f4a6104` and earlier are pushed to `origin`, `89edb29` and this document are not. Phase 1 not started.
