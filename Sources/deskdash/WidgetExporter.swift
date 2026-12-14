import AppKit

/// Feeds the desktop widgets: while `deskdash Widgets.app` is installed (scripts/build-widget.sh), writes what the
/// dashboard knows to ~/.local/state/deskdash/widgets/feed.json every `writeEvery` seconds when it has changed, with
/// the cover and the photo beside it, and asks the widgets to redraw: soon (`urgentEvery`) when something you act on
/// changes (a session, the track, the limits), otherwise at most every `reloadEvery`. `WidgetFeeder` slows these on
/// battery. With the widgets app absent it does nothing.
@MainActor
final class WidgetExporter {
    private let dash: Dashboard
    private var n = 0
    private var installed = false
    private var last: WidgetFeed?
    private var reloadedAt = Date.distantPast
    private var reloadPending = false
    private var urgentPending = false
    private var coverFor: String?
    private var photoFor: String?
    var writeEvery = 10
    var reloadEvery: TimeInterval = 60
    var urgentEvery: TimeInterval = 10
    /// The laptop's battery, from WidgetFeeder.
    var battery: WidgetFeed.Battery?
    /// The meter files (docs/meters.md), read with each write.
    private let meterFiles = MeterFiles()
    /// The other Macs in `share.folder` (ShareReader), from WidgetFeeder.
    var remotes: [RemoteStatus] = []

    static let app = WidgetHome.hostApp

    init(dash: Dashboard) {
        self.dash = dash
    }

    /// Called once a second.
    func tick() {
        defer { n += 1 }
        if n % 60 == 0 {
            let now = FileManager.default.isExecutableFile(atPath: Self.app.path)
            if now != installed {
                installed = now
                dash.feedingWidgets = now
                log(now ? "desktop widgets installed: feeding them" : "desktop widgets not installed")
            }
        }
        guard installed else { return }
        if n % max(1, writeEvery) == 0 { write() }
        // An urgent change that came too soon after the last redraw waits for `urgentEvery`, not for `reloadEvery`.
        if reloadPending, Date().timeIntervalSince(reloadedAt) >= (urgentPending ? urgentEvery : reloadEvery) { reload() }
    }

    /// Writes now and redraws at once: after the Mac wakes, when the widgets have missed everything.
    func flush() {
        guard installed else { return }
        write()
        if reloadPending { reload() }
    }

    private func write() {
        var feed = build()
        let dir = WidgetFeed.directory
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        feed.track?.cover = cover(dir)
        feed.photo = photo(dir)
        var compare = feed
        compare.written = last?.written ?? feed.written
        guard compare != last else { return }
        let urgent = last.map { $0.activityComplete != feed.activityComplete || $0.sessions != feed.sessions || $0.track?.title != feed.track?.title
            || $0.track?.playing != feed.track?.playing || $0.limits != feed.limits || $0.meters != feed.meters
            || Self.presence($0) != Self.presence(feed) } ?? true
        guard let data = try? WidgetFeed.coder().0.encode(feed),
              (try? data.write(to: dir.appendingPathComponent(WidgetFeed.fileName), options: .atomic)) != nil
        else { return log("widgets: could not write \(dir.path)") }
        last = feed
        reloadPending = true
        if urgent { urgentPending = true }
        if urgent, Date().timeIntervalSince(reloadedAt) >= urgentEvery { reload() }
    }

    /// Which other Macs there are, which of them are offline, and which have an agent waiting for you: a change here
    /// is worth a prompt redraw (the clock page shows another Mac's waiting agent), their numbers alone are not.
    nonisolated static func presence(_ feed: WidgetFeed) -> [String] {
        (feed.remotes ?? []).map { "\($0.id) \($0.offline(at: feed.written)) \(($0.reportedActivity?.waiting ?? 0) > 0)" }
    }

    private func reload() {
        reloadPending = false
        urgentPending = false
        reloadedAt = Date()
        // A feed in a scratch state folder (DESKDASH_STATE) is not the one the installed widgets read.
        guard ProcessInfo.processInfo.environment["DESKDASH_STATE"] == nil else { return }
        let process = Process()
        process.executableURL = Self.app
        process.arguments = ["reload"]
        try? process.run()
    }

