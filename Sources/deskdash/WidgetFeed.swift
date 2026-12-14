import Foundation

/// The coding agents whose logs are read, by the name the history file and the config use.
enum TokenAgent: String, CaseIterable, Sendable {
    case claude, codex, gemini, muse

    /// As the tokens page names it.
    var label: String { rawValue.uppercased() }
}

// What the desktop widgets (Widget/) show: the running dashboard's numbers, written as one JSON file by
// `WidgetExporter` for the widget extension to read. This file is compiled into both, so it uses Foundation only.
// Nothing here is personal beyond what the dashboard itself shows, and it stays on this Mac.

struct WidgetFeed: Codable, Equatable, Sendable {
    static let version = 1
    /// Where it is written, under the real home folder (the widget's sandbox may read this folder and nothing else).
    static let folder = "/.local/state/deskdash/widgets"
    static let fileName = "feed.json"

    var version = WidgetFeed.version
    var written = Date()
    /// The language the widgets show (a table in Widget/Words: "en", "zh-Hant"...): config's `language`, else macOS's.
    /// Optional, so feeds from before it still decode; `chinese` stays beside it for widget builds from before it.
    var language: String? = nil
    var chinese = false
    var use24h = true
    var timeZone: String?
    /// The dashboard's pages that have something to show, in its order: what the rotating widget cycles through.
    var pages: [String] = []
    var weather: Weather?
    var indoor: Indoor?
    var system: System?
    var track: Track?
    var sessions: [Session] = []
    /// Local settings only. The last evidence per tool is not a new event when a feed is redrawn.
    var activityComplete: Bool?
    var activityEvidence: [String: Date]? = nil
    #if os(macOS)
    var toolReadings: [LocalTool.Reading]? = nil
    #endif
    /// For widget builds from before meters; newer ones draw `meters`.
    var limits: [Limits] = []
    /// Every meter the limits page shows (Meter.swift): Claude's and Codex's windows, then the files in meters/.
    /// Optional, so feeds from before it still decode; the widget falls back on `limits` without it.
    var meters: MeterList? = nil
    var tokens: Tokens?
    var usageChecked: Bool?

    /// Rewriting the feed must never renew an old usage scan.
    static let scanLifetime: TimeInterval = 600

    static func validScan(_ sampled: Date, written: Date, at now: Date, calendar: Calendar = .current) -> Bool {
        sampled <= written + 30 && sampled <= now + 30 && now.timeIntervalSince(sampled) <= scanLifetime
            && calendar.isDate(sampled, inSameDayAs: now) && calendar.isDate(written, inSameDayAs: now)
    }

    func currentTokens(at now: Date) -> Tokens? {
        guard let tokens, Self.validScan(tokens.scanned ?? written, written: written, at: now),
              tokens.today >= 0, tokens.today <= tokens.week, tokens.week <= tokens.month,
              tokens.month <= tokens.allTime else { return nil }
        var remaining = tokens.today
        for count in tokens.byAgent.values {
            guard (0...remaining).contains(count) else { return nil }
            remaining -= count
        }
        return tokens
    }
    var markets: [Market] = []
    var photo: Photo?
    /// A laptop's battery; nil on a Mac without one.
    var battery: Battery?
    /// The other Macs that share a folder with this one (RemoteStatus.swift), online first. Optional, so an older
    /// widget build still reads the feed, and a feed from before it still decodes.
    var remotes: [RemoteStatus]? = nil

    /// `language`, or for a feed from before it, what `chinese` said.
    var languageCode: String { language ?? (chinese ? "zh-Hant" : "en") }

    /// Sets both: `language`, and `chinese` for older widget builds, which know only English and Traditional Chinese.
    mutating func set(language code: String) {
        language = code
        chinese = code == "zh-Hant"
    }

    struct Battery: Codable, Equatable, Sendable {
        var level: Double  // 0...1
        var charging: Bool
        var onPower: Bool  // plugged in, charging or not
        var minutesLeft: Int?  // on battery, macOS's estimate
        var lowPower: Bool  // Low Power Mode is on
    }

