# deskdash Widgets.app: the settings, gathered

Step S1 of the upgrade plan (`docs/widgets-plan.md`). Every setting the widgets have today, where it is set, and where
it goes in the new window. Written 2026-12-11 from `Widget/Host/*.swift`, `Widget/Extension/Widgets.swift`,
`Widget/Extension/Board.swift` and `config.example.json`.

## The five sections

| Section | Holds |
|---|---|
| Overview | This Mac's widgets as drawn now; one status line each for the feeder, the feed's age, Claude's limits' age, each other Mac (online, build), and anything that needs a permission; a button on a line that can be fixed |
| Widgets | What the rotating widgets show and how they turn, the boards, market symbols |
| Sources | Clock and weather, photos, agents, limits and meters, tokens |
| Other Macs | The shared folder, this Mac's name and what it publishes, the Macs found |
| General | Language, 24-hour clock, the welcome again; Advanced (folded): the config file, how the feeder runs |

## Every setting

"Edit" is a widget's own Edit sheet (right-click the widget). Those stay in the sheet, since macOS keeps them per
widget, but the app shows what they override and sets the default every widget starts from.

| Setting | Set today in | Stored | Goes to |
|---|---|---|---|
| Pages the rotating widgets show, and their order | Pages tab | `pages.json` `order`, `off` | Widgets: pictures to tick and drag |
| Turn pages by themselves (all widgets) | Pages tab | `pages.json` `paused` | Widgets |
| Turn by itself, each page for | Edit (rotating widget) | the widget's intent | Edit; Widgets shows the default |
| Market symbols (default for every widget) | Markets tab | `pages.json` `symbols` | Widgets |
| Market symbols (one widget) | Edit (rotating, Markets widgets) | the widget's intent | Edit |
| Default tickers when no symbols are set | config only | `markets.symbols` | Widgets, under the symbols |
| Boards: name, size, tiles, each tile's span, symbol or meter | Boards tab | `boards.json` | Widgets, a larger editor |
| Which board a Board widget shows | Edit (Board widget) | the widget's intent | Edit; Widgets lists where each board is used if macOS tells |
| Weather place (search) | Clock & Weather tab | config `weather.place`, `latitude`, `longitude`, `timeZone` | Sources › Clock and weather |
| Clock time zone: this Mac's or the place's | Clock & Weather tab | config `clock.timeZone` | Sources › Clock and weather |
| °C / °F | Clock & Weather tab | config `weather.fahrenheit` | Sources › Clock and weather |
| 24-hour clock | General tab | config `clock.use24h` | General |
| Photos album, or a folder | Photos tab | config `photos.album`, `photos.folder` | Sources › Photos |
| New picture every, shuffle | Photos tab | config `photos.widgetMinutes`, `photos.shuffle` | Sources › Photos |
| List idle sessions where there is room | Agents & Limits tab | `pages.json` `showIdle` | Sources › Agents |
| Leave out idle ones after; DONE shows for | Agents & Limits tab | config `agents.maxIdleHours`, `agents.doneMinutes` | Sources › Agents |
| Claude / Codex limits read on or off | Agents & Limits tab | config `limits.claude`, `limits.codex` | Sources › Limits (one list with the meters) |
| Meters: show, order, rename, small sizes show | Meters tab | `meters.json` beside `pages.json` | Sources › Limits |
| Your own meter files (the guide, the folder) | Meters tab | `~/.local/state/deskdash/meters/` | Sources › Limits, "Add your own" |
| Tokens counted: Claude Code, Codex, Gemini CLI, Muse Code | Agents & Limits tab | config `tokens.*` paths | Sources › Tokens; only tools found on this Mac, the rest folded |
| Token prices (money beside tokens) | config only | config `tokens.prices` | Sources › Tokens |
| Shared folder; use iCloud Drive; stop sharing | Macs tab | config `share.folder` | Other Macs |
| This Mac's name; publish; include session names | Macs tab | config `share.name`, `publish`, `sessionNames` | Other Macs |
| Macs found, last written | Macs tab | the folder | Other Macs, with build and Update (S4) |
| Language | General tab | config `language` | General |
| Gather data at login (the feeder) | General tab | Login Items / LaunchAgent | Overview's status line; the switch in General › Advanced |
| Show the welcome again; show the config file | General tab | — | General |

## Problems the new window removes

- One subject in two tabs: limits (Agents & Limits, Meters), what is shown (Pages, Boards).
- Settings with no place in the app: `tokens.prices`, `markets.symbols`.
- A fixed 620×560 window that three tabs run past.
- No picture of what a choice does.
- No single place that says whether it all works.
- Developer words in General ("scripts/build-widget.sh", the LaunchAgent's label).

## Layouts drawn for the owner (2026-12-11)

HTML mockups with sample widgets (`Widget/snapshot.swift` renders, made-up data), not app code:

- **A, sidebar** (as macOS System Settings): five sections on the left, content on the right, resizable; opens on
  Overview.
- **B, toolbar** (as Safari's settings): five large icons on top, content the full width; drawn on Widgets, pages as
  pictures to tick.
- **C, desktop preview** on the left, the chosen widget's settings on the right; no sections.

Recommended: A, with C's idea inside it: each section opens with a preview of the widgets it changes. A has room for
more sections, matches macOS's own settings, and keeps settings that are not about one widget (Other Macs, General)
somewhere obvious, which C does not. **Chosen by the owner 2026-12-11; built in S2** (`Widget/Host/SettingsWindow.swift`).

## Built (2026-12-11)

S2 made the window and Overview; S3 gathered the pages: Widgets is Pages (pictures to tick and move, turning, symbols
and default tickers) and Boards; Sources is Clock & Weather, Photos, Agents, Limits (plans read and the meters) and
Tokens (counted, and prices). Every setting in the table above now has a place in the app.
