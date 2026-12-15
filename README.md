# DeskDash

This fork uses **DeskDash** for the widget settings app and mobile apps, and **DeskDash Dock** for the external display dashboard. Finder, scripts and older releases may still show `deskdash Widgets.app` and `deskdash.app`. Keep these filenames and the `deskdash` iCloud folder unchanged so existing installations can update.

> This is [Wuhp101/deskdash](https://github.com/Wuhp101/deskdash), a fork of [xyzlabsplt/deskdash](https://github.com/xyzlabsplt/deskdash) by xyzlabsplt. The fork adds deskdash Widgets, the desktop widgets below. It is not the original author's release: report problems with the widgets here, not upstream.

A glanceable dashboard for the 5" 1280×720 screen on the Wokyis M5, the dock that sits under a Mac mini. It is sized to be read from the chair: a 300 pt clock, 120 pt prices, and colors that carry the meaning even when the text is too far away to read.

One native Swift binary, no dependencies, about 1 KB/s of network, nothing listening on a port. It covers only the screen whose name contains `Wokyis` (Settings can pick another), and hides if that screen goes away. Everything personal, like your city, tickers, channels and purifier, is set in its Settings window and stays on your Mac.

| Clock | Now Playing | Photos | Climate | Markets | Agents | Limits | Tokens | System |
|---|---|---|---|---|---|---|---|---|
| ![clock](docs/clock.png) | ![now playing](docs/music.png) | ![photos](docs/photos.png) | ![climate](docs/climate.png) | ![markets](docs/markets.png) | ![agents](docs/agents.png) | ![limits](docs/limits.png) | ![tokens](docs/tokens.png) | ![system](docs/system.png) |

## deskdash Widgets for your desktop

No dock screen needed: the same pages as macOS desktop widgets, on any Mac. Your AI plan's limits (Claude, ChatGPT
through Codex), the agent sessions that need you, tokens used, the clock and weather, the system's load, the music
playing, market prices and your photos, each in the sizes that suit it, plus one widget that turns through them all.

| Clock | Limits | Agents | System |
|---|---|---|---|
| ![clock widgets](docs/widgets/widget-clock.png) | ![limits widgets](docs/widgets/widget-limits.png) | ![agents widgets](docs/widgets/widget-agents.png) | ![system widgets](docs/widgets/widget-system.png) |

The pictures are drawn from made-up sample numbers.