    struct Weather: Codable, Equatable, Sendable {
        var place: String
        var temperature: Double
        var humidity: Double
        var code: Int
        var isDay: Bool
        var symbol: String
        var high: Double?
        var low: Double?
        var rainChance: Double?
    }

    struct Indoor: Codable, Equatable, Sendable {
        var temperature: Double?
        var humidity: Double?
        var pm25: Double?
        var co2: Double?
    }

    struct System: Codable, Equatable, Sendable {
        var cpu: Double?  // 0...1
        var cores: Int
        var load: Double
        var temperature: Double?  // °C
        var thermal: Int  // ProcessInfo.ThermalState: 0 nominal ... 3 critical
        var memoryUsed: Double  // bytes
        var memoryTotal: Double
        var pressure: Int  // 1 normal, 2 warning, 4 critical
        var swapUsed: Double
        var download: Double?  // bytes a second
        var upload: Double?
        var diskRead: Double?
        var diskWrite: Double?
        var volumes: [Volume]
        /// The last 10 minutes, one point every 10 s, oldest first.
        var cpuHistory: [Double?]
        var memoryHistory: [Double?]
        var temperatureHistory: [Double?]
        var top: [Process]
        /// The disks' reads and writes over the same 10 minutes, bytes a second (optional: added later).
        var gpu: Double? = nil  // 0...1
        var diskReadHistory: [Double?]? = nil
        var diskWriteHistory: [Double?]? = nil

        var memory: Double { memoryTotal > 0 ? memoryUsed / memoryTotal : 0 }

        struct Volume: Codable, Equatable, Sendable {
            var name: String
            var isInternal: Bool
            var total: Double
            var free: Double
            /// Other volumes on the same disk, sharing its space.
            var others: [String] = []

            init(name: String, isInternal: Bool, total: Double, free: Double, others: [String] = []) {
                (self.name, self.isInternal, self.total, self.free, self.others) = (name, isInternal, total, free, others)
            }

            // A field added later may be missing from a feed an older deskdash wrote: decode it as empty, rather than
            // losing the whole feed until deskdash is rebuilt too.
            init(from decoder: Decoder) throws {
                let c = try decoder.container(keyedBy: CodingKeys.self)
                name = try c.decode(String.self, forKey: .name)
                isInternal = try c.decode(Bool.self, forKey: .isInternal)
                total = try c.decode(Double.self, forKey: .total)
                free = try c.decode(Double.self, forKey: .free)
                others = try c.decodeIfPresent([String].self, forKey: .others) ?? []
            }
            var used: Double { total > 0 ? min(1, max(0, 1 - free / total)) : 0 }
        }

        struct Process: Codable, Equatable, Sendable {
            var name: String
            var cpu: Double
        }
    }

    struct Track: Codable, Equatable, Sendable {
        var player: String  // "Music" or "Spotify"
        var title: String
        var artist: String
        var album: String
        var duration: Double?
        var playing: Bool
        var position: Double  // seconds in, at `at`
        var at: Date
        var cover: String?  // a file beside feed.json

        /// When the track started, if it plays on from `position`: what a live progress bar counts from.
        var started: Date { at - position }
    }

    struct Session: Codable, Equatable, Sendable {
        var kind: String  // claude, codex, other
        var name: String
        var project: String
        var state: String

        static let states = ["waiting", "failed", "interrupted", "working", "done", "replyEnded", "cancelled", "unknown", "idle"]

        /// Compact summaries have room for three groups. Preserve every active
        /// session in the count, including states introduced by newer senders.
        static func summary(_ sessions: [Session]) -> [(String, Int)] {
            var counts = [String: Int]()
            for session in sessions where session.state != "idle" {
                let state = states.contains(session.state) ? session.state : "unknown"
                counts[state, default: 0] += 1
            }
            var rows: [(String, Int)] = []
            for state in states {
                if let count = counts[state] { rows.append((state, count)) }
            }
            if rows.count > 3 {
                let rest = rows.dropFirst(2).reduce(0) { $0 + $1.1 }
                return Array(rows.prefix(2)) + [("other", rest)]
            }
            return rows
        }

