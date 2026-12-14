# deskdash Widgets and your privacy

deskdash Widgets is three programs in one app: the **widgets** (a WidgetKit extension, sandboxed), the **settings
app** (deskdash Widgets.app), and the **feeder** (`deskdash widgets`, a background program that gathers what the
widgets show). This page lists everything they send over the network and everything they read on your Mac, taken
from the code. Each entry names the file and function that does it, so you can check.

## In short

- **Storage.** The feeder reads local sources. Shared summaries can include device names, system readings,
  usage and plan limits. If usage sharing is enabled, a missing count can carry a reason
  (scanning, incomplete, unverified or no records). Turning off usage sharing omits both the
  count and the reason from new reports. The iPhone app uses its private iCloud container.
  The Mac also supports a folder
  you configure, including one synced by another provider. Anyone with access to that folder can read the files.
- **Network.** The default configuration contains no market symbols, weather location or cover lookups.
  Existing explicit settings survive an upgrade. The table lists optional services used by the widgets and feeder.
  These services receive requests directly from your device. The app does not need a deskdash backend.
- **Keys.** The widgets do not need agent sign-in files. A Finnhub key you enter for US stock prices is stored in
  `~/.local/state/deskdash/widgets/quotes.json` and sent to Finnhub in a request header.
- **Distribution.** Apple handles TestFlight and may provide diagnostics and feedback to the developer.
  The Mac updater uses private iCloud Drive for releases and update receipts. This is separate from device reporting.
- **Other modes.** The full desktop service can also request public channels from Telegram (channel names),
  and Dyson setup contacts Dyson for authentication and device discovery. Configured purifiers use local MQTT.
  These integrations are separate from the widget feeder.

## Network: what is sent, to whom, when, and how to turn it off

The Mac apps and extension use `ProviderRequest` for optional web requests. HTTPS requests are
restricted to each provider's hosts. The price stream uses a fixed secure WebSocket address.
This session declines redirects, cookies, credential storage and URL caching. Artwork URLs
returned by a service must match its allowed hosts (Apple's mzstatic.com subdomains or listed
Spotify image hosts). A changed CDN or redirect can leave artwork or a quote unavailable.
These limits do not affect a link you open in your browser, the local purifier connection,
the app's own saved quotes or Apple's system services.

| Who | Sent | When | Turn it off |
|---|---|---|---|
| **Hyperliquid** (`wss://api.hyperliquid.xyz/ws`, `https://api.hyperliquid.xyz/info`) | The market symbols in `markets.symbols`: empty by default | The feeder holds a WebSocket open while it runs, one subscription per symbol, and asks for 24 hours of 15-minute candles every 10 minutes. Paused in Low Power Mode | `"markets": { "symbols": [] }` in `~/.config/deskdash/config.json` |
| **Open-Meteo forecast** (`https://api.open-meteo.com/v1/forecast`) | The latitude and longitude of the place you chose, and °C or °F | Every 15 minutes (2 after a failure), only once a place is chosen. No place is set until you choose one | Choose no place, or `"weather": { "enabled": false }` |
| **Open-Meteo city search** (`https://geocoding-api.open-meteo.com/v1/search`) | The city name you typed, and English or Chinese | Only when you press Search in the app's Clock & Weather tab | Don't search |
| **Hyperliquid, from the widgets** (`https://api.hyperliquid.xyz/info`) | Nothing of yours: every perp's prices, and 24 hours of candles for each crypto pair you typed (`BTC-USD`) | While a markets page shows; at most once a minute per symbol | Type no crypto pairs |
| **Finnhub** (`https://finnhub.io/api/v1/quote`, `/stock/profile2`) | One US stock symbol per request, and your key in the `X-Finnhub-Token` header | Only for US symbols you typed, once you pasted a key; at most once a minute per symbol, the company's name once a week | Remove the key in the app's Pages tab, Price sources |
| **Yahoo Finance** (`https://query1.finance.yahoo.com/v8/finance/chart/<symbol>`), experimental | One market symbol per request, with a generic `Mozilla/5.0 (Macintosh)` User-Agent | Only once you turn it on (Pages tab, Price sources; off by default), for symbols you typed that the sources above do not cover or do not answer, while a markets page shows; at most once a minute per symbol, at most 8 symbols | Turn it off: prices kept from it are dropped too |
| **Apple iTunes Search** (`https://itunes.apple.com/search`), then the cover image it names | The artist and title of the song playing in Music | Once per album, when Music announces a track without a cover | `"music": { "artwork": false }` |
| **Spotify oEmbed** (`https://open.spotify.com/oembed`), then the cover image it names | The Spotify track or episode ID playing | Once per album, when Spotify announces a track without a cover | `"music": { "artwork": false }` |

