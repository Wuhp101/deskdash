import AppKit
import IOKit.ps

/// `deskdash widgets`: deskdash for a Mac without the dock screen, such as a laptop, run only to feed the desktop
/// widgets. It gathers what the dashboard would show and hands it to `WidgetExporter`, and does nothing else: no
/// window, no menu bar icon, no sounds, cards or notifications, and nothing that touches a display (it never holds
/// the displays awake, dims, or moves the main display). The Mac's own settings decide all of that. Every page's
/// data is gathered whatever `pages.order` says, since each widget picks its own.
///
/// It is a laptop's guest, so it works as little as it can:
///  - Nobody looking (the displays asleep, the screen locked, the Mac going to sleep): it stops, and catches the
///    widgets up the moment someone is back.
///  - On battery: the load every 10 s instead of 2, the feed every 30 s, the widgets redrawn every 5 minutes (a
///    minute for a session that needs you).
///  - Low Power Mode: as on battery, and the live market prices are dropped until it is off.
/// The battery's level, charging, and time left go to the widgets as well.
/// With `share.folder` set it also publishes this Mac's status for the other Macs (Share.swift), every 5 minutes on
/// battery or while nobody looks, and reads theirs for the Macs page.
@MainActor
final class WidgetFeeder {
    private let store: ConfigStore
    private let dash: Dashboard
    private let markets: MarketsService
    private let weather: WeatherService
    private let agents: AgentsService
    private let stats: SystemStatsService
    private let music: NowPlayingService
    private let tokens: TokensService
    private let limits: LimitsService
    private let photos: PhotosService
    private let exporter: WidgetExporter
    private let share: SharePublisher
    private let remotes: ShareReader

    private var displaysAsleep = false
    private var locked = false
    private var battery: WidgetFeed.Battery?
    private var thrifty = false  // on battery or in Low Power Mode
    private var lowPower = false

    private var away: Bool { displaysAsleep || locked }

    init(options: Options) {
        store = ConfigStore(path: WidgetHome.configPath(options.configPath))
        let loaded = store.loadForDisplay()
        dash = Dashboard(config: loaded.config)
        if let error = loaded.error { log(error) }
        markets = MarketsService(dash: dash)
        weather = WeatherService(dash: dash)
        agents = AgentsService(dash: dash)
        stats = SystemStatsService(dash: dash)
        music = NowPlayingService(dash: dash)
        tokens = TokensService(dash: dash)
        limits = LimitsService(dash: dash)
        photos = PhotosService(dash: dash)
        exporter = WidgetExporter(dash: dash)
        share = SharePublisher(dash: dash)
        remotes = ShareReader(dash: dash)
        remotes.changed = { [exporter] in exporter.remotes = $0 }
    }

    func start() {
        log("deskdash widgets started as \(Bundle.main.bundleIdentifier ?? "a bare binary") (config: \(store.path)): "
            + "feeding the desktop widgets only")
        readPower()
        apply()
        agents.start()
        music.start()
        watchPresence()
        Task { await run() }
    }

    private func apply() {
        let cfg = dash.config
        L10n.apply(cfg.language)
        Words.use(cfg.language)  // the widgets' words, and the built-in meters' labels in the feed
        markets.apply(symbols: lowPower ? [] : cfg.markets.symbols)
        weather.apply(cfg.weather)
        stats.apply(cfg.stats)
        tokens.apply(cfg.tokens, enabled: true)
        limits.apply(cfg.limits, enabled: true)
        photos.apply(cfg.photos, enabled: true)
    }

    private func run() async {
        var n = 0
        while !Task.isCancelled {
            let fraction = Date().timeIntervalSince1970.truncatingRemainder(dividingBy: 1)
            try? await Task.sleep(for: .seconds(1 - fraction + 0.01))
            n += 1
            if n % 30 == 0 { readPower() }
            if n % 2 == 0, store.changed { reload() }
            // The first token scan reads every log; once it is surely done, hand back what it freed.
            if n == 180 || n == 600 { malloc_zone_pressure_relief(nil, 0) }
            share.slow = thrifty || away
            guard !away else {
                share.relayTick()
                // Nobody here, but someone may be watching from another Mac (share.folder): its status, every 5 minutes.
                if share.due() {
                    tokens.tick()
                    limits.tick()
                    stats.sample()
                    share.publish(scanningSince: tokens.activeScan)
                }
                continue
            }
            dash.now = Date()
            markets.flush()
            music.flush()
            if n % (thrifty ? 10 : 2) == 0 { stats.sample() }
            tokens.tick()
            limits.tick()
            // A new picture every `photos.widgetMinutes`, as if its page had come and gone.
            if n % max(30, Int(dash.config.photos.widgetMinutes * 60)) == 0 { photos.shown() }
            photos.tick()
            remotes.tick()
            exporter.tick()
            share.tick(scanningSince: tokens.activeScan)
        }
    }