        static func comesFirst(_ a: Session, _ b: Session) -> Bool {
            func rank(_ state: String) -> Int { states.firstIndex(of: state) ?? states.count - 2 }
            let first = rank(a.state), second = rank(b.state)
            if first != second { return first < second }
            if a.since == b.since { return a.name < b.name }
            return a.state == "waiting" ? a.since < b.since : a.since > b.since
        }

        var since: Date
        var detail: String?
    }

    struct Limits: Codable, Equatable, Sendable {
        var kind: String
        var plan: String?
        var session: Window?
        var week: Window?
        var updated: Date

        struct Window: Codable, Equatable, Sendable {
            var used: Double  // percent
            var resetsAt: Date?
            var length: Double  // seconds
        }
    }

    struct Tokens: Codable, Equatable, Sendable {
        var today: Int
        /// Today's tokens by agent: claude, codex, gemini, muse.
        var byAgent: [String: Int]
        var week: Int  // the last 7 days, today included
        var month: Int  // the last 30
        var allTime: Int
        var streak: Int
        /// Each day's total, oldest first, ending today: 20 weeks, for the heatmap.
        var days: [Int]
        /// Today's weekday, 0 Sunday ... 6 Saturday, to lay the heatmap's columns out by week.
        var todayWeekday: Int
        /// The heatmap's top row (0 Sunday, 1 Monday).
        var weekStart: Int
        /// What they would cost at the prices in config (`tokens.prices`); nil without prices. Optional: added later.
        var cost: Cost? = nil
        var scanned: Date? = nil

        var measuredAgents: [(String, Int)] {
            TokenAgent.allCases.compactMap { agent in
                byAgent[agent.rawValue].flatMap { $0 > 0 ? (agent.rawValue, $0) : nil }
            }
        }

        struct Cost: Codable, Equatable, Sendable {
            var today: Double  // US dollars
            var month: Double  // this calendar month, today included
            /// The agents priced: the estimate leaves the others out.
            var agents: [String]
        }
    }

    struct Market: Codable, Equatable, Sendable {
        var symbol: String
        var price: Double
        var change: Double  // since 24 h ago, as a fraction
        var funding: Double?
        var spark: [Double]
        /// A stock's name and currency, for symbols a widget fetches itself (Widget/Extension/Quotes.swift).
        var name: String? = nil
        var currency: String? = nil
    }

    struct Photo: Codable, Equatable, Sendable {
        var file: String  // beside feed.json
        var taken: Date?
    }

    /// `DESKDASH_HOME`, made absolute; nil when not set (always, in the widgets).
    static var homeOverride: String? {
        guard let dir = ProcessInfo.processInfo.environment["DESKDASH_HOME"], !dir.isEmpty else { return nil }
        return (dir as NSString).expandingTildeInPath
    }

    /// The real home folder: inside the widget's sandbox NSHomeDirectory() is its container.
    /// `DESKDASH_HOME` puts it elsewhere, for trying deskdash Widgets.app on a scratch home (FirstRun.swift).
    static var home: String {
        if let dir = homeOverride { return dir }
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir { return String(cString: dir) }
        return NSHomeDirectory()
    }

    /// `DESKDASH_STATE` moves deskdash's state folder, this feed's included, for trying things on scratch folders; the
    /// widgets themselves always read the real one.
    static var directory: URL {
        if let dir = ProcessInfo.processInfo.environment["DESKDASH_STATE"], !dir.isEmpty {
            return URL(fileURLWithPath: (dir as NSString).expandingTildeInPath + "/widgets", isDirectory: true)
        }
        return URL(fileURLWithPath: home + folder, isDirectory: true)
    }

    static func coder() -> (JSONEncoder, JSONDecoder) {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .millisecondsSince1970
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .millisecondsSince1970
        return (encoder, decoder)
    }

    static func read() -> WidgetFeed? {
        guard let data = try? Data(contentsOf: directory.appendingPathComponent(fileName)),
              let feed = try? coder().1.decode(WidgetFeed.self, from: data), feed.version == version
        else { return nil }
        return feed
    }
}

