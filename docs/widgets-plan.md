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

Choices made in phase 1 where the above left them open (`Sources/deskdash/Meter.swift`, `docs/meters.md`):

- Every bar shows what is **left**, for all three kinds, so all bars on the page run down; a budget's figure is what is
  spent with "/ $100" after it. The even-pace tick and "runs out" work alike for any meter with a share and a period.
- `warnBelow`/`critBelow` are allowed on every kind and compare the amount left in the meter's own terms (percent left,
  balance, budget less spend). "10% left" is amber, not red: red is strictly under 10%, as the dock's page had it.
- Past `resetsAt`, a window or budget is taken as unused and a balance with a `limit` as refilled (a grant); without
  `windowSeconds` the next reset is unknown and not shown. Note order: reset since, runs out, resets, reported (only
  when nothing else applies and the report is over 6 hours old).
- A balance without a `limit` has no share: no bar, green unless its thresholds say otherwise, and it counts as least
  tight. A balance at or below zero is red.
- File meters: the id defaults to the file's name (`name-2`... in an array), the name to the id, a window's unit to
  "%", `updatedAt` to the file's modification time. Text is cut at 60 characters; files over 64 KB and meters past 50
  a file are not read. A file whose meter takes a built-in id (`claude-*`, `chatgpt-*`) loses that meter.
- Built-in meters keep the limits page's labels, in the feed's language, written by the feeder ("LEFT WEEK"/"本週剩餘").
  Claude is group `claude` named "Claude"; Codex is group `chatgpt` named "ChatGPT · Codex", so headers read as before.
- Groups are ordered: the first (Claude's, when present) leads; the others follow, tightest first. Small: the first
  group's tightest large, its next and the next group's tightest in a line each (the old rule). Medium: one group's
  first two, or two or three groups' tightest side by side. Large: one group of up to 3 as before, two groups of up to
  2 stacked as before, 3-4 groups as cards two by two, more as a list that drops what does not fit. Extra large: up to
  4 meters a group, 3-8 groups as cards in one or two rows. The clock page's glance shows the first group's tightest,
  and in extra large also the tightest other group's (new: the owner's extra large clock now shows ChatGPT too).
- The feed's `meters` is a lenient list (`MeterList`): a meter an older widget cannot read is skipped, not the feed.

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

### 8. Other Macs, through a folder both can see

A Mac can show another Mac's state: its load, its agents, the tokens used there. No listening ports and no
credentials: each Mac **publishes** a small status file into a folder the owner chooses, and **reads** the other files
in it. The folder is whatever already syncs between their Macs: iCloud Drive (the owner's choice, 2026-12-02, and the
default the app offers: `~/Library/Mobile Documents/com~apple~CloudDocs/deskdash/`), Dropbox, Syncthing, a NAS share.