Where each is in the code:

- Hyperliquid: `Sources/deskdash/Markets.swift`, `MarketsService` (`ProviderRequest.marketStream`, `infoURL`, `stream`, `refreshSparks`,
  `post`); `apply(symbols:)` opens nothing for an empty list. Default symbols: `Config.Markets.symbols` in
  `Sources/deskdash/Config.swift`. Low Power Mode: `WidgetFeeder.apply` and `readPower` in
  `Sources/deskdash/WidgetFeeder.swift`.
- Open-Meteo forecast: `Sources/deskdash/Weather.swift`, `WeatherService.apply` and `refresh`; nothing without
  `Config.Weather.coordinates` (enabled and a latitude and longitude), and `place` is empty by default.
- Open-Meteo city search: `Widget/Host/HostApp.swift`, `SettingsModel.search`.
- The widgets' prices: `Widget/Extension/Quotes.swift`, `Quotes.download` (which source, in order), `Hyperliquid`,
  `Finnhub` and `Quotes.yahoo` (the requests), `fetch` (8 symbols), `quote` (a minute's cache, dropped when its source
  is no longer allowed); called from `Widget/Extension/Widgets.swift` only with a non-empty symbol list. Which source a
  symbol may use: `QuoteSources` in `Sources/deskdash/WidgetFeed.swift`, written by the app's `PriceSources`
  (`Widget/Host/SectionTabs.swift`).
- Covers: `Sources/deskdash/NowPlaying.swift`, `CoverLookup` and `NowPlayingService.lookUpCover`, which returns at
  once when `music.artwork` is off (`Config.Music.artwork`, off by default).