/// Which pages the rotating widgets turn through, and in which order: set in deskdash Widgets.app's window (ticks, drag
/// to reorder, all or none) and read by every rotating widget. Kept beside the feed, the one folder the widgets read.
struct WidgetPages: Codable, Equatable, Sendable {
    static let all = ["clock", "music", "photos", "agents", "limits", "tokens", "system", "markets", "macs"]
    static let fileName = "pages.json"

    /// Every page, once each, in the order set.
    var order: [String] = WidgetPages.all
    /// The pages left out.
    var off: [String] = []
    /// Market symbols for the widgets whose own settings name none (Yahoo Finance's way: "2039.HK, AAPL").
    var symbols: String? = nil
    /// Whether the agents' pages list idle sessions where there is room.
    var showIdle: Bool? = nil
    /// Every rotating widget held on its page (the app's switch); each widget's own Edit can also hold just that one.
    var paused: Bool? = nil

    /// The pages to show, in order.
    var shown: [String] { order.filter { !off.contains($0) } }

    /// A page's name in the chosen language (Words.swift).
    static func name(_ page: String) -> String {
        switch page {
        case "clock": Words.t("Clock and weather")
        case "music": Words.t("Now playing")
        case "photos": Words.t("Photos")
        case "agents": Words.t("Agents")
        case "limits": Words.t("Plan limits")
        case "tokens": Words.t("Tokens")
        case "system": Words.t("System")
        case "markets": Words.t("Markets")
        case "macs": Words.t("Other Macs")
        default: page
        }
    }

    /// The file's, made whole: a page it does not know of yet goes at the end, one it lists twice or no longer has
    /// is dropped.
    static func read() -> WidgetPages {
        let url = WidgetFeed.directory.appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: url), var pages = try? JSONDecoder().decode(WidgetPages.self, from: data)
        else { return WidgetPages() }
        var seen = Set<String>()
        pages.order = pages.order.filter { all.contains($0) && seen.insert($0).inserted }
        pages.order += all.filter { !seen.contains($0) }
        pages.off = pages.off.filter(all.contains)
        return pages
    }

    func write() throws {
        let dir = WidgetFeed.directory
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: dir.appendingPathComponent(Self.fileName), options: .atomic)
    }
}

/// Where the widgets get prices for the symbols their settings name (Widget/Extension/Quotes.swift). Symbols are
/// written as Yahoo Finance writes them ("AAPL, 2039.HK, BTC-USD"); each goes to a source whose terms allow it:
/// - a crypto pair ("BTC-USD") to Hyperliquid's public API, which needs no key;
/// - a US stock ("AAPL", "BRK-B") to Finnhub, with the person's own free key (Finnhub's free plan is personal use,
///   US only: each person signs up and pastes theirs, so nobody's key or data is shared);
/// - anything else (Hong Kong, Taiwan, indexes) only to Yahoo Finance, and only when it is turned on: an unofficial
///   endpoint whose terms do not allow this use, so it is off unless the person chooses it, marked experimental.
/// With Yahoo on, it is also the fallback when an official source has no answer.
/// The settings app writes quotes.json (readable by its owner only, since it holds the key); the extension reads it.
struct QuoteSources: Codable, Equatable, Sendable {
    static let fileName = "quotes.json"

    var finnhubKey: String? = nil
    /// Yahoo Finance, experimental: off unless the person turns it on.
    var yahoo: Bool? = nil

    enum Source: String, Sendable { case hyperliquid, finnhub, yahoo }

    /// Which official source a symbol belongs to, and the name that source knows it by; nil for Yahoo's only.
    static func route(_ symbol: String) -> (source: Source, name: String)? {
        let s = symbol.trimmingCharacters(in: .whitespaces).uppercased()
        let parts = s.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        let letters = CharacterSet.uppercaseLetters
        let alphanumeric = CharacterSet.uppercaseLetters.union(.decimalDigits)
        func only(_ text: String, _ set: CharacterSet) -> Bool {
            !text.isEmpty && text.unicodeScalars.allSatisfy { set.contains($0) && $0.isASCII }
        }
        if parts.count == 2, ["USD", "USDT", "USDC"].contains(parts[1]), only(parts[0], alphanumeric), parts[0].count <= 12 {
            return (.hyperliquid, parts[0])
        }
        // US tickers: 1 to 5 letters, and a share class after a dash as Yahoo writes it (BRK-B), a dot as Finnhub does.
        if (parts.count == 1 || (parts.count == 2 && parts[1].count == 1 && only(parts[1], letters))),
           only(parts[0], letters), parts[0].count <= 5 {
            return (.finnhub, parts.joined(separator: "."))
        }
        return nil
    }