- Config `share`: `folder` (default "": off), `name` (default: the computer's name), `publish` (default true once a
  folder is set), `sessionNames` (default false: counts only; a session's title can say what someone works on).
- `<folder>/<machine id>.json`: a `RemoteStatus`: name, written, the system figures (with the short histories), the
  battery, agents by state (and their names and projects only with `sessionNames`), tokens today / 7 days by agent,
  and this Mac's meters with their `updatedAt`. Written atomically, only when something changed, at most once a
  minute (once in five on battery), never while nobody looks... except that a Mac nobody looks at is exactly the one
  watched from afar: publishing continues while the displays sleep, at the slow rate, and stops only when the Mac does.
- Both programs publish: `deskdash widgets` (laptops) and the dock dashboard (additive, off until `share.folder` is set).
- Reading: the feeder lists the folder each minute, skips its own file, asks iCloud to download a file that is only a
  placeholder (`.name.json.icloud`), and puts the others in `WidgetFeed.remotes`. A file older than 5 minutes shows as
  offline, with when it was last heard from.
- Meters across Macs: the same plan is used from every Mac, so for a meter with the same `id` the newest `updatedAt`
  among this Mac's and the remotes' wins.
- Drawing: a "Macs" page and widget (a row per Mac: online or last seen, CPU, GPU, temperature, memory, storage,
  agents needing you / working, tokens today), and Board tiles (`remote(<id>, cpu)` and so on) once boards are merged.
- Settings: a "Macs" tab: the folder (a chooser, and an "Use iCloud Drive" button), this Mac's name, publish on/off,
  session names on/off, and the Macs found with when each last wrote.
- macOS asks once before a program reads iCloud Drive; that prompt belongs to the person at the Mac. Say so in the tab.
- `docs/privacy.md` gains this: what the status file holds, that it goes only where the owner's own sync takes it.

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
| 7 | **Other Macs** (design decision 8): publish and read status files in a shared folder; the Macs page, widget and tab | Two status files in a scratch folder (this Mac's and a made-up one) show as two Macs in the snapshots, one online and one offline; after the merge, the real iCloud Drive folder is tried on the owner's MacBook, and the Mac mini once it runs this branch |

Order matters: 1 before 2 and 4 (tiles show meters), 3 before 5 (a release without a first run strands people).

## Upgrade plan (2026-12-11, asked for by the owner)

All seven phases above are on `desktop-widget`. What comes next, in order; each step at most a day, ends with renders
to look at, and is committed on its own. Pushing still asks the owner each time.

**The settings app comes first** (the owner, 2026-12-11: "設定的頁面也要統整升級，而且是重點"). What is wrong with it
now (all nine tabs rendered with this Mac's config by `Widget/welcome-snapshot.swift --tabs`):

- Nine tabs in one row, and one subject spread over several: limits in "Agents & Limits" and "Meters"; what the widgets
  show in "Pages" and "Boards"; market symbols in the Markets tab and in each widget's Edit sheet; turning pages in the
  Pages tab and in each rotating widget's Edit sheet (auto, each page for, symbols); the Board widget's board only in
  its Edit sheet.
- Settings with no place in the app, only in `config.json`: `tokens.prices` (money beside tokens), the photo album's
  rules beyond the album, `share` beyond the tab's switches.
- A fixed 620×560 window: Agents & Limits, Meters and Macs run past it; the board editor is cramped.
- Words and switches only: nothing shows what a choice does to a widget (the Pages tab is a list of names).
- No place that says whether things work: the feeder, how old the feed is, how old Claude's limits are, which Macs are
  heard and on which build, each in a different tab or nowhere.
- Developer words in the General tab ("started by scripts/build-widget.sh", the LaunchAgent's label).

The shape to aim for (S1 draws it for the owner to choose before any code): a resizable window with a sidebar of five:

1. **Overview**: this Mac's widgets as they look now (the extension's own views, compiled into the app as the board
   editor's tiles already are), and one line each for the feeder, the feed's age, Claude's limits' age, other Macs and
   their builds, with a button where something can be fixed.
2. **Widgets**: the rotating widgets' pages as pictures to tick and drag, turning (on/off, each page for), the boards
   with a larger editor, market symbols: once, for every widget whose Edit sheet leaves them unset.
3. **Sources**: clock and weather, photos, agents, limits and meters together (one list, the Claude/Codex switches
   and the meter files), tokens and their prices.
4. **Other Macs**: the folder, this Mac's name and what it publishes, each Mac with online/last seen, build, update.
5. **General**: language, 24-hour clock, the welcome again; "Advanced" folded: the config file, how the feeder runs.

| # | Step | Done when |
|---|---|---|
| S1 | **Inventory and design**: every setting in one table (app tab, widget Edit sheet, config only), and where each goes; two or three drawn layouts of the new window | The owner picks a layout (about 5 minutes) |
| S2 ✓ | **The new window and Overview**: sidebar, resizable, the five sections holding today's tabs as they are; the Overview page | Renders of each section, Chinese and English; the installed app opened on the M5 Max |
| S3 ✓ | **Widgets and Sources merged**: pages with pictures, boards, turning and symbols in one place; limits and meters in one list; token prices given a place | Renders; a change in each section seen in `config.json`/`pages.json` and on a widget's next draw |
| S4 ✓ | **Other Macs with builds** (folds in U1 below): build in the status file, shown per Mac, with the update script | As U1 |
| U1 ✓ | **Every Mac on the same build**: the status file carries the build (commit and date); the Macs page and the app's Macs tab show each Mac's build and mark one behind this Mac's; `scripts/update-widget.sh` (and a double-click `.command` for the 作品架) runs `git pull --ff-only origin desktop-widget` and `scripts/build-widget.sh`, stops on local changes, never touches `config.json` | Renders of the Macs page with one Mac behind; the owner updates the M1 Pro and the mini with one double-click each; all three status files name the same build |
| U2 ✓ | **Known defects**: the stale "… ago" badge covers the system row's last captions; the AI-usage board's large meter tile shows "$12...."; chronod refuses reloads during an install (end the old widget process before copying); the mini's status file read half-written once (2026-12-11 02:09Z "not JSON": check that the dock app's publisher writes atomically); render the no-GPU five-figure row | Before/after renders of each; `swift test` passes |
| U3 ✓ | **Another Mac needs you**: an agent waiting on another Mac shows on this Mac's clock glance and Macs page in amber, as an urgent redraw (within ~10 s of the file arriving); a Mac offline longer than an hour is greyed with when it was last heard from | Renders; one real waiting session on the M1 Pro seen from the M5 Max's feed |
| U4 | **The owner looks at the real desktops**: one screenshot of each Mac's widgets (agents here only see renders) | Three screenshots; what differs from the renders is fixed or listed |
| U5 | **For other people** (waits for WUH-913, WUH-914): notarized zip on GitHub Releases, after the owner's Developer ID and notary profile exist | As phase 5 above |
| — | Later, only when asked: Japanese read by a native speaker; Board tiles of another Mac's figures (`remote(<id>, cpu)`); the Board editor and other tabs clicked in the installed app | |

Evidence behind U1-U3: on 2026-12-10/11 the M5 Max paused and came back more than 20 times with no "no other Mac's
status" line (the 2026-12-08 fix holds so far); no "could not be read" since 2026-12-03; the M1 Pro and the mini were
updated by hand through their Claude sessions, which are not reachable now, so they run older builds (the mini's
commit unknown). `deskdash` is still `frozen` in `projects.yaml` (WUH-915).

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

Filed as Paperclip issues (http://localhost:3100, label 等你處理): WUH-913 (1), WUH-914 (2), WUH-915 (3), WUH-958 (4).

1. **How strangers install it** (decides phase 5): a notarized download needs the owner's Developer ID certificate and
   a notary profile on this Mac. Recommended: yes, notarized zip on GitHub Releases. Otherwise it stays build-from-source.
2. **Where it lives**: keep it in the fork `Wuhp101/deskdash` (recommended while it changes fast), offer it upstream to
   `xyzlabsplt/deskdash` as a PR, or split it into its own repository.
3. **Project status**: `deskdash` is `frozen` in `WORKSPACE/projects.yaml`. This work is new work; the owner asked for
   it in conversation. Recommended: mark it active (or add a separate `deskdash-widgets` entry) so other agents know.
4. **The other Macs on the new build, and U4's screenshots** (after the push): on the M1 Pro and the mini, `git pull
   --ff-only origin desktop-widget && scripts/update-widget.sh` once (then the double-click), and one screenshot of each
   Mac's widgets. About 3 minutes each.

## State

- 2026-12-11: `2ac3ab0` pushed (the owner said so); `origin/desktop-widget` is `2ac3ab0`. The upgrade plan above
  written; nothing of it started. M5 Max runs `2ac3ab0`; the M1 Pro and the mini are not updated to it. The owner
  then asked for the settings app to be the focus: S1-S4 added before U1. In the tab renders the tab row's titles and
  most buttons' titles come out blank (offscreen drawing; not yet checked against the installed app, S1 does), and
  the welcome's detection under `DESKDASH_HOME` looks only inside that home, so "no Claude app" there is the render's.
  S1 done the same day: every setting and where it goes in `docs/settings-redesign.md`; three layouts drawn as HTML
  mockups with sample widgets and sent to the owner (A sidebar, B toolbar, C desktop preview; A recommended). Waits
  for the owner's choice. Not yet done: checking the blank titles against the installed app.
- 2026-12-11, S2: the owner chose A with C's previews ("照你的建議做"). `Widget/Host/SettingsWindow.swift`: a sidebar
  window (920×700 at first, resizable, min 800×600) with Overview, Widgets (Pages, Markets, Boards), Sources (Clock &
  Weather, Photos, Agents & Limits, Meters), Other Macs and General, today's tabs inside them unchanged. Every section
  but General and Boards opens with pictures of the widgets it changes, drawn by the extension's views from this Mac's
  feed (sample numbers, marked, when there is none); Overview shows the widgets WidgetKit says are on the desktop and a
  status line each for the feeder, Claude's and Codex's limits, weather, photos and each other Mac, with a button where
  one can be fixed. Old `deskdash-widgets://settings/<tab>` links still open their page; a link now goes to the open
  window instead of opening another one each time (that was already so before S2). The blank titles were the renderer's:
  it drew Dark Mode's white text on light backgrounds; it now draws light, on an opaque window colour. Verified: renders
  of every section in Chinese and English (sample home) and in Chinese with this Mac's real data (sent to the owner, not
  committed); `swift test --filter WordsTests`; `scripts/build-widget.sh` installed it on the M5 Max and the window
  opens (one window, follows links). Not verified: a screenshot of the installed window (computer use was not approved
  and the shell has no screen recording), clicking through it, the M1 Pro and the mini. Next: S3.
- 2026-12-11, S3 (the owner away for an hour; S3 is the plan's next step): `Widget/Host/SectionTabs.swift`. Widgets ›
  Pages is the pages as pictures of their small widgets (click to tick, drag or arrows to move, numbered in order), the
  turning switch, and the market symbols with the default tickers (`markets.symbols`, config only before); Markets is
  no longer a page of its own (`settings/markets` links open Pages). Sources › Agents holds only the agents; Limits is
  which plans are read plus the meters list; Tokens is what is counted plus prices per agent (`tokens.prices`, config
  only before). Verified: a harness on a scratch home set each new control and read back `config.json` and
  `pages.json` (prices added and removed, symbols trimmed, codex limits off, a page off and moved, paused); renders in
  Chinese and English (sample) and Chinese (real data, sent to the owner, not committed); `swift test --filter
  WordsTests`; installed on the M5 Max. Not verified: clicking and dragging in the installed window, a widget redrawn
  after a change made in the window. Next: S4 (Other Macs with builds).
- 2026-12-11, S4 (with U1's build and script): `RemoteStatus.build` (commit and date, stamped by both build scripts;
  optional, so old and new builds read each other as before); the app's Other Macs list shows each Mac's build, and
  Overview marks one older than this Mac's (or with no build, which means before today) in amber;
  `scripts/update-widget.sh` and `scripts/Update deskdash.command`. Verified: `swift test` (41, two new for builds);
  installed on the M5 Max, whose status file now says `build: d1aabda`; the M1 Pro's and the mini's files have none
  (older builds). Not done: the widget's own Macs page does not show builds yet (the app does); no 作品架 entry for
  the update command (that list comes from `WORKSPACE/projects.yaml`'s `open`, and deskdash is still `frozen` there);
  the script was syntax-checked, not run (it pulls from origin, which has none of S1-S4 until the owner says push).
  To bring the other Macs up, once pushed, on each: `git pull --ff-only origin desktop-widget && scripts/update-widget.sh`
  (after that, the double-click is enough). Next: U2 (known defects).
- 2026-12-11, U2: the "… ago" note on old numbers has a line of its own above the page (it hid the system page's last
  caption); the Board's meter tile and the system page's read/write line fit by size (`Fit`) instead of cutting short;
  `build-widget.sh` ends the old widget process and the app before copying; a status file cut short is logged as the
  sync still bringing it (the writers were atomic from the start: `SharePublisher`, `.atomic`, since df362fa); the
  snapshot tool's `--no-gpu`. Verified: before/after renders of each (the "$12...." itself did not reproduce at the
  snapshot's size; the cause, minimumScaleFactor's truncation, is gone); `swift test`; one install after the change:
  chronod logged 8 successful reloads, no "Bundle version did not match" (every earlier install had some).
- 2026-12-11, U3: the clock page shows other Macs whose agents need you (`RemoteWaiting`, amber: above the track or
  glance in the large sizes, in the load's place in the medium one); the feeder redraws at once when one starts or
  stops waiting (`WidgetExporter.presence`, test rows); "OFFLINE · …" turns grey after an hour; the widget's Macs page
  tags a Mac on an older build "OLDER BUILD" (the extension's bundle is stamped too). Verified: renders in Chinese and
  English; `swift test` (42); installed on the M5 Max. Not verified: a real waiting session on the M1 Pro seen here.
  Its file already carries `agents` on its older build, so this needs no update there, only a session that waits
  while it is online; not watched yet.
- Waiting for the owner: the push (asked in the conversation), then WUH-958: update the M1 Pro and the mini with
  `scripts/update-widget.sh` and take one screenshot of each Mac's widgets (U4). U5 waits for WUH-913 and WUH-914.
- 2026-12-03, three Macs in the folder: the owner installed the widgets on an M1 Pro MacBook and updated the Mac
  mini; both write into `iCloud Drive › deskdash`, and after this day's reinstall the M5 Max's feed lists both
  (first time one Mac read another's file).
  - Fixed: the app's tab row was a segmented Picker that, on the M1 Pro, sometimes gave all nine segments the widest
    one's width and ran off both sides of the window; it is now `TabBar` (`Widget/Host/HostApp.swift`), which picks
    the largest type at which the row fits. Rendered in Chinese, English and Japanese with `welcome-snapshot --tabs`;
    not clicked in the installed app.
  - A Mac's name is truncated in the middle (two "MacBook Pro …" differ at the end). Rendered with the real status
    files under the owner's names (the longest, 30 characters, fits every size).
  - Open: the feeder, as the background login job, reads the other Macs' files only now and then. Seen on the M5 Max
    (12:43, 13:41, and 14:05 local, the last one 8 minutes after a fresh start: NSCocoaErrorDomain 256, "couldn't be
    opened") and on the M1 Pro (13:58), while a shell, and the feeder opened as an app (`open -a`), read the same
    files every time; the files are plain (not placeholders), and it is not macOS's privacy refusal. Cause not found.
    `9551bfc` reads them more carefully (`RemoteFolder.contents`: the thread may fetch a file without its data, then
    a coordinated read, 20 s at most), logs the errno, and keeps a Mac's last status when one read fails. With it
    the M5 Max's feeder ran 17 minutes with the screen locked, read both Macs every pass and logged no problem:
    longer than the old build lasted, but not proof. Not seen yet: the first read after "back: catching the widgets
    up". If "share: … could not be read" shows in `~/Library/Logs/deskdash-widgets.log` again, the errno is there.
  - Later the same day (`bdebfc2`, pushed, installed on the M5 Max and, by its own session, on the M1 Pro): a meter
    only another Mac has is shown (decision 8 said it was not; the owner's M1 Pro, where no Claude is run, had no
    Claude meter to pick for a board), the board's date tile has the day's number on the right with a small "日",
    and a clock tile beside a date tile shows the time alone. On the M1 Pro the feed then listed Claude's meters and
    both other Macs, with no "share:" line in the first two minutes; its old feeder had logged three more failed
    reads (07:15Z to 07:23Z) before the install. The Mac mini publishes "MacMini(M6)"; which commit it runs was
    asked of its session and not yet answered. English board tiles were not rendered.
  - `scripts/build-widget.sh` now reopens the app if it was open: one left open kept running the old build, which
    is why the owner still saw the old tab row after an install.
  - The other Macs were reached through their own Claude sessions (SendMessage to the Remote Control sessions): the
    M1 Pro's did the update and the rename; the Mac mini's did not answer (most likely its approval prompt waits at
    the mini). This Mac has no SSH connection to either.
  - Names are each Mac's own setting (`share.name`): changed here on the M5 Max; the M1 Pro's and the mini's wait
    for the owner at those Macs.
- 2026-12-08: the owner, back at the M5 Max after about two hours away, saw "No other Macs" on the widget for a
  minute or two, then both Macs. The log had no "share:" line, so which pass emptied the list is not known. What
  could, and is changed: a Mac whose file was "only in iCloud so far" on a pass was dropped (only unreadable files
  kept their last status), and a folder that could not be listed once emptied the list; both now keep what was last
  read (`ShareReader.merge`, table cases in `testMergeAfterAPass`; an unlisted folder for 10 minutes). What made it
  slow to come back: on return the feed was written and redrawn before the folder was read, and the list that came
  a second later waited for the ordinary redraw (60 s, 300 on battery). Now the return reads the folder and redraws
  again when the pass ends, a Mac appearing, going or changing between online and offline is an urgent change, and
  an urgent change that comes within `urgentEvery` of a redraw waits for that, not for `reloadEvery`. The reader
  logs which Macs it shows whenever that set changes, and a file it waits for from iCloud, so the next time says
  which it was. Installed on the M5 Max (log: "share: showing MacBook Pro(M1 Pro), MacMini(M6)" one second after
  the start); a real lock and return not watched yet.
- 2026-12-05: the system page's medium size shows five figures in its row, the ones the Other Macs page shows for a
  Mac (CPU, GPU, temperature, memory, storage), where it had four with the battery in storage's place (the owner
  asked for five as on the remote Macs). The battery stays in the line under the chart, and takes the fifth place
  only on a Mac that reports no GPU. Rendered in Chinese, English and Japanese with sample numbers and with this
  Mac's feed; the no-GPU row was not rendered; installed on the M5 Max, not looked at on a desktop. Seen in passing:
  with a stale feed the "… ago" badge covers the row's last captions (it covered the fourth before too). Also seen:
  the M1 Pro's status file in the folder was last written 2026-12-04 16:37 local while the mini's and this Mac's are
  current, and the M1 Pro showed the mini as offline since about the same time: its iCloud Drive has passed nothing
  either way since then. Not looked into.
- 2026-12-02, fourth integration: `desktop-widget` holds phase 6 (`widget-words`, fast-forwarded: strings tables in
  `Widget/Words/`, the widgets follow `feed.language`, Japanese as a machine-drafted third language,
  `docs/translating.md`). All seven phases are now on `desktop-widget`. Verified on the merged tree: `swift build -c
  release`, `swift test` (38 tests), the example-config check, the snapshot tool built from the merged sources;
  `--real` renders of limits, agents, system and tokens compared by eye with renders made just before the merge: the
  Chinese words are unchanged. Installed with `scripts/build-widget.sh`: the three `.lproj` tables are in the
  extension, the feed says `language: zh-Hant`, the rotating widget reloads successfully. During the install's first
  seconds chronod refused two reloads ("Bundle version did not match") and scheduled a retry an hour on; the reload
  the script asks for at its end, and every one after, succeeded. Worth fixing: end the old widget process before the
  new bundle is copied in. Not verified: the Japanese wording (needs a native reader); the language picker and the
  other new tabs clicked in the installed app; a second Mac for phase 7 (the Mac mini still has to switch to this
  branch); `scripts/release-widget.sh` rerun since the merges; `SMAppService` registration. Pushed to `origin` up to
  `5a24ba4`; this merge and note are not pushed. The phase worktrees under
  `/Volumes/WUHP/Developer/Worktrees/deskdash/` are merged and can be removed.

- 2026-12-02, phase 6 (Words), branch `widget-words` from `desktop-widget`:
  - Changed: one lookup for the widgets, the app, the feeder and the shared files, `Sources/deskdash/Words.swift`
    (English text as keys, `[context]` keys where one English text needs two translations, English fallback,
    positional format arguments, plurals from `.stringsdict`; each process loads its language's `.lproj` by path, so it
    works in the sandboxed extension, the feeder helper and the snapshot tools). Tables in `Widget/Words/`: `en` (and
    its plurals), `zh-Hant` (every Chinese text as it was), `ja` (machine-drafted, marked so, waiting for a native
    speaker). `feed.json` carries `language`, with `chinese` still written beside it for widget builds from before;
    the app follows config `language` or macOS; the General tab offers every table. Glued phrases became sentence
    templates ("High %@°", "Runs out %@"); dates and numbers format in the chosen language's locale (the system's own
    when it is the same language, so the owner's 12/24-hour and region choices stay). The build scripts copy every
    table into the app and the extension (`copy_words` in `scripts/widget-sources.sh`; `CFBundleLocalizations` set
    from the folders); `scripts/build.sh` puts them in `deskdash.app` for the dock dashboard's feeder.
    `docs/translating.md` says how to add a language. A fix on the way: English limits notes showed a Chinese weekday
    when macOS ran in Chinese ("Runs out 週五 07:14"); now "Runs out Fri 07:14".
  - Verified: `swift build -c release`; `swift test` (38 tests; `WordsTests` fails on a key in code missing from a
    table, a table key no code uses, placeholders that do not match, and checks lookup, plurals, language matching
    and old/new feeds); `deskdash config --config config.example.json` prints an empty object; both swiftc targets
    built as `build-widget.sh` does and the app laid out in `.build/widget-check/` (not signed, not installed): the
    tables are in the app's and the extension's Resources, and the same `Words.swift` run from the app, the extension
    and the feeder helper's places finds them and answers in all three languages. Snapshots, with the clock pinned,
    of every page and board, the Macs page (0, 3 offline, 4), no feed, empty, stale, the welcome's steps and every
    tab, in each language: the Chinese renders are byte-identical to the renders from before the change, except where
    the old tool read the real clock or the real limits file (empty states, the no-feed limits widget) and the Photos
    tab's "access is off" note (this binary's Photos permission); English differs only in the date notes above.
    Japanese: nothing clipped beyond what English already does; the tab names were shortened to fit
    (`ページ`, `時計・天気`, `エージェント・上限`); `welcome-widgets-ja.png` added.
  - Not verified: the widgets installed on the desktop (no `build-widget.sh` run); the Edit sheet's words, which macOS
    picks by its own language; the Japanese wording (needs a native speaker); `release-widget.sh` (only `sh -n`).
  - Found, not fixed (before this phase too): the settings window's tab row is wider than its 620-point window in
    English (the first and last tabs are cut in renders); the AI-usage board's large meter tile shows "$12...." in
    every language.

- 2026-12-02, third integration: `desktop-widget` now also holds phase 3 (`widget-first-run`: the welcome, detection,
  deep links, empty states) and phase 7 (`widget-macs`: `RemoteStatus`, `Config.share`, publishing from the feeder and
  the dock dashboard, the Macs page, widget and tab, `deskdash share`). Verified on the merged tree: `swift build -c
  release`, `swift test` (32 tests), the example-config check, both swiftc targets, snapshots (Macs page with three
  sample Macs, the no-feed states, every page and board); installed with `scripts/build-widget.sh`: chronod lists
  `deskdash.macs`, reloads succeed after the install's first moment, no crash reports. **Real iCloud Drive, this Mac's
  side:** `share.folder` set to `~/Library/Mobile Documents/com~apple~CloudDocs/deskdash` in the owner's
  `~/.config/deskdash/config.json` (name "MacBook Pro", session names off); the feeder wrote its status file there
  within a minute, with no consent prompt reported in its log; the file holds counts only (agents by state), the
  system figures, the battery, tokens and meters. Not verified: a second Mac (the Mac mini still runs `system-page`;
  it needs this branch pushed, then `git switch desktop-widget`, `scripts/build.sh`, a restart of `local.deskdash`, and
  `share` in its `config.json`), so reading another Mac's real file, iCloud placeholders and sync delay are untried;
  the welcome and the new tabs clicked in the installed app; deep links from a widget on the desktop;
  `SMAppService` registration. Running: phase 6 (`widget-words`, done: see above). Not pushed: everything after
  `f4a6104`.

- 2026-12-02, second integration: `desktop-widget` (`184db5f`) now also holds phase 2 (`widget-meters-app`: the
  Meters tab, `examples/meters/`, `tokens.prices`, the stale-report note) and phase 4 (`widget-board`: the Board
  widget, tiles, the Boards tab). Merge work: both tabs in `HostApp.swift`; the shared source list moved to
  `scripts/widget-sources.sh` for both build scripts (`release-widget.sh` had only `WidgetFeed.swift`); the board's
  meter adapter now reads `WidgetFeed.meters` through `MeterPrefs`; the tiles' bar is `TileMeterBar`, the plain bar
  `FillBar`. Verified on the merged tree: `swift build -c release`, `swift test` (16 tests), the example-config check,
  both swiftc targets, snapshots of the three default boards in every size (meter tiles show the sample balance),
  installed with `scripts/build-widget.sh`: chronod lists `deskdash.board` with the other widgets, no failed reloads,
  no crash reports. Not verified: a Board widget placed on the desktop and its Edit sheet; the Meters and Boards tabs
  clicked in the installed app; the example scripts against real accounts (no keys here); `release-widget.sh` after
  the source-list change (only `sh -n`). Running: phase 7 (`widget-macs`) and phase 3 (`widget-first-run`). Left: phase
  6 (strings tables), after those merge. Not pushed: everything after `f4a6104`.

- 2026-12-02, integration: `desktop-widget` now holds phase 1 (`widget-meters`, fast-forwarded) and phase 5's
  preparation (`widget-release`, merged as `c0604f2`), and is what the owner's desktop runs (installed with
  `scripts/build-widget.sh`; the feeder writes meters, chronod logs no failed reloads). `swift test` (10 tests),
  `swift build -c release` and the `config.example.json` check pass on the merged tree. Phase 5 leaves for the
  coordinating session: exercising `SMAppService` registration (not done yet; `scripts/build-widget.sh`'s own agent is
  installed here, so the app yields to it), and a Swift 6 isolation warning in `Widget/Host/FeederService.swift:52`.
  The owner chose iCloud Drive for seeing other Macs (design decision 8, phase 7). Running now, each in its own
  worktree under `/Volumes/WUHP/Developer/Worktrees/deskdash/`: phase 4 (`widget-board`), phase 2 (`widget-meters-app`),
  phase 7 (`widget-macs`). Not pushed: everything after `f4a6104`.

- 2026-12-02, phase 1 (Meters), branch `widget-meters` from `desktop-widget`:
  - Changed: `Meter` model, file parser and Claude/Codex adapters in `Sources/deskdash/Meter.swift` (Foundation only,
    now also compiled into the widget and the host app: `scripts/build-widget.sh`, `Widget/snapshot.swift`);
    `MeterFiles` (reads `~/.local/state/deskdash/meters/*.json`, logs problems once) and `deskdash meters` in
    `Meters.swift`; `AgentLimits.models` (Claude's per-model weeks, now read by the feeder, not the widget);
    `WidgetFeed.meters` beside `limits`; the limits page, its four sizes and the clock's glance drawn from meters
    (`Widget/Extension/LimitsWidget.swift`; the widget's old `Meter` bar view is now `FillBar`); the gallery name
    "Plan limits"; sample meters of each kind in `Demo.swift`; `snapshot` takes `--meters FILE` and `--no-track`;
    `docs/meters.md`; a test target `Tests/deskdashTests` (`swift test`).
  - Verified: `swift build -c release`; `swift test` (10 tests, table-driven: 17 file cases, date forms, 32 readings
    across the three kinds, 17 amount formats, groups, Claude files, `AgentLimits` adapters, `LimitsReader` on a
    made-up Claude file and Codex log, the meters folder reader, old/new feed decoding); `deskdash config --config
    config.example.json` prints `{}`; the three shell examples in `docs/meters.md` run and parse without problems;
    snapshots of every page in every size, sample and `--real`, plus meter sets of 1, 4 (one group), 4, 5 and 9
    groups: nothing clipped, no "…"; the owner's limits widgets render as before (Claude Ultra week + Fable week,
    ChatGPT · Codex Prolite week). Installed with `scripts/build-widget.sh`: the feeder writes `meters` into
    `feed.json`; a hand-written balance in `meters/` reached `feed.json` within 10 s, and the widgets were
    asked to redraw 58 s after it was written (the feeder's 60 s cadence: a change within 10 s of the last redraw
    waits for the next one); chronod logged the reload as succeeded, with no "Reload failed" and no "Bundle version
    did not match" after the install's own cache clearing; the test file was then removed. `--real` snapshots from
    the new feed (the `meters` path) match the old ones.
  - Not tested: the limits widget on the desktop in particular (the reloads logged after the install were the
    rotating widget's; whether a limits widget is placed was not checked); what the desktop itself shows (computer use cannot see the widgets; the snapshot tool and the logs are
    the evidence); an older widget build reading the new feed was tested by decoding only (unit test), not by
    installing the old build; English layouts were not rendered (the owner's feed is Chinese; the demo follows it).
  - Next: phase 2 (Meters tab in the app, `examples/meters/`, `tokens.prices`).
- 2026-12-02: plan written. Branch `desktop-widget` at `89edb29` (pause switch in the app) is what the owner's desktop
  runs; `f4a6104` and earlier are pushed to `origin`, `89edb29` and this document are not. Phase 1 not started.