Not in the widgets: the dock screen's app (`deskdash` without `widgets`) can also watch public Telegram channels
(`t.me`) and connect a Dyson purifier (Dyson's cloud once, then the purifier on your network). Those services are
created only by the dock app (`Sources/deskdash/AppDelegate.swift`); the feeder creates its own short list
(`WidgetFeeder.init`: markets, weather, agents, system, music, tokens, limits, photos) and none of them.

## On your Mac: what is read

Everything here is read, not changed, unless it says "writes".

**The feeder** (`deskdash widgets`, `Sources/deskdash/WidgetFeeder.swift`):

- **Its settings**: `~/.config/deskdash/config.json`, made with no settings in it on its first run
  (`Sources/deskdash/WidgetHome.swift`).
- **Claude Code sessions**: `~/.claude/sessions/<pid>.json` only, never the `.key` files beside them
  (`Sources/deskdash/Agents.swift`, `claudeSessions`); whether each session's process is alive,
  from the process table (`Proc.isAlive`). The files hooks write per session, in
  `~/.local/state/deskdash/agents/` (`agents.stateDir`), if you installed the hooks. The reader ignores symbolic links and
  records larger than 256 KiB. Switch off a tool in Sources → Agents to omit its events from status,
  alerts and publication. Hook files can still be written by the tool. The local widget feed includes
  the latest event time for each reported tool category.
- **Plan limits**: `~/.local/state/deskdash/limits/claude.json`, written by deskdash's own Claude Code status line
  or `hooks/claude-usage.sh` if you installed one (`limits.claude`); the newest of Codex's session logs of the last
  month under `~/.codex/sessions/` and `~/.codex-*/sessions/` (`limits.codex`) (`Sources/deskdash/Limits.swift`,
  `LimitsReader`, `CodexHomes`).
- **Token counts**: Claude Code's transcripts (`~/.claude/projects/`), Codex's logs (`~/.codex/sessions/`,
  `archived_sessions/`), Gemini CLI's (`~/.gemini/tmp/*/chats/`) and Muse Code's (`~/.local/share/muse/sessions/`)
  (`tokens.*`). These logs hold whole conversations: only the lines that carry token counts are decoded, and only
  the counts and their times are kept (`Sources/deskdash/Tokens.swift`, `TokenScanner`). Writes each day's totals to
  `~/.local/state/deskdash/tokens.json` (`tokens.history`).
- **Compressed Codex logs** (`.jsonl.zst`): decompressed by running Homebrew's `zstd -dcq` on them, if it is
  installed; otherwise skipped (`Sources/deskdash/Limits.swift`, `Zstd`). That is the only other program the feeder
  runs, besides the app's own `deskdash-widgets reload` (`Sources/deskdash/WidgetExporter.swift`, `reload`), which asks
  macOS to redraw the widgets.
- **Music**: what Music and Spotify announce to every app as they play (title, artist, album, position), through
  their own distributed notifications (`Sources/deskdash/NowPlaying.swift`, `NowPlayingService.start`). No
  AppleScript, nothing asked of the players.
- **Photos**, only if you chose them: the pictures of `photos.folder`, or of the album named in `photos.album`
  through PhotoKit, which asks your permission first (`Sources/deskdash/Photos.swift`,
  `Sources/deskdash/PhotoLibrary.swift`). Both are empty by default.
- **The system's numbers**, from macOS's public interfaces: CPU and memory (Mach host statistics, `sysctl`), each
  process's CPU time and name (libproc), network bytes in and out of the Ethernet and Wi-Fi interfaces, the mounted
  volumes' size and free space, disk reads and writes (IOKit), the CPU's temperature from the SMC (read only, never
  written), the GPU's load, and the battery (IOKit power sources) (`Sources/deskdash/SystemStats.swift`,
  `WidgetFeeder.battery`).
- **Writes** what the widgets show to `~/.local/state/deskdash/widgets/`: `feed.json`, and `cover.jpg` and
  `photo.jpg` scaled down (`Sources/deskdash/WidgetExporter.swift`). Its log goes to
  `~/Library/Logs/deskdash-widgets.log`. Background sharing records availability, aggregate counts and
  numeric write error codes. The separate `deskdash share` command can show local names, paths and errors
  for troubleshooting. Review its output before sharing it.

**The settings app** (`Widget/Host/`):

- Reads and writes `~/.config/deskdash/config.json` (`ConfigFile`) and `~/.local/state/deskdash/widgets/pages.json`
  (`WidgetPages`, in `Sources/deskdash/WidgetFeed.swift`).
- If writing the iPhone settings fails, the Mac keeps the pending preferences (including editor name,
  selected device IDs and card options) in a private local directory at
  `~/.local/state/deskdash/widgets/phone-drafts/`. The filename hashes the destination path and
  directory identity. Reopening the same destination retries the save. A successful retry empties
  the draft. An abandoned draft remains local until the state directory is cleared.
- Lists the shared folder and reads the status files in it, while the Macs tab shows, and makes iCloud Drive's
  `deskdash` folder only when you press "Use iCloud Drive" (`Widget/Host/MacsTab.swift`).
- Lists the names of your Photos albums, after asking permission, when you open the Photos tab
  (`SettingsModel.loadAlbums`); a folder only when you choose one (`chooseFolder`).
- Registers the feeder as a login item, and checks whether `~/Library/LaunchAgents/local.deskdash.widgets.plist` (a
  from-source install) exists and when `feed.json` last changed (`Widget/Host/FeederService.swift`).