    var hasFinnhubKey: Bool { !(finnhubKey ?? "").trimmingCharacters(in: .whitespaces).isEmpty }
    var yahooOn: Bool { yahoo == true }

    /// The sources to ask for `symbol`, in order: its official one where it can be asked, then Yahoo if it is on.
    func sources(_ symbol: String) -> [Source] {
        var out: [Source] = []
        if let route = Self.route(symbol), route.source != .finnhub || hasFinnhubKey { out.append(route.source) }
        if yahooOn { out.append(.yahoo) }
        return out
    }

    /// Why `symbol` gets no price, where nothing can be asked for it; nil when something can.
    enum Missing: Equatable, Sendable { case finnhubKey, yahooOff }
    func missing(_ symbol: String) -> Missing? {
        guard sources(symbol).isEmpty else { return nil }
        return Self.route(symbol)?.source == .finnhub ? .finnhubKey : .yahooOff
    }

    static func read() -> QuoteSources {
        let url = WidgetFeed.directory.appendingPathComponent(fileName)
        guard let data = try? Data(contentsOf: url), let sources = try? JSONDecoder().decode(QuoteSources.self, from: data)
        else { return QuoteSources() }
        return sources
    }

    func write() throws {
        let dir = WidgetFeed.directory
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(Self.fileName)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

// Minute boundaries keep the macOS 14 clock and relative labels current between reloads.
// Preserve page turns at their own phase, including a manual turn partway through a minute.
enum WidgetSchedule {
    static let staleAfter: TimeInterval = 15 * 60

    static func stale(written: Date, at now: Date) -> Bool {
        let age = now.timeIntervalSince(written)
        return age < -120 || age > staleAfter
    }

    /// The five-minute reload request can be delayed. Keep a bounded fallback timeline,
    /// including expiry transitions even if the feeder goes to sleep right after this read.
    static func dates(from now: Date, turns: [Date] = [], feed: WidgetFeed? = nil,
                      legacyClock: Bool = false) -> [Date] {
        let minute = floor(now.timeIntervalSince1970 / 60)
        let ticks = (1...(legacyClock ? 65 : 5)).map { Date(timeIntervalSince1970: (minute + Double($0)) * 60) }
        var dates = Set([now] + ticks + turns.filter { $0 > now })
        guard let feed else { return dates.sorted() }
        func after(_ instant: Date) {
            guard instant >= now, instant < now + 3600 else { return }
            dates.insert(Date(timeIntervalSince1970: floor(instant.timeIntervalSince1970) + 1))
        }
        after(feed.written + staleAfter)
        if let tokens = feed.tokens { after((tokens.scanned ?? feed.written) + WidgetFeed.scanLifetime) }
        if feed.tokens != nil || feed.remotes?.contains(where: { $0.tokens != nil }) == true,
           let midnight = Calendar.current.dateInterval(of: .day, for: now)?.end, midnight <= now + 3600 {
            dates.insert(midnight)
        }
        if feed.written > now + 120 { after(feed.written - 120) }
        for mac in feed.remotes ?? [] where mac.plausible(at: now) {
            if let scanned = mac.tokens?.scanned { after(scanned + WidgetFeed.scanLifetime) }
            after(mac.written + mac.offlineAfter)
            after(mac.written + mac.offlineAfter + 600)
            if dates.count > ticks.count + turns.count + 28 {
                return Self.dates(from: now, turns: turns, legacyClock: true)
            }
        }
        for offset in [10, 15, 20, 30, 45, 60] {
            dates.insert(Date(timeIntervalSince1970: (minute + Double(offset)) * 60))
        }
        return dates.sorted()
    }
}