    // MARK: the feed

    private func build() -> WidgetFeed {
        let cfg = dash.config
        var feed = WidgetFeed()
        feed.battery = battery
        feed.set(language: Words.language)
        feed.use24h = cfg.clock.use24h
        feed.timeZone = cfg.clock.timeZone.isEmpty ? nil : cfg.clock.timeZone
        feed.pages = dash.pages.map(\.name).reduce(into: []) { if !$0.contains($1) { $0.append($1) } }
        if let w = dash.weather {
            feed.weather = .init(place: cfg.weather.place, temperature: w.temperature, humidity: w.humidity, code: w.code,
                                 isDay: w.isDay, symbol: w.symbol, high: w.high, low: w.low, rainChance: w.rainChance)
        }
        if dash.hasIndoor, let i = dash.indoor {
            feed.indoor = .init(temperature: i.temperature, humidity: i.humidity, pm25: i.pm25, co2: i.co2)
        }
        feed.system = Self.system(dash)
        if let t = dash.track {
            feed.track = .init(player: t.player.name, title: t.title, artist: t.artist, album: t.album, duration: t.duration,
                               playing: t.playing, position: t.position, at: t.at, cover: nil)
        }
        feed.toolReadings = dash.toolReadings.isEmpty ? nil : dash.toolReadings
        feed.activityComplete = dash.activityComplete
        feed.activityEvidence = Dictionary(dash.sessions.map { ($0.kind.rawValue, $0.evidenceTime) },
                                           uniquingKeysWith: max)
        feed.sessions = dash.sessions.map {
            .init(kind: $0.kind.rawValue, name: $0.name, project: $0.project, state: "\($0.state)", since: $0.since,
                  detail: $0.detail)
        }
        func window(_ w: UsageWindow?) -> WidgetFeed.Limits.Window? {
            w.map { .init(used: $0.used, resetsAt: $0.resetsAt, length: $0.length) }
        }
        feed.limits = dash.limits.map {
            .init(kind: $0.kind.rawValue, plan: $0.plan, session: window($0.session), week: window($0.week), updated: $0.updated)
        }
        // Claude's and Codex's windows first, then the files' meters; a file cannot take a built-in meter's id.
        let builtIn = dash.limits.flatMap { $0.meters(cfg.limits) }
        let remotes = RemoteFolder.shown(self.remotes, at: Date())
        feed.meters = MeterList(RemoteStatus.merge(builtIn + meterFiles.read(after: Set(builtIn.map(\.id))), remotes))
        if !remotes.isEmpty {
            feed.remotes = remotes
            feed.pages.append("macs")  // the Macs page, while there is another Mac to show
        }
        feed.usageChecked = dash.tokens != nil
        if let history = dash.tokens, history.verified(at: feed.written), !history.days.isEmpty {
            let today = LocalDay.of(feed.written)
            let todays = history.on(today)
            let agents = todays.agents.filter { TokenAgent(rawValue: $0.key) != nil }
            let prices = cfg.tokens.prices.filter { TokenAgent(rawValue: $0.key) != nil }
            feed.tokens = .init(
                today: todays.total, byAgent: agents.mapValues(\.total),
                week: history.sum(today - 6...today).total, month: history.sum(today - 29...today).total,
                allTime: history.allTime, streak: history.streak(through: today),
                days: (today - 139...today).map { history.on($0).total }, todayWeekday: LocalDay.weekday(today),
                weekStart: (dash.weekStart ?? Calendar.current.firstWeekday) - 1,
                cost: todays.total > 0 ? TokenCost.estimate(history, today: today, prices: prices) : nil,
                scanned: history.scanned)
        }
        feed.markets = cfg.markets.symbols.compactMap { symbol in
            guard let q = dash.quotes[symbol] else { return nil }
            return .init(symbol: symbol, price: q.price, change: q.change, funding: q.funding, spark: dash.sparks[symbol] ?? [])
        }
        return feed
    }