**The widgets** (`Widget/Extension/`), sandboxed by macOS (`Widget/Extension.entitlements`): may read only
`~/.local/state/deskdash/` (the feed, its pictures, `pages.json`, `quotes.json` and `limits/claude.json`) and the network (Hyperliquid, Finnhub
and, if turned on, Yahoo Finance, above). They keep a minute's market prices and which page each widget shows in their own container.

## Other Macs: the shared folder

With `share.publish` enabled (the default), the Mac writes to the iPhone app’s iCloud Documents
folder when available and to any explicit `share.folder`. Automatic discovery checks the
[paired phone identifier](iphone.md#pairing-a-mac-build-with-a-phone-app) in the Mac build.
It ignores unrelated containers and symbolic links at the root, container or Documents directory. Clearing the custom folder leaves iCloud reporting
enabled. Turn off publishing to stop future writes and relays from this Mac. Existing copies remain.
In the Mac settings, **Stop sharing** clears the selected folder and turns publishing off,
including when the automatic iCloud folder appears later. **Use automatic folder** only clears
the custom location and keeps the current publishing choice.

On first launch with no configuration file, the usual defaults apply. If an existing file
cannot be decoded, or disappears while the process is running, the feeder and dock dashboard
pause publishing and relaying until they load valid settings. The widget settings window
refuses to overwrite an unreadable file or a file changed since it was loaded. Reloading
discards unsaved changes. A deliberately removed configuration is treated as a new installation
on the next launch. To keep publishing off across launches, save `share.publish` as `false`.

A Mac can relay older clients’ reports from the custom folder into iCloud, keeping the original report time.
When the feeder detects a sharing change, it cancels the previous relay. The relay checks for cancellation
after reading each folder and before writing each report. It rereads the original device file
and destination under file coordination. A changed or missing source, a pending download,
a destination that disappeared during this pass or an equal or newer destination defers the copy.
A conflict copy alone cannot authorize a relay. Coordination only covers changes visible on this Mac.
A write that already started may finish.
Turning off publication does not erase earlier reports or clear copies cached on other devices.

The iPhone, iPad and Mac also share layout settings in `settings/phone.json`.
The hidden list contains the IDs of hidden Macs. Each visibility edit also records a revision keyed by a
SHA-256 digest of the ID. This persists after showing the Mac again to reject stale edits. Anyone who
knows an ID can match its digest. The iPhone records its read time,
build and aggregate device, delivery, revision match, delay, download and error counts in `settings/phone-seen.json`.
The iPad writes the same fields to `settings/pad-seen.json`. No unique mobile hardware identifier is added.
The receipt contains no device identifiers, names, paths or error descriptions. The last 300 diagnostic lines in `.deskdash-iphone.log`
can include app or widget read times, access results, counts and error codes. Older versions could include
folder names or system error descriptions. The app and widgets can share a local snapshot
through their app group or shared keychain. An opaque local generation identifies the selected
folder configuration. Changing that selection invalidates the old snapshot. The widget extension can read that snapshot,
including any shared task titles. It filters hidden devices and builds a separate entry for each
widget size before handing entries to WidgetKit.

Lock Screen entries contain aggregate counts only. Home Screen and StandBy entries can include
the names, link identifiers, report times, reporting intervals and selected readings of the Macs
shown. The large widget can include one meter name, label, value and display parameters, including
a custom meter when shared. Entries omit task titles, project names, per-tool token counts,
local model samples, process lists, storage volumes and measurement histories.

A newer report replaces the older one even if fields have been removed. A change in shared data
categories prompts the app to request a redraw when it reads that change. The system controls
redraw timing. A disconnected device or a previously rendered widget can still show older data.
Hiding a Mac filters the display and does not delete its report from the app cache or iCloud.

When the companion is installed, the paired iPhone sends WatchConnectivity a replacement summary
of the visible Macs’ report times and optional reporting intervals. These reveal activity timing
and the number of reporting devices. The payload omits names, IDs, task content, model and usage
data, network details and folder settings. Demo and invalidated snapshots send an empty summary.
The previous summary can remain on a disconnected Watch until delivery resumes. The Watch has no
direct access to the phone’s shared keychain or iCloud container.

The status file holds (`RemoteStatus` in `Sources/deskdash/RemoteStatus.swift`, built by `SharePublisher.build` in
`Sources/deskdash/Share.swift`; `deskdash share` prints exactly what this Mac would write):

- the machine id: 16 hex digits of a SHA-256 over the Mac's hardware UUID, kept in `~/.local/state/deskdash/machine-id`
  (never the serial number or the UUID itself);
- the Mac's name: `share.name`, or the computer's name as Sharing settings give it;
- when it was written, and how often it writes;
- CPU, GPU, temperature, memory, swap, network and disk rates, the load, volume sizes and free space,
  and the last 10 minutes of CPU, memory, temperature and disk rates. **Not** the busiest processes' names;
- the battery's level and state, on a laptop;
- session counts by state, including waiting, working, done, idle, failure, interruption, cancellation,
  ended replies and unknown states. Their names and projects only with
  `share.sessionNames` (off by default: a session's title can say what you are working on);
- tokens counted today and in the last 7 days, by agent, plus both period start times and the time of the usage scan.
  These can reveal the local UTC offset. Only the built-in tool keys (claude, codex, gemini, muse)
  appear in the usage breakdown. Unknown labels are dropped on receipt and before direct or relayed
  publication. Their counts remain in the aggregate when the breakdown is valid.
- plan windows, report times and whether each is below the source Mac’s alert threshold. Custom meters require opt-in, including after an upgrade;
- build information and whether the report was direct or relayed, when available.

What it reads: the other `.json` files in the folder, each at most 256 KB; a file that is only an iCloud placeholder is
asked for with `FileManager.startDownloadingUbiquitousItem` (`RemoteFolder.scan`). The feeder puts the other Macs into
`feed.json` for the Macs widget, and for a meter with the same id the newest report wins (`RemoteStatus.merge`). The
dock screen's app writes the same file when `share.folder` is set, and reads nothing.

macOS asks once before a program may read iCloud Drive: the settings app and the feeder each ask for themselves.

Set `share.publish` to false to stop publishing. Clearing `share.folder` alone leaves automatic iCloud sharing on.
Changes apply when the next report replaces the file. They cannot recall copies on other devices.

Status, phone settings and mobile read receipt readers accept regular files up to 256 KiB. They reject symbolic links at the
file or its immediate parent. Choose the actual shared directory when configuring a folder. The same size limit
applies before publishing these files, so an oversized update leaves the previous copy in place. The iPhone
diagnostic log also uses bounded reads. These checks do not authenticate the author of a shared file.

Private Mac builds can include their release number alongside the commit and date in a shared status report.
The separate private update channel limits installation receipts to regular files of at most 4 KiB. Its reader
and writer reject symlinks at the channel, receipts folder and receipt file. Matching a recent report to a receipt
provides operational evidence only. The updater independently checks release signatures before installation.

## Removing every trace

See "Uninstall completely" in [README.md](../README.md#deskdash-widgets-for-your-desktop): the app, its login item, and the
folders above.

## Optional local model sources

In Sources → Agents, adding a local source leaves monitoring and sharing off. Test connection sends a
single GET even while paused. Enabling monitoring repeats the check every 30 seconds while the feeder
runs. Removing or pausing the source stops checks. Each Mac has its own list of up to eight sources.

- Requests go to 127.0.0.1 only, ports 1024–65535. Paths are fixed by provider. No account key, prompt,
  cookies, redirects or inference requests. A service requiring authentication reports that limitation.
  Use only a port you control. A local service may have its own external connections.
- [Ollama](https://docs.ollama.com/api/ps) uses /api/ps for loaded model names.
  [LM Studio](https://lmstudio.ai/docs/developer/rest/list) uses /api/v1/models for available and
  loaded model counts. A loaded model can be idle. Multiple instances of one model count once.
  [llama.cpp](https://github.com/ggml-org/llama.cpp/blob/master/tools/server/README.md) requires
  metrics and reports the requests_processing gauge from /metrics. Requests may include preprocessing.
- Custom JSON sources expose /deskdash/status and return e.g. `{"timestamp":1700000000,"generating":2}`.
  Supply the Unix time in seconds of the actual measurement and at least one integer count.
  Use `available` for available models, `loaded` for loaded models, `processing` for active requests
  and `generating` for active generations. Omit unknown counts. Zero means an observed zero.
  The monitor rejects future timestamps, samples older than 90 seconds and conflicting or older
  observations while a more recent sample is current. Polling can miss short jobs.
- Source settings stay on the Mac. Only provider type, sample time and counts can leave the Mac,
  and only if both source sharing and activity sharing are enabled for a configured report destination.
  Model identifiers and raw responses are discarded. The local widget feed includes port, source ID,
  last valid counts and error category. Failed checks cannot refresh an old sample or share it as new.
  These counts never contribute to agent totals, token totals or billing.
- When reading a device report, clients keep up to eight valid source samples. They skip individual
  samples with unsupported fields for that provider, impossible counts, or a sample time later than
  the report. An unknown provider leaves the other sources visible.
- Each count has its own sharing switch. Existing JSON sources that previously shared generation
  counts do not start sharing the new fields. After a field edit, older releases receive the
  legacy switch as off. When a shared local source is active, the Mac checks for report changes
  every minute even in power-saving mode. iCloud delivery can take longer. Pausing a source or
  revoking an individual field triggers a new report on the next eligible check. Disabling all
  publishing stops writes and does not erase previously delivered files.

### Local reminders

Choose **Notify when count drops to zero** for an individual monitored source in Sources → Agents.
The default is Off. A local reminder does not require sharing any counts. The setting stays on that
Mac. Available choices depend on the source. Only the loaded-model count, active-request count or
active-generation count can trigger a reminder. A drop to zero says nothing about the outcome of a job.

The first valid observation establishes a baseline. A later positive-to-zero transition requires
two measurements no more than 45 seconds apart and no more than 45 seconds between observations.
On wake, the Mac cancels outstanding probes, clears cached readings and starts a new check
for each enabled source. The first post-wake reading establishes a new baseline, even after
a brief sleep. A failed check, a missing count, a pause or a changed rule breaks continuity. Identical events in
one polling round produce one notice. Quiet hours suppress notices without replaying them later.

Mac notifications use the existing Script Editor notification channel. The local reminder requests
no sound and does not open a window. Notification Center gets a fixed localized event description.
This applies to session and allowance notifications too. The notification command omits task titles,
project names, tool aliases, model names, account details and usage numbers. The separately enabled
in-app alert card can still display details. Delivery depends on macOS notification settings.

## Local activity records

The activity scanner reads numeric PID JSON records in the Claude sessions directory and JSON records in the configured hook directory. It skips key files, refuses symbolic links at the registry directory and record itself, and reads only regular files up to 256 KiB each. If a scan fails, the next shared status omits activity counts and session details.

## Required reason APIs in Apple mobile builds

The iPhone and iPad app and its widget use their own preferences for app settings
(`CA92.1`). File validation calls `lstat` and `fstat` to check type and size before
decoding reports and settings. This covers the app's own storage (`C617.1`) and
folders explicitly granted in Files (`3B52.1`). The displayed time of a Mac's
report comes from the report itself. File timestamps are not used to identify a
device. The Watch companion has a separate manifest. Its current overview receives
a limited snapshot from the paired phone.

The archive check compares each bundled manifest with its source and checks direct
imports for these file APIs and user defaults. Run `python3 -I scripts/test-archive-privacy.py`
from the repository root to test missing or conflicting declarations. These checks do
not inspect every API, indirect framework call or network recipient. Review changes
against Apple's [API categories](https://developer.apple.com/documentation/bundleresources/app-privacy-configuration/nsprivacyaccessedapitypes/nsprivacyaccessedapitype)
and [approved reasons](https://developer.apple.com/documentation/bundleresources/app-privacy-configuration/nsprivacyaccessedapitypes/nsprivacyaccessedapitypereasons)
and review the App Store privacy answers separately before distribution.