    private func reload() {
        let loaded = store.loadForDisplay(previous: dash.config)
        if let error = loaded.error { log(error) }
        let config = loaded.config
        guard config != dash.config else { return }
        let previous = dash.config
        dash.config = config
        if previous.agents != config.agents { agents.reconfigure(from: previous.agents) }
        share.configurationChanged(from: previous)
        apply()
        log("config reloaded")
    }

    // MARK: presence

    private func watchPresence() {
        let workspace = NSWorkspace.shared.notificationCenter
        for (name, asleep) in [(NSWorkspace.screensDidSleepNotification, true), (NSWorkspace.willSleepNotification, true),
                               (NSWorkspace.screensDidWakeNotification, false), (NSWorkspace.didWakeNotification, false)] {
            workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    if name == NSWorkspace.didWakeNotification {
                        self?.agents.scan(alerts: false)
                        self?.agents.resumeTools()
                        self?.tokens.resume()
                        self?.share.resume()
                    }
                    self?.set(displaysAsleep: asleep)
                }
            }
        }
        let distributed = DistributedNotificationCenter.default()
        for (name, isLocked) in [("com.apple.screenIsLocked", true), ("com.apple.screenIsUnlocked", false)] {
            distributed.addObserver(forName: Notification.Name(name), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.set(locked: isLocked) }
            }
        }
        NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) {
            [weak self] _ in MainActor.assumeIsolated { self?.readPower() }
        }
    }

    private func set(displaysAsleep: Bool? = nil, locked: Bool? = nil) {
        let wasAway = away
        if let displaysAsleep { self.displaysAsleep = displaysAsleep }
        if let locked { self.locked = locked }
        guard away != wasAway else { return }
        if away {
            log("nobody looking: pausing")
        } else {
            log("back: catching the widgets up")
            share.resume()
            dash.now = Date()
            stats.sample()
            exporter.flush()
            // The other Macs were not read while nobody looked: read them now, and redraw again with what they say.
            remotes.refresh { [exporter] in exporter.flush() }
        }
    }

    // MARK: power

    private func readPower() {
        let low = ProcessInfo.processInfo.isLowPowerModeEnabled
        let found = Self.battery(lowPower: low)
        battery = found
        exporter.battery = found
        share.battery = found
        let saving = low || found.map { !$0.onPower } ?? false
        if saving != thrifty {
            thrifty = saving
            exporter.writeEvery = saving ? 30 : 10
            exporter.reloadEvery = saving ? 300 : 60
            exporter.urgentEvery = saving ? 60 : 10
            log(saving ? "on battery or Low Power Mode: feeding less often" : "on power: feeding as usual")
        }
        if low != lowPower {
            lowPower = low
            markets.apply(symbols: low ? [] : dash.config.markets.symbols)
            log(low ? "Low Power Mode: market prices paused" : "Low Power Mode off: market prices back")
        }
    }

    /// The internal battery as macOS's power sources report it; nil on a Mac without one.
    static func battery(lowPower: Bool) -> WidgetFeed.Battery? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in list {
            guard let d = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  d[kIOPSTypeKey] as? String == kIOPSInternalBatteryType,
                  let current = d[kIOPSCurrentCapacityKey] as? Int, let max = d[kIOPSMaxCapacityKey] as? Int, max > 0
            else { continue }
            let onPower = d[kIOPSPowerSourceStateKey] as? String == kIOPSACPowerValue
            let minutes = (d[kIOPSTimeToEmptyKey] as? Int).flatMap { $0 > 0 && !onPower ? $0 : nil }
            return .init(level: Double(current) / Double(max), charging: d[kIOPSIsChargingKey] as? Bool ?? false,
                         onPower: onPower, minutesLeft: minutes, lowPower: lowPower)
        }
        return nil
    }
}