    /// The system page's numbers, for the feed and for the status other Macs read (Share.swift).
    static func system(_ dash: Dashboard) -> WidgetFeed.System? {
        guard let s = dash.stats else { return nil }
        // 300 samples 2 s apart; every fifth is one every 10 s.
        func thin(_ series: [Double?]) -> [Double?] { stride(from: series.count % 5, to: series.count, by: 5).map { series[$0] } }
        return .init(
            cpu: s.cpu, cores: ProcessInfo.processInfo.activeProcessorCount, load: s.load, temperature: s.temperature,
            thermal: s.thermal.rawValue, memoryUsed: s.memoryUsed, memoryTotal: s.memoryTotal,
            pressure: Int(s.pressure.rawValue), swapUsed: s.swapUsed, download: s.download, upload: s.upload,
            diskRead: s.diskRead, diskWrite: s.diskWrite,
            volumes: Self.byDisk(s.volumes),
            cpuHistory: thin(dash.history.cpu), memoryHistory: thin(dash.history.memory),
            temperatureHistory: thin(dash.history.temperature),
            top: dash.topProcesses.map { .init(name: $0.name, cpu: $0.cpu) },
            gpu: s.gpu, diskReadHistory: thin(dash.history.diskRead), diskWriteHistory: thin(dash.history.diskWrite))
    }

    /// The volumes, one per disk: the volumes of one APFS container (Macintosh HD and another volume on the same SSD)
    /// share its space, so listing each would show the same free space twice. Named after the first, with the rest.
    static func byDisk(_ volumes: [VolumeUsage]) -> [WidgetFeed.System.Volume] {
        var order: [String] = []
        var groups: [String: [VolumeUsage]] = [:]
        for v in volumes {
            var fs = statfs()
            let device = statfs(v.path, &fs) == 0
                ? withUnsafePointer(to: &fs.f_mntfromname) { $0.withMemoryRebound(to: CChar.self, capacity: Int(MNAMELEN)) {
                    String(cString: $0) } }
                : v.path
            // /dev/disk3s1s1 and /dev/disk3s7 are both in the container disk3.
            let disk = device.range(of: #"disk\d+"#, options: .regularExpression).map { String(device[$0]) } ?? device
            if groups[disk] == nil { order.append(disk) }
            groups[disk, default: []].append(v)
        }
        return order.compactMap { groups[$0] }.map { group in
            let first = group[0]
            return .init(name: first.name, isInternal: first.isInternal, total: first.total, free: first.free,
                         others: group.dropFirst().map(\.name))
        }
    }

    /// The track's cover as cover.jpg, written once per track.
    private func cover(_ dir: URL) -> String? {
        guard let track = dash.track, let art = track.artwork else { return nil }
        let file = "cover.jpg"
        if coverFor != track.coverKey,
           let cg = art.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            Self.writeJPEG(cg, to: dir.appendingPathComponent(file), maxSide: 400)
            coverFor = track.coverKey
        }
        return file
    }

    /// The photos page's picture as photo.jpg, written once per picture.
    private func photo(_ dir: URL) -> WidgetFeed.Photo? {
        guard let photo = dash.photo else { return nil }
        let file = "photo.jpg"
        if photoFor != photo.id {
            Self.writeJPEG(photo.image, to: dir.appendingPathComponent(file), maxSide: 900)
            photoFor = photo.id
        }
        return .init(file: file, taken: photo.taken)
    }

    /// Scaled down: a widget holds only a few megabytes of pictures.
    private static func writeJPEG(_ image: CGImage, to url: URL, maxSide: CGFloat) {
        let scale = min(1, maxSide / CGFloat(max(image.width, image.height)))
        let w = Int(CGFloat(image.width) * scale), h = Int(CGFloat(image.height) * scale)
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let scaled = ctx.makeImage(),
              let data = NSBitmapImageRep(cgImage: scaled).representation(using: .jpeg, properties: [.compressionFactor: 0.85])
        else { return }
        try? data.write(to: url, options: .atomic)
    }
}