**Requirements.** macOS 14 Sonoma or later, on an Apple silicon or Intel Mac (the app is built for both). No Xcode,
no account. Optional: [Homebrew](https://brew.sh)'s `zstd` (`brew install zstd`), so the token and limit counts include
Codex's older logs, which Codex compresses.

**Install from a release.** Releases are published on this repository's [Releases page](../../releases), as
`deskdash-Widgets-<version>.zip`, signed with a Developer ID and notarized by Apple, beside its `.sha256`. If that page
lists none yet, there is no download yet; build from source instead (see [On the Mac's desktop](#on-the-macs-desktop)).

1. Unzip it and move **deskdash Widgets** to Applications.
2. Open it. On its first run it starts its background feeder, which gathers what the widgets show, and adds it to
   your login items; macOS says so in a notification ("Background Items Added"). The app's General tab shows whether
   the feeder is running, and turns it off and on. If it says it needs approval: System Settings → General → Login
   Items, turn on deskdash Widgets.
3. Right-click the desktop → Edit Widgets, search for "deskdash", and drag the ones you want onto the desktop.
4. In the app: choose your city in Clock & Weather (until then there is no weather), the pages the turning widget
   shows, and, if you like, an album or folder of photos and market symbols. A widget's own settings (right-click it
   → Edit) choose its pages' pace and its market symbols.

What it shows comes from what is already on your Mac: Codex's limits and every agent's tokens are read from their
logs. Claude Code's limits need its status line to write them down: from a copy of this repository,
`scripts/install-claude-statusline.sh` (it keeps a status line you already have). Your settings are in
`~/.config/deskdash/config.json` (`config.example.json` lists every key).

**Privacy.** No analytics, no account, no credentials read. It contacts Open-Meteo (weather, for the place you chose),
Hyperliquid (crypto prices), Finnhub (US stocks you type, with your own key), Yahoo Finance (only if you turn it on,
for other symbols you type), and Apple or Spotify (a playing song's cover); everything else stays on the Mac. [docs/privacy.md](docs/privacy.md) lists every call and every file read, and
how to turn each off.

**On your iPhone** (in progress, simulator only so far): widgets for the Home Screen, StandBy and the Lock Screen, and
an app that makes an iPhone on a stand a second screen for your Macs. It reads the status files the Macs share in
iCloud Drive ([docs/other-macs.md](docs/other-macs.md)); [docs/iphone.md](docs/iphone.md) has the details.

**Uninstall completely.**

1. In the app's General tab, turn the feeder off (or System Settings → General → Login Items). Do this before
   deleting the app, so macOS forgets the login item.
2. Remove the widgets from the desktop, quit the app, and move it to the Trash.
3. Delete what it kept in your home folder:

   ```bash
   rm -rf ~/.config/deskdash ~/.local/state/deskdash ~/Library/Logs/deskdash-widgets.log ~/Library/Containers/local.deskdash.widgets.extension
   ```

   ```bash
   defaults delete local.deskdash.widgets
   ```

   `~/.local/state/deskdash` also holds what deskdash's Claude and Codex hooks write, and the dock screen's token
   history if you run the dock screen's deskdash on the same Mac: keep it in that case. If you installed from
   source, `scripts/build-widget.sh --remove` takes out its app and LaunchAgent.

## Pages

The pages rotate every 12 s (the clock gets 15 s). Hover over the dashboard for previous, pause or resume, and next. Clicking elsewhere advances one page. Clicks do not take focus from the app you are working in.

**Controls and Settings.** A gauge icon in the menu bar opens deskdash's menu: jump to a page, next or previous page, pause the rotation, **Hide for 10 Minutes**, **Settings…**, and **Quit**. Right-clicking the dashboard gives the short version of the same menu. Settings has eight tabs:

- **General**: the language, which screen, keeping the dock screen from being the main display (see [When the dock screen is the main display](#when-the-dock-screen-is-the-main-display)), which pages rotate and for how long, what the clock page shows (12/24-hour, system stats, the playing track), the Now Playing takeover and covers, the keep-awake schedule, and the brightness by day and at night.
- **Weather & Time**: search for your city (Open-Meteo, no key). Until you choose one there is no weather. Optionally the clock follows that place's time zone, and the clock page then names the city.
- **Photos**: an album from the Photos app, picked from a list, or a folder, and how the pictures show.
- **Markets**: add, reorder, or remove Hyperliquid symbols, each checked against Hyperliquid's list.
- **Telegram**: add or remove public channels, each checked through its public preview, and preview a channel's newest post on the dock screen.
- **Agents**: where each agent's sessions and limits come from, with whether each works and when it last reported, and a button that installs the Codex hook; how long finished and idle sessions show; the weeks in the token heatmap.
- **Alerts**: the sounds (each with a play button) and how they repeat, the card, the jumps to the agents page, and the low-limit alert. **Purifier**: connecting the Dyson purifier (see [Climate](#climate-the-dyson-purifier)), its status, and a fixed address.

Changes apply at once and are saved to `config.json`, writing only what differs from the defaults. `deskdash config` prints that.

**It never hides your windows.** The dashboard covers the dock screen only while nothing else is on it. When any app's window lands there, the dashboard drops behind all windows within a second, like a desktop picture, and it covers the screen again once that screen is clear. The same happens whenever the dock screen is the main display (the one with the menu bar), because that is where macOS opens new windows and dialogs.

- **Clock**: time, date (and the city, when the clock follows a place whose time differs from this Mac's), and the indoor temperature and humidity from a Dyson purifier (see [Climate](#climate-the-dyson-purifier)). Without one, outdoor readings for your city from [Open-Meteo](https://open-meteo.com) (no key, refreshed every 15 min). Along the bottom, this Mac's own load, in small versions of the Climate page's 10-segment bars:
  - **CPU**: amber from 70%, red from 90%.
  - **Temp**: the CPU cores' average temperature, a segment per 10 °C (see [System stats](#system-stats)). Colored by macOS's thermal pressure (green nominal, amber fair, red serious or critical) rather than by degrees, because Apple silicon runs its cores past 90 °C under load by design. It's in °F when the weather is. Macs without the sensors, such as Intel ones, leave it out.
  - **RAM**: colored by macOS's memory pressure (green normal, amber warning, red critical) rather than by how full it is, because macOS keeps memory full on purpose.
  - **Storage**: how full the fullest of the Mac's volumes is, its own and attached ones alike, over a thin bar per volume (up to four), each in its own fullness's color, so how many there are, and which is filling, shows too. Purgeable files count as free, the way Finder counts them. Amber from 80%, red from 90%.
  - **Network**: download and upload rates over Ethernet and Wi-Fi.

  While Music or Spotify plays, a line above them shows the cover, the title and artist, and a thin progress bar. With neither row showing, the time grows back to 360 pt.
- **Now Playing**: the cover, large, beside the title, artist, album, and a progress bar. This page only rotates in while something plays (see [Now playing](#now-playing-music-and-spotify)).
- **Photos**: the pictures of an album in the Photos app (`"photos": { "album": "Favorites" }`, by the name Photos shows: one of yours, a shared album, or a smart album such as Favorites), or of a folder you choose (`"photos": { "folder": "~/Pictures/deskdash" }`, its subfolders included: JPEG, HEIC, PNG, TIFF, GIF and WebP). For an album macOS asks once whether deskdash may read the Photos library (System Settings → Privacy & Security → Photos), and pictures kept only in iCloud are downloaded at the size the page needs. `deskdash ctl albums` writes the album names to the log. A different one each time the page comes round, shuffled, never the same twice in a row. Each is shown whole over a blurred copy of itself (`photos.fill` crops it to fill the screen instead), with the time and date in the corner (`photos.clock`) and the month it was taken, when the picture says. The next picture is decoded while the page is away, at most 2048 px, so showing it costs nothing, and the folder is listed again every 5 minutes, so new pictures join the rotation on their own. Nothing is copied or cached. To give it more time, set `"pages": { "durations": { "photos": 20 } }`.
- **Climate**: the purifier's readings, laid out like Dyson's own display. Inside temperature and humidity sit beside their icons. Each pollutant (CO₂, PM2.5, PM10, VOC, NO₂, and formaldehyde on models that measure it) gets a 10-segment level bar: segments 1–3 are the good band (green), 4–6 fair (amber), and 7–10 poor (red), so height and color agree from across the room. The outdoor weather sits in the corner. This page only appears while the purifier is reporting.
- **Markets**: Hyperliquid perps, three per page by default and up to five, sized to fill the screen: price, 24 h change, and a 24 h sparkline. With one or two on a page, the symbol and change sit above a larger price. Prices stream over Hyperliquid's WebSocket, about one 300-byte message per coin per second, and the screen redraws once a second. Prices dim if the feed goes quiet for a minute.
- **Agents**: every live Claude Code and Codex session, with what needs you first:

  | Color | State | Meaning |
  |---|---|---|
  | amber, blinking | **NEEDS YOU** | waiting on a permission prompt or a question |
  | blue | **WORKING** | running |
  | green | **DONE** | finished its turn in the last 15 min |
  | gray | **IDLE** | open but quiet; hidden after 12 h |

  This page only rotates in while some session is not idle. A thin bar per active session runs along the bottom of every other page, in the same colors.
- **Limits**: how much is left of your Claude and Codex plans' usage limits, a column per agent and a row per window, the 5-hour one and the week, all at one size so the same window sits side by side. A window a plan does not have (Codex Pro has only the week) keeps its place, marked; a row no agent has is left out. Each bar has a white tick where an even pace would leave it, so a bar that reaches past its tick has room to spare. The figures stay white while there is room. They turn amber when the window would run out before it resets at the pace so far ("RUNS OUT THU 18:00") or has under 20% left, and red under 10%. Otherwise the line under the bar says when it resets. A report older than 30 minutes says how old. This page appears once either agent has reported its limits (see [How plan limits work](#how-plan-limits-work)).
- **Tokens**: the tokens your coding agents used on this Mac: Claude Code, Codex, Gemini CLI and Muse Code. Today's count is large, with each agent's share under it, and the last 7 and 30 days, all time, and your streak of days with any use sit beside it. Underneath are the last 26 weeks as a GitHub-style heatmap: a column per week, a row per weekday from your calendar's first day of the week, and GitHub's shades of green, from none to the busiest quarter of your days. Today is outlined. While this page shows, the count catches up every 10 s. It appears once there is any use in those weeks (see [How token counting works](#how-token-counting-works)).

- **System**: the Mac's load over the last 10 minutes, as Activity Monitor graphs it, in four panels. **CPU**, with the load average beside the core count and the three busiest processes (one name's processes together, as a browser's helpers). **Temperature**, with macOS's thermal state and the 10 minutes' high and low. **Memory**, with what is used of how much, the memory pressure, and swap. **Storage**, a row per volume as Finder shows them (the startup disk, the Mac's other volumes, then attached drives; disk images, network volumes and hidden ones like Recovery left out), each with how full it is and what is free, and under them a graph of every disk's reads (blue) and writes (amber), which move where space used hardly does. Three rows fit; with more, the startup disk and the fullest two show, with a count of the rest. Plugging a drive in or ejecting one shows at once. Each figure takes the clock page's meter colors. A sample lands every 2 s; the graphs start empty when deskdash starts. The busiest processes come from libproc (proc_pid_rusage), only while the page shows, about 2 ms every 4 s; disk throughput from the I/O registry's block-storage statistics, as Activity Monitor's Disk tab reads them.

**Alerts.** When a session starts waiting on you, the display jumps to the agents page for 20 s, and an amber frame blinks around every page until nothing is waiting. When a session finishes, a green frame blinks for 6 s and the agents page shows for 10 s. Both jumps can be turned off in Settings → Agents. When a plan's 5-hour or weekly window drops under 20% left, the limits page shows for 20 s, once per window until it resets.

**Sounds and the alert card.** Off until you turn them on in `config.json` (`"alerts": { "sound": true, "card": true }`). Then each of those alerts also plays a sound (Glass when a session needs you, Hero when one finishes, Funk when a limit runs low; any of macOS's alert sounds by name), and a card on the dock screen says which session and what it waits for, in type you can read from the chair. It stays until what it is for is over (the session stops waiting, or you pick the finished one up again) or you click the dashboard. While windows are on the dock screen and the dashboard stays behind them, the card floats at the dock screen's top right instead, over those windows, without taking focus; its × closes it.

- The sound repeats until you are back: until anyone uses the Mac's keyboard or mouse, or what it rang for is over. It comes again after 30 s, then each wait is half as long again, up to every 3 minutes (`alerts.repeatSeconds`, `alerts.repeatMaxSeconds`), so a missed one is not the last without it turning into nagging.
- It rings through Notification Center (`alerts.notify`), as a notification saying what it is for, so macOS keeps it quiet the way it does any app's: in a Focus, Sleep included, and while the Mac is muted. deskdash.app is ad-hoc signed, and macOS keeps Notification Center from apps without a developer signature, so the notification goes through `osascript`'s `display notification` and shows under Script Editor. That is a Standard Addition and needs no Automation permission. Its banner leaves after a few seconds by default; the card is what stays. With `"notify": false` deskdash plays the sound itself at `alerts.volume`, Focus or not.
- No sound in quiet hours (`schedule.quiet`, and `schedule.weekend.quiet` when Saturday and Sunday have their own). The menu bar's **Quiet** switches it now, until the schedule next changes; `deskdash ctl quiet` does the same.
- While sounds are on and the Mac is muted or turned all the way down, a muted-speaker icon shows in the dock screen's top right corner, since no chime would be heard.
- `deskdash ctl chime waiting` (or `done`, `limit`) plays one and shows its card, whatever the settings, to try them. `deskdash snapshot alert` renders the card.

**Language.** The pages, menus, alerts and Settings follow macOS's language: English, or Traditional Chinese on a Mac set to it, dates, weekdays and durations included ("10月10日 週六", "1小時41分後重置"). Settings → General → Language, or `"language": "en"` or `"zh-Hant"` in `config.json`, picks one.

**Night.** From 23:00 to 08:00 the dashboard is at 35% brightness, and at 100% the rest of the day. On a panel that takes DDC/CI, the Wokyis's among them, that turns its backlight down (`display.backlight`), so the picture keeps its contrast; otherwise black is drawn over the page, which lowers the contrast too, since the backlight stays at full. Settings → General sets both levels. While you drag either slider, the dock screen shows that level, whatever the time, and returns to the schedule's shortly after. Without DDC the dimming has to be drawn: macOS has no public control for an external panel's backlight. From 08:00 to 23:00 it keeps the displays from idle-sleeping, or, with **Whenever it is not sleep hours** (`schedule.keepAwakeOutsideSleep`), at every hour outside sleep hours, weekdays' or the weekend's. That matters with an iPad as a Sidecar display: when macOS sleeps the displays it also ends the Sidecar session, which does not come back by itself. macOS can only keep all displays awake, not one, so turn **Keep the displays awake** off in Settings → General if the big monitor should sleep on its own schedule.

## Climate: the Dyson purifier

Dyson purifiers such as the Big+Quiet run a small MQTT server on the home network. deskdash finds the purifier by name over Bonjour (`<model>_<serial>`, so a new IP address does not matter), logs in with its local password, and asks for sensor data every 30 s. It only ever sends read requests, never settings. No Dyson cloud is involved at runtime.

The local password has to be fetched once, in **Settings → Purifier**. It comes from one of two places:

1. **The Wi-Fi sticker** on the purifier (also on the back of the manual): type the product Wi-Fi password printed there, and the Wi-Fi name as well if the purifier did not answer on the network. No Dyson account involved.
2. **Your Dyson account**: your email, then the one-time code Dyson emails you and your account password. The password is used once for that login and is never saved.

deskdash proves the password by reading the sensors once, then saves the device credential to `secrets/dyson.json`, which is gitignored and readable only by you, and connects. **Forget** deletes it again. The same setup runs in a terminal, with the typing hidden: `.build/release/deskdash dyson setup`. `deskdash dyson test` reads the sensors once at any time.

- If the readings say the sensors are off, turn on **Continuous Monitoring** in the Dyson app, so the sensors report while the purifier itself is off.
- Color bands: CO₂ under 800 ppm is green and over 1200 red. PM2.5 uses the US EPA breakpoints, 12 and 35 µg/m³. VOC and NO₂ use Dyson's 0–10 index: 0–3 good, 4–6 fair, 7+ poor. Formaldehyde uses WHO's 0.1 mg/m³.
- The login protocol follows [libdyson-neon](https://github.com/libdyson-wg/libdyson-neon), the library behind the Home Assistant Dyson integration.

## Telegram: channel alerts

New posts in the public channels added under Settings → Telegram take over the screen for 5 s: the channel's name, the post time, and the text as large as it fits, inside a Telegram-blue frame. There is no Telegram page in the rotation otherwise. Posts arriving together queue, 5 s each, and a burst keeps only the newest four.

```json5
"telegram": { "channels": ["telegram"] }   // t.me/<name>; also "seconds" (5) and "pollSeconds" (20)
```

It reads Telegram's public preview of each channel (`t.me/s/<name>`), so no account, bot, or token is involved. Every 20 s it asks only for posts newer than the last one seen, about 5 KB per check. The first check after a start only notes the newest post, so a restart never replays old ones. `deskdash ctl telegram` shows the newest post now, as a preview. Private channels cannot be read this way: they would need deskdash signed in as your Telegram account.

## Now playing: Music and Spotify

Music and Spotify announce every play, pause, skip, and new track with a system-wide notification (`com.apple.Music.playerInfo` and `com.spotify.client.PlaybackStateChanged`). deskdash listens for those, so it needs no permission, no account, and no polling. It uses no AppleScript either, which would make macOS ask for Automation access.

- It only sees players running on this Mac. To play Spotify on this Mac from your phone, use Spotify Connect: pick the Mac under devices, and its Spotify app plays and announces each track.
- Nothing shows until the first announcement after deskdash starts. A track that was already playing appears at the next pause, play, or track change.
- Neither player announces its playhead continuously, so the progress bar counts up from the last announcement. Spotify includes the position in each announcement. Music doesn't, so a Music track counts from its start, and dragging Music's playhead isn't seen.
- **Covers.** For Spotify, deskdash asks Spotify's public oEmbed endpoint by track ID. For Music, it asks Apple's iTunes Search by artist and title. Both are public and need no key. It's one lookup per album, about 100 KB. It does tell Spotify or Apple which track is playing; `"music": { "artwork": false }` turns covers off and shows a music note instead.
- `"music": { "takeover": true }` makes each new track take the screen for 5 s, the way a Telegram post does. It's off by default and also in Settings → General.
- `deskdash music` prints what the players announce, as they announce it. It's the quickest check that deskdash hears them. `swift scripts/fake-track.swift spotify` posts a made-up announcement, so you can try it without music (see the script for more).

## System stats

The clock page reads this Mac's load from the kernel every 2 s, and the numbers redraw with the clock's once-a-second tick:

- **CPU**: Mach's per-state tick counters.
- **Memory**: active, wired, and compressed pages, against the installed RAM.
- **Network**: the 64-bit byte counters of the `en*` interfaces. VPN tunnels are left out, because their traffic also crosses Ethernet or Wi-Fi.

All of that costs well under a millisecond. The SSD's free space goes through macOS's purgeable-space service and takes 6 to 40 ms, so it's read once a minute, off the main thread. `"stats": { "enabled": false }` removes the row and stops the sampling.

**Idle, sleep and quiet hours.** Off until you set them in Settings → General → Schedule (`schedule.idleMinutes`, `schedule.sleep`, `schedule.quiet`). Saturday and Sunday can have their own sleep and quiet hours (`schedule.weekend`); the day a moment falls on decides. The menu bar's **Sleep** and **Quiet** turn either on or off now, until the schedule next changes (`deskdash ctl sleep`, `ctl quiet`). After that many minutes without keyboard or mouse input, the dock screen goes black, and any input brings it back, as does an alert: a session waiting on you, one finishing, a card, a chime still ringing. In sleep hours (say 23:00 to 08:00) it stays black whatever happens, and deskdash lets go of the keep-awake hold so macOS may sleep the displays; only when the dock screen is the main display and someone is using the Mac does it stay on, since it is then their screen. While black the dashboard draws nothing, and it also turns the panel itself off over DDC/CI (`display.powerOff`, on by default), so the backlight goes out rather than lighting a black picture: the panel's power mode (VCP 0xD6) set to off, and back to on with input or an alert, or when deskdash quits or starts. The Wokyis panel takes it, as most monitors do. On Apple silicon DDC goes through IOKit's private IOAVService, as MonitorControl and BetterDisplay use it; a panel that does not answer is only drawn black.

**Temperature.** macOS has no public API for it, so it comes from the SMC, the controller that runs the Mac's fans and power. Any app can read the SMC through IOKit's public calls, without root or a permission prompt, and temperature monitors read it the same way. deskdash only reads it, never writes. Its sensors have undocumented four-letter names. deskdash averages the ones on the CPU cores, `Tp…` on the performance cores and `Te…` on the efficiency cores, 30 of them on an M6 Mac mini. Finding them takes 5 to 16 ms, once. A read then waits 3 to 6 ms on the SMC, under a millisecond of it CPU time, so it runs every 5 s, off the main thread.

The color comes from macOS's thermal pressure, not the degrees. On that M6 under load, the hottest core reached 96 °C and the average 72 °C, while the pressure stayed nominal and the fan turned at 2,300 of its 4,900 rpm.

## How agent status works

- **Claude Code**: no setup. Claude Code keeps a small registry file for each live session in `~/.claude/sessions/<pid>.json`, with `status` (`busy`, `idle`, `waiting`), what it is waiting for, and the session name. This covers sessions from the desktop app, from `claude` in a terminal or tmux, and `claude --bg`. deskdash only reads those `.json` files and never opens the `.key` files beside them. The format is Claude Code's own and undocumented. If an update changes it, `hooks/agent-status.sh claude` can be wired in through Claude Code's hooks instead.
- **Codex**: through its lifecycle hooks. `hooks/agent-status.sh` writes one small file per session to `~/.local/state/deskdash/agents/` on `SessionStart`, `UserPromptSubmit`, `PreToolUse`, `PostToolUse`, `PermissionRequest`, `Stop`, `Interrupt` and `SessionEnd`. It prints nothing and always exits 0, so it cannot block or change anything Codex does, and it costs about 10 ms per event. It needs `jq`, which ships with macOS 15 and later. To install it, from the checkout (Settings → Agents shows the full command, with a Copy button):

  ```bash
  scripts/install-codex-hooks.sh
  ```

  Then start `codex` and run `/hooks` to review and trust it. Codex will not run a new hook until you do. `--remove` takes it out again.

Sessions whose process is gone are dropped, even without a `SessionEnd`.
A `Stop` ends a reply. Only explicit task completion following work triggers the
completion alert. Failure and interruption have separate states. When reports for
one session disagree at the same update time, deskdash shows an unknown state
until newer evidence arrives. A delayed heartbeat describing an earlier transition
does not trigger a new alert.

## How plan limits work

The limits page reads what each agent itself reports about your plan. deskdash never touches a login or a token.

- **Codex**: no setup. After every reply Codex logs a `token_count` event with the plan's `rate_limits`: each window's percent used, its length, and when it resets. deskdash reads the last 512 KB of the newest logs under `~/.codex/sessions/`, a month back, only those events, every 5 s and only the files that changed, and takes the newest report among them: sessions on a local model (Ollama) report no plan limits, so the last one that does may be days back, and the page says how old it is. Codex compresses older logs to `.jsonl.zst`; deskdash reads those through `zstd` where Homebrew has it, and skips them otherwise. Codex homes beside `~/.codex` named after it (`~/.codex-paperclip`, where a tool runs Codex with its own `CODEX_HOME`) are the same plan: the newest report among them all counts, and so do their tokens. A window is the 5-hour one or the week by its length, not by its position, since Pro plans currently have only the week.
- **Claude Code**: on Pro and Max plans Claude Code hands its status line command the plan's `rate_limits` (`five_hour` and `seven_day`, each with `used_percentage` and `resets_at`) from a session's first reply on. `hooks/claude-statusline.sh` copies just that object to `~/.local/state/deskdash/limits/claude.json` and prints a short `5h 24% · 7d 82%` for the status bar. A status line you already had keeps working: the installer saves its command and runs it after. To install it, from the checkout:

  ```bash
  scripts/install-claude-statusline.sh
  ```

  `--remove` puts back what was there. The status line runs in Claude Code in a terminal; Claude's desktop app runs none.
- **Claude Code in the desktop app**: the app shows the plan's limits on its usage card, and a Claude session in the app can read them with the app's `get_usage` tool. `hooks/claude-usage.sh` takes that tool's JSON on stdin and writes the same file the status line does, with the plan's name. Nothing runs it on a timer, since each run would be a Claude session spending the plan it measures: put a line in your `~/.claude/CLAUDE.md` asking Claude to call `get_usage` and pipe it into the script before ending a turn when the file is more than 15 minutes old, and the page stays current while you work, which is when the numbers move. Settings → Agents shows when each agent's limits were last reported.

After a reset, the meter waits for fresh evidence before reporting a new allowance. The numbers are only as fresh as the agent's last reply: usage elsewhere (claude.ai, the ChatGPT apps) shows up after the next one. `deskdash limits` prints what the page would show, with when each window resets and when it would run out at the pace so far. In `config.json`, `limits.claude` and `limits.codex` point elsewhere (`""` leaves one out), `limits.alertBelow` moves the 20% alert, and `limits.jumpOnAlert` turns its jump off.

In **Sources → Agents**, choose Claude Code, Codex or events from other tools. These switches control
work status only. Quota and token sources have separate settings. A timestamp here refers to the latest
event in the current report. No event can mean the tool has no sessions or the hook is unavailable.
A running shell alone cannot establish AI activity. A hook without a live process needs an update within
15 minutes to keep showing busy or waiting. Conflicting simultaneous events show an unknown state.
A reply ending is distinct from a task explicitly reporting completion.

### On the Mac's desktop

The dashboard's pages also come as macOS desktop widgets, for a Mac without the dock screen, such as a laptop: Claude limits, Agents, Tokens, System, Clock, Now Playing, Markets and Photos, each in the sizes that suit it (small to extra large), and "deskdash", which turns through the pages as the dock screen does: use the footer arrows to turn or the pause button to hold the page, click a Mac to inspect its report, and right-click → Edit to choose its pages, how long each stays (30 seconds to 5 minutes), or to pause it on the page it shows (clicks still turn it). Each rotating widget keeps its own page, by its size. Which pages it shows, and in which order, is set for every rotating widget in the deskdash Widgets app (open it from Applications): tick the pages, drag them into order or use the arrows, with Select All, Select None and Default Order. The Markets widget, and the rotating widget's markets page, take their own symbols in Edit, as Yahoo Finance writes them ("2039.HK, AAPL, 0050.TW, BTC-USD"): stocks, funds, currencies or crypto, fetched by the widget itself from Yahoo Finance's public chart data at most once a minute (only the symbols are sent). Left empty, they show deskdash's Hyperliquid prices. They are drawn for arm's length rather than across the room: smaller figures, more of them, and live where macOS allows (the time, a track's progress). On a laptop the battery takes the disk's place.

```bash
scripts/build-widget.sh
```

That needs Xcode's SDK and an Apple Development certificate (macOS lists only widgets signed by a developer team), and installs three things in the home folder, so the widgets keep working wherever this checkout lives, even on a volume that is not mounted:

- `~/Applications/deskdash Widgets.app`: the widgets and the rotating widgets' page settings, with deskdash inside it as a helper app (`Contents/Helpers/deskdash Feeder.app`), apart so that macOS does not take the running feeder for the app itself.
- The LaunchAgent `local.deskdash.widgets`, which runs `deskdash widgets` at login. It gathers what the dashboard would show, writes it to `~/.local/state/deskdash/widgets/feed.json` for the widgets, and does nothing else: no window, menu bar icon, sounds or notifications, and nothing that touches a display (it never keeps the screen awake, dims, or changes the main display; the Mac's own settings decide). It works as little as it can: nothing at all while the displays sleep or the screen is locked, catching up when you are back; on battery, the load sampled every 10 s instead of 2 and the widgets redrawn every 5 minutes (a minute when a session needs you); in Low Power Mode, no live market prices either. It used about 0.5% of a core on power, and about 100 MB.
- `~/.config/deskdash/config.json`: its own settings, apart from the dock screen's. The deskdash Widgets app edits them in a window (the rotating widget's gear opens it): the rotating widgets' pages and their order; the language and 24-hour clock; the weather's place (a city search) and whether the clock follows its time zone, °C or °F; the photos' album or folder, how often they change, shuffle; default market symbols; idle sessions, which plan limits and whose tokens. `config.example.json` lists every key for editing by hand. Sleep hours, alerts and display settings have no effect here.

Then right-click the desktop → Edit Widgets and search for "deskdash". `scripts/build-widget.sh --remove` takes it all out again. To see the widgets' faces without installing, `swiftc -D SNAPSHOT -parse-as-library Widget/Extension/*.swift Sources/deskdash/WidgetFeed.swift Widget/snapshot.swift -o /tmp/widget-snapshot && /tmp/widget-snapshot DIR` draws every page in every size with sample numbers (`--real` uses this Mac's).

## How token counting works

deskdash processes usage records locally. When sharing is enabled, aggregate counts can reach
your other devices through the configured folder or private iCloud container. See [privacy](docs/privacy.md)
for shared fields and controls.

- **Claude Code** writes each session to `~/.claude/projects/<project>/<session>.jsonl`, and its subagents' in a folder beside it, a workflow's agents included. Every reply there carries the API's token counts. A reply in several parts is written as several lines, each with the reply's counts so far, and a resumed or forked session copies earlier replies into its new file, so each reply counts once, by its message id, at its largest. For fragments reconciled in the same scan or while the credited day is still in the seven-day report,
  the earliest timestamp with usage fields determines the local day even if the final fragment arrives first.
  Existing historical maxima are preserved when their source cannot be reconstructed.
- **Codex** writes each session to `~/.codex/sessions/YYYY/MM/DD/rollout-*.jsonl` (`archived_sessions/` once archived), with a `token_usage_record` per response, counted once by its id. Older versions wrote only the session's running total (`token_count`), which deskdash counts by its differences.
- **Gemini CLI** keeps each session as one JSON file in `~/.gemini/tmp/<project>/chats/`, with each reply's `tokens`, and writes it over as the session grows. deskdash reads a session again whenever it changes, and its count replaces the one before. Across files it counts matching session and message IDs once. Copies with conflicting usage or dates suppress live reporting while the conflict affects the last seven days. A nonzero cache count needs a total to establish whether input includes it. Without both IDs, separate files are counted independently.
- **Muse Code** writes each session to `~/.local/share/muse/sessions/YYYY/MM/DD/<session>/session.jsonl`, and each subagent's to its own `subagent/<id>/session.jsonl` below it. Every model call there is a `model_completed` event with its usage.
- **Not counted**: Cursor and MiniMax Code keep no token counts on the Mac. Cursor's are on Cursor's servers, and MiniMax Code's are only in the output of a run. DeepSeek Harness compresses its sessions with zstd, which macOS has no built-in decoder for.
- **What counts**: every token the models took in or wrote: new input, cache writes, cache reads, and output, reasoning included, as ccusage and tokscale total them. Cache reads are the conversation so far, read again on every turn, so they are most of it: 98% of a busy day of Claude Code. The Claude app's own stats leave the cache out, so its total is far smaller. `deskdash tokens` prints each kind, day by day.
- **Days** are this Mac's calendar days. When a Codex rollout has only cumulative usage,
  a revised cache split can move input between categories within the same day and counter
  segment. Corrections are bounded by that segment's input. A later day cannot establish
  which earlier requests changed. A missing cache field leaves previously credited reads
  intact. Equal input and output totals favor the live Codex split over retained history.
- **History**: Claude Code deletes transcripts after 30 days (`cleanupPeriodDays` in its settings), so deskdash keeps each day's totals in `~/.local/state/deskdash/tokens.json`. All time, and the heatmap, start with whatever logs are on the Mac when you first run it, and fill in from there.
- **Cost**: the first read of the logs takes a fraction of a second (450 MB, three months of heavy use, in half a second). After that deskdash reads only what was added: every 10 s while the tokens page shows, and every 5 minutes otherwise. Between those 5-minute passes it looks only at new sessions and ones written in the last day, about 1 ms even with thousands of logs, so a session resumed after a longer break is counted within 5 minutes.
- Agent log formats can change. Incomplete, duplicated or unsupported records may affect counts. `deskdash tokens --watch` prints changes to today's verified count. It resets its baseline at local midnight and after gaps.
- A partial final JSON line waits for the writer to finish. A complete last record counts once even without
  a trailing newline. The [scan coverage rules](docs/other-macs.md#reading-usage-totals) explain when current usage is withheld.

Use `deskdash tokens --audit-day 2026-02-03` to compare one local calendar day. The report
lists each tool's new input, cache reads, output and total from readable logs, retained history
and the merged view. A signed difference subtracts history from logs. Missing evidence is
marked unavailable. Rotated logs, a disabled source or an older overcount can each make the
history larger. A positive difference can reflect a pending history save. This command leaves
history unchanged. Before comparing with provider reports, match the time zone, account set
and tool scope. The local report can include multiple accounts and excludes activity on other
machines. It cannot verify billing or account-wide usage.

### Compare daily usage with a provider report

Normalize an export locally to the five columns below. Use one row per calendar day in the
provider's time zone, with no account, project or request identifiers. Count cache writes
in new input, cache reads separately, and reasoning once in output. Subtract cache reads
from input if the provider includes them. Skip days where the split is unknown.

```sh
deskdash tokens --compare-usage codex UTC <<'CSV'
day,new_input,cache_read,output,total
2026-03-08,3,7,4,14
2026-03-09,6,14,8,28
CSV
```

Replace the fictional numbers with your own. Choose `claude`, `codex`, `gemini` or `muse`
and UTC or a named time zone such as `America/Los_Angeles`. The command reads up to 64 KiB of
unquoted UTF-8 rows from standard input and scans the selected tool's configured folder once.
For Codex it excludes sibling homes. It makes no network requests and neither reads nor writes
retained history. Each difference subtracts the supplied number from the readable local count.
Exit codes are 0 for equal fields across all supplied days, 1 for a difference, 2 for invalid
input and 3 if any day lacks evidence or a log could not be read. A malformed usage record
can have an unknown date. The comparison withholds all daily matches and differences for
that scan. It also withholds them when the same Codex response ID, Gemini session and message ID pair, or Muse session sequence
has conflicting counts or reporting days. For Claude, comparison requires a message or
request ID. An event UUID alone cannot identify a whole streamed reply. A request appearing
under different counting keys also makes the comparison unavailable. These stricter checks
apply to comparison only. Identical copies with stable reply IDs count once. The command does not infer
zero from missing logs. It cannot detect a deleted transcript, identify the account behind a
record, or validate an invoice. Do not compare account-wide totals against a subset of devices.

In `config.json`, `tokens.claude`, `tokens.codex`, `tokens.gemini` and `tokens.muse` point elsewhere (`""` leaves an agent out), and `tokens.history` moves the history file.

## Build and run

It needs macOS 14 or later and the Command Line Tools (`xcode-select --install`); no Xcode, no Homebrew. From the checkout:

```bash
scripts/build.sh
```

This compiles the binary (`.build/release/deskdash`, fine for the commands below) and wraps it in `deskdash.app`, bundle ID `local.deskdash`, which is what the login service runs. The wrapper exists for macOS's Local Network permission, which the purifier connection needs. macOS tracks that permission for a bare binary by a build ID that changes on every compile, so each rebuild would silently block the purifier ("Local network prohibited"). An app bundle registered with LaunchServices keeps the permission across rebuilds. macOS asks once; answer Allow.

To run it at login, as a LaunchAgent that launchd restarts if it exits:

```bash
scripts/install-service.sh                             # installs local.deskdash and starts it; --remove takes it out
launchctl kickstart -k gui/$(id -u)/local.deskdash     # restarts it, after scripts/build.sh
tail -f ~/Library/Logs/deskdash.log                    # its log
```

Right-click → Quit (or Quit in the menu bar) stops it until the next login; `scripts/install-service.sh` starts it again sooner. `--print` shows the LaunchAgent without installing it.

Other ways to run it:

```bash
.build/release/deskdash --windowed             # a normal window on the big screen, for trying changes
.build/release/deskdash snapshot --demo        # render each page to snapshots/*.png with sample data and exit
.build/release/deskdash snapshot settings      # render each Settings tab to snapshots/settings-*.png
.build/release/deskdash ctl next               # also: prev, pause, resume, reload, demo, page agents, capture FILE,
                                               #       hide [MINUTES], show, quit, chime waiting|done|limit
.build/release/deskdash windows                # each display and whose windows are on it
.build/release/deskdash music                  # what Music and Spotify announce, as they do; Control-C stops
.build/release/deskdash tokens                 # the tokens Claude Code and Codex used, each day; --watch follows today's
.build/release/deskdash limits                 # what is left of Claude's and Codex's plan limits, and when each resets
swift scripts/fake-track.swift spotify         # pretend Spotify started a track (also music; paused, stopped)
```

`ctl demo` toggles three sample sessions, one of them waiting, to preview the alerts on the real screen. `ctl capture out.png` saves what the live window is showing, without a screen-recording permission.

**Keeping macOS's permissions across rebuilds.** `scripts/build.sh` signs deskdash.app ad hoc, and macOS files privacy permissions (Local Network aside, which follows the bundle ID) under that exact build, so after every rebuild it asks again, for example to read `config.json` when the checkout is on an external drive, and the service waits on the prompt. Run this once to sign with a stable, self-signed identity of your own instead; macOS then asks one last time and keeps the answers:

```bash
scripts/make-signing-identity.sh   # --remove deletes it
```

It adds "deskdash local signing" to your login keychain, trusted for nothing, for codesign only. The first build with it asks for your login password, to let codesign use the key; choose Always Allow.

## Configure

Settings writes `config.json` in the checkout, but hand edits are fine too. Every key is optional, and `config.example.json` documents them all (`cp config.example.json config.json` starts from it). `config.json` and `secrets/` are gitignored, because they hold your city, tickers, channels, and the purifier's credential. The running dashboard reloads `config.json` within 2 s. If a change doesn't parse, the error shows in red at the top of the screen and the previous settings stay in force. When Settings saves, it rewrites the file without comments.

## What leaves this Mac

deskdash has no account of its own and no server. It only talks to:

- **Open-Meteo**: your city's coordinates, every 15 min, and the name you search for in Settings.
- **Hyperliquid**: your symbols, over one WebSocket.
- **Telegram**: the names of the public channels you watch, every 20 s.
- **Spotify or Apple**: the playing track, once per album, while covers are on.
- **Finnhub**: the desktop widgets only, the US stock symbols you give them, with the free key you paste in the app.
- **Yahoo Finance**: the desktop widgets only, and only once you turn it on (experimental): the other market symbols you give them. [docs/privacy.md](docs/privacy.md) lists the widgets' calls and reads.
- **Dyson**: your account email, the emailed code, and your password, once, and only if you connect the purifier through your account. After that, deskdash talks to the purifier on your own network only.

## When the dock screen is the main display

macOS opens windows and dialogs on the main display, so while the dock screen is main the dashboard stays behind them. Two settings in `config.json` keep it from being main:

- `"display": { "keepOffMain": true }`: when a monitor is connected and the dock screen is main, deskdash makes the monitor main, as dragging the menu bar in System Settings → Displays does, and the arrangement is kept for that set of displays.
- `"display": { "virtualMain": true }`: for a Mac you sometimes use remotely, through Parsec or Screen Sharing, with no monitor plugged in. Once the dock screen has been the only display for 10 s, deskdash adds a virtual display (1920×1080 points by default; `virtualWidth`, `virtualHeight`, `virtualHiDPI`) and makes it main. The remote session gets a full-size desktop there (in Parsec, switch to it with the client's monitor menu), and the dock screen keeps the dashboard. Plugging in a monitor removes the virtual display at once, and it goes away when deskdash quits. If you sit in front of the dock screen alone while it is on, the menu bar is on a screen you cannot see: right-click the dashboard and untick **Virtual Main Display When Alone**.

  This uses CoreGraphics' private `CGVirtualDisplay`, the API BetterDisplay and DeskPad use for their virtual screens, so a macOS update could change it. `deskdash displays --try-virtual` adds one for 3 s, without changing the main display, to check that yours supports it, and `deskdash displays` lists the displays and which is main.

## Tips

- Keep the big monitor as the main display (System Settings → Displays → Arrange, where the white menu bar sits).
- Changing which display is main can make macOS move your whole desktop to the other screen. macOS files the main display's Spaces under a generic `Main` key and every other display's under its own ID, so when the main display changes, the Space holding your windows can end up on the dock screen. The dashboard stays behind those windows. To send one back, use Window → Move to (your monitor's name), or hover the window's green button. Unplugging the dock also sends every window to the big monitor.
- Footprint, measured on a Mac mini: about 1.1% of one CPU core with the pages rotating, and 1.3% while a track plays, since its progress bar moves every second. The window server's share stays within its own swings. Memory is about 55 MB once the Settings window has been opened. Nothing animates continuously: the display redraws once a second, and alerts blink on that tick. A smooth pulse cost an extra 2 to 5% of a core for as long as it ran, whether SwiftUI or Core Animation drew it.

## License

[MIT](LICENSE): the original by xyzlabsplt, the fork's changes by Wuhp101. Code and data from others, and their licenses, are listed in [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md); a release carries both files. deskdash is not affiliated with Wokyis, Dyson, Hyperliquid, Telegram, Spotify, Yahoo, Anthropic, OpenAI, or Apple.
