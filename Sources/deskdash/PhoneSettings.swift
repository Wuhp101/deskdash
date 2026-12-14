import Foundation
import CryptoKit

// What the iPhone app shows (docs/iphone.md), kept beside the Macs' status files in the shared folder, as
// settings/phone.json, so deskdash Widgets on a Mac (Other Macs › iPhone) and the iPhone change the same settings. The
// newer change wins per field. Older writers provide only a single time for all fields. A folder, not a .json at the
// folder's top, because RemoteFolder takes every one of those for a Mac's status. Compiled into the
// package, the Mac's widgets app and the iPhone app.

struct PhoneSettings: Codable, Equatable, Sendable {
    static let folder = "settings"
    static let fileName = "phone.json"
    /// What the iPhone last read, for the Mac to show (`PhoneSeen`).
    static let seenName = "phone-seen.json"
    /// The display's pages: every Mac together, the sessions, the plan limits, the tokens, each Mac on its own.
    static let allPages = ["overview", "agents", "limits", "tokens", "macs"]

    /// When a person last changed these, and where ("iPhone", or the Mac's name).
    var changed: Date = .distantPast
    var changedBy = ""
    /// Every page, once each, in the order set; and the pages left out.
    var order: [String] = PhoneSettings.allPages
    var off: [String] = []
    /// How long a page shows before the next, while they turn by themselves.
    var seconds: Double = 15
    var turns = true
    var keepAwake = true
    /// A short sound with an alert.
    var sound = false
    /// The Macs left off the iPhone, by id (RemoteStatus.id).
    var hidden: [String] = []
    /// A table in Widget/Words ("zh-Hant"); "" follows the iPhone's languages.
    var language = ""
    /// "HH:MM-HH:MM": the hours the display dims, red, as StandBy does at night; "" never.
    var night = ""
    var boardEnabled = false
    var cardOptions: [String: Bool] = [:]
    var boardLimits: [String: Int] = [:]
    var waitingAlerts = true
    var planAlerts = true
    var boardSource = ""
    var boardCards = ReportCard.standard
    // Preserve the winning editor's order separately when a merge changes
    // membership. Replaying a third replica must not promote appended cards
    // into that editor's order or forget a temporarily hidden position.
    private var boardOrder: [ReportCard]?
    private var orderEvidence: [ReportCard] {
        get { boardOrder ?? boardCards }
        set { boardOrder = newValue }
    }
    var portraitColumns = 2
    var landscapeColumns = 3

    // Keep the legacy ISO date for older readers. The logical clock also orders edits in the
    // same second. Concurrent edits to one field converge using a random, non-device identifier.
    private struct Revision: Codable, Equatable, Sendable, Comparable {
        var time: Double
        var nonce: String
        static func < (a: Self, b: Self) -> Bool {
            a.time == b.time ? a.nonce < b.nonce : a.time < b.time
        }
    }
    private var revisions: [String: Revision]?

    private var orderRevision: Revision {
        revisions?["boardCards"] ?? Revision(time: Date.distantPast.timeIntervalSince1970, nonce: "")
    }
    private var fallback: Revision { Revision(time: changed.timeIntervalSince1970, nonce: "") }
    private var latest: Revision { revisions?.values.max() ?? fallback }

    func editing(by author: String, at now: Date = Date(), _ edit: (inout Self) -> Void) -> Self {
        var result = self
        edit(&result)
        guard result != self else { return self }
        let stamp = Revision(time: max(now.timeIntervalSince1970, latest.time + 0.001),
                             nonce: UUID().uuidString)
        result.combine(with: self, edit: stamp)
        result.changed = Date(timeIntervalSince1970: floor(stamp.time))
        result.changedBy = author
        return result
    }

    init() {}

    /// The pages to show, in order: every known page once, a page the order lacks (a newer app's) at its end.
    var shown: [String] {
        let known = order.filter(Self.allPages.contains)
        var seen = Set<String>()
        return (known + Self.allPages).filter { seen.insert($0).inserted && !off.contains($0) }
    }

    /// Every page in the order set, the ones left out among them.
    var ordered: [String] {
        var seen = Set<String>()
        return (order.filter(Self.allPages.contains) + Self.allPages).filter { seen.insert($0).inserted }
    }

    /// A page's name in the chosen language.
    static func name(_ page: String) -> String {
        switch page {
        case "overview": Words.t("Every Mac")
        case "agents": Words.t("Agents")
        case "limits": Words.t("Plan limits")
        case "tokens": Words.t("Tokens")
        case "macs": Words.t("Each Mac")
        default: page
        }
    }

    /// Whether `date` falls in the night hours (`night`), which may run past midnight.
    func isNight(at date: Date, calendar: Calendar = .current) -> Bool {
        guard let (from, to) = Self.window(night) else { return false }
        let c = calendar.dateComponents([.hour, .minute], from: date)
        let now = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        return from <= to ? (now >= from && now < to) : (now >= from || now < to)
    }

    /// "22:30-07:00" as minutes since midnight, or nil when it is not that shape or empty.
    static func window(_ text: String) -> (Int, Int)? {
        let ends = text.split(separator: "-").map { $0.trimmingCharacters(in: .whitespaces) }
        guard ends.count == 2, let from = minutes(ends[0]), let to = minutes(ends[1]), from != to else { return nil }
        return (from, to)
    }

    private static func minutes(_ text: String) -> Int? {
        let parts = text.split(separator: ":")
        guard parts.count == 2, let h = Int(parts[0]), let m = Int(parts[1]), (0..<24).contains(h), (0..<60).contains(m)
        else { return nil }
        return h * 60 + m
    }

    // MARK: the file

    static func url(in folder: URL) -> URL {
        folder.appendingPathComponent(Self.folder, isDirectory: true).appendingPathComponent(fileName)
    }

    /// The settings in `folder`, or nil when there are none yet or they cannot be read.
    static func read(from folder: URL) -> PhoneSettings? {
        guard let data = try? RemoteFolder.contents(url(in: folder), wait: 5) else { return nil }
        return try? coder().1.decode(PhoneSettings.self, from: data)
    }

    /// Run on a background queue. Read again under the write coordination so an earlier queued
    /// edit cannot replace a later one. Preserve malformed or unavailable files for recovery.
    @discardableResult
    func write(to folder: URL, status: RemoteFolder.DownloadStatus = { _, values in
        values?.ubiquitousItemDownloadingStatus
    }) throws -> Self {
        let url = Self.url(in: folder)
        let fm = FileManager.default
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try RemoteFolder.validateFile(url)
        var coordination: NSError?
        var outcome: Result<Self, Error>?
        NSFileCoordinator(filePresenter: nil).coordinate(writingItemAt: url, options: [], error: &coordination) { at in
            outcome = Result {
                // A readable local copy may still predate a remote edit. Check inside
                // coordination, even if the caller already waited for iCloud.
                var probe = at
                probe.removeAllCachedResourceValues()
                let placeholder = at.deletingLastPathComponent().appendingPathComponent("." + at.lastPathComponent + ".icloud")
                if fm.fileExists(atPath: placeholder.path) {
                    try? fm.startDownloadingUbiquitousItem(at: at)
                    throw CocoaError(.fileReadUnknown)
                }
                if fm.fileExists(atPath: at.path) {
                    let values = try probe.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
                    if let state = status(probe, values), state != .current {
                        try? fm.startDownloadingUbiquitousItem(at: at)
                        throw CocoaError(.fileReadUnknown)
                    }
                }
                let (encoder, decoder) = Self.coder()
                let current: Self?
                do {
                    let data = try RemoteFolder.boundedData(at)
                    current = try decoder.decode(Self.self, from: data)
                } catch CocoaError.fileReadNoSuchFile {
                    current = nil
                }
                let merged = Self.newer(self, current) ?? self
                if current != merged {
                    try RemoteFolder.checkedPayload(encoder.encode(merged)).write(to: at, options: .atomic)
                }
                return merged
            }
        }
        if let coordination { throw coordination }
        guard let outcome else { throw CocoaError(.fileWriteUnknown) }
        return try outcome.get()
    }

    static func newer(_ a: PhoneSettings?, _ b: PhoneSettings?) -> PhoneSettings? {
        guard let a else { return b }
        guard let b else { return a }
        if a == b { return a }
        if a.revisions == nil && b.revisions == nil { return b.changed > a.changed ? b : a }
        var result = a.latest < b.latest ? b : a
        let other = a.latest < b.latest ? a : b
        result.combine(with: other, edit: nil)
        return result
    }

    /// Walk the same typed field list both when stamping a local edit and when merging replicas.
    private mutating func combine(with other: Self, edit: Revision?) {
        let original = self
        var result = self
        var stamps = [String: Revision]()
        func merge<T: Codable & Equatable>(_ key: String, _ path: WritableKeyPath<Self, T>, legacy: Bool = true) {
            // A client with no board editor cannot have explicitly reset a board.
            let absent = Revision(time: Date.distantPast.timeIntervalSince1970, nonce: "")
            let left = original.revisions?[key] ?? (legacy ? original.fallback : absent)
            let right = other.revisions?[key] ?? (legacy ? other.fallback : absent)
            let a = original[keyPath: path], b = other[keyPath: path]
            if let edit {
                stamps[key] = a != b ? edit : right
                return
            }
            stamps[key] = max(left, right)
            if left < right {
                result[keyPath: path] = b
            } else if left == right && a != b {
                let encoder = Self.coder().0
                let x = (try? encoder.encode(a)) ?? Data()
                let y = (try? encoder.encode(b)) ?? Data()
                if x.lexicographicallyPrecedes(y) { result[keyPath: path] = b }
            }
        }
        merge("order", \.order)
        merge("off", \.off)
        merge("seconds", \.seconds)
        merge("turns", \.turns)
        merge("keepAwake", \.keepAwake)
        merge("sound", \.sound)
        // Older readers still use the aggregate clock. An older writer replacing the
        // list establishes a baseline for every ID, including those it made visible.
        merge("hidden", \.hidden)
        let leftBase = original.revisions?["visibilityBase"] ?? original.revisions?["hidden"] ?? original.fallback
        let rightBase = other.revisions?["visibilityBase"] ?? other.revisions?["hidden"] ?? other.fallback
        let baseline = edit == nil ? max(leftBase, rightBase) : rightBase
        stamps["visibilityBase"] = baseline
        let leftHidden = Set(original.hidden), rightHidden = Set(other.hidden)
        // Keep a revision for a restored Mac without retaining its raw ID in the
        // revision map. Delayed copies must not undo an explicit restoration.
        func visibilityKey(_ id: String) -> String {
            "visibility." + Data(SHA256.hash(data: Data(id.utf8))).base64EncodedString()
        }
        for replica in [original, other] {
            for (key, stamp) in replica.revisions ?? [:] where key.hasPrefix("visibility.") && stamp > baseline {
                stamps[key] = max(stamps[key] ?? baseline, stamp)
            }
        }
        if let edit {
            for id in leftHidden.symmetricDifference(rightHidden) { stamps[visibilityKey(id)] = edit }
            result.hidden = leftHidden.sorted()
        } else {
            result.hidden = leftHidden.union(rightHidden).filter { id in
                let key = visibilityKey(id)
                let left = max(original.revisions?[key] ?? leftBase, leftBase)
                let right = max(other.revisions?[key] ?? rightBase, rightBase)
                if left == right { return true } // conflicting evidence at the same instant: hide
                return left > right ? leftHidden.contains(id) : rightHidden.contains(id)
            }.sorted()
        }
        merge("language", \.language)
        merge("night", \.night)
        merge("waitingAlerts", \.waitingAlerts, legacy: false)
        merge("planAlerts", \.planAlerts, legacy: false)
        for card in ReportCard.allCases where !card.thresholds.isEmpty {
            merge("limit." + card.rawValue, \.[limit: card], legacy: false)
        }
        for card in ReportCard.allCases {
            merge("wide." + card.rawValue, \.[fullWidth: card], legacy: false)
            merge("conditional." + card.rawValue, \.[conditional: card], legacy: false)
        }
        merge("boardEnabled", \.boardEnabled, legacy: false)
        merge("boardSource", \.boardSource, legacy: false)
        if let edit {
            let changed = original.boardCards != other.boardCards
            stamps["boardCards"] = changed ? edit : other.orderRevision
            if changed { result.boardOrder = nil }
        } else {
            merge("boardCards", \.orderEvidence, legacy: false)
        }
        let order = result.orderEvidence
        var included = Set<ReportCard>()
        for card in ReportCard.allCases {
            let key = "included." + card.rawValue
            let a = original.boardCards.contains(card), b = other.boardCards.contains(card)
            // Earlier board writers had a single revision for the entire list.
            let left = original.revisions?[key] ?? original.orderRevision
            let right = other.revisions?[key] ?? other.orderRevision
            if let edit {
                stamps[key] = a == b ? right : edit
            } else {
                stamps[key] = max(left, right)
                let present = left == right && a != b ? order.contains(card) : (left > right ? a : b)
                if present { included.insert(card) }
            }
        }
        if edit == nil {
            // Concurrent additions outside the selected order have a stable
            // tie-break independent of the sequence of file deliveries.
            result.boardCards = (order + ReportCard.allCases).filter { included.remove($0) != nil }
            result.boardOrder = result.boardCards == order ? nil : order
        }
        merge("portraitColumns", \.portraitColumns, legacy: false)
        merge("landscapeColumns", \.landscapeColumns, legacy: false)
        result.revisions = stamps
        self = result
    }

    static func coder() -> (JSONEncoder, JSONDecoder) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (encoder, decoder)
    }

    /// A missing or misshapen setting keeps its default, not the whole file: an older or newer side may lack one.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = PhoneSettings()
        func get<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            ((try? c.decodeIfPresent(T.self, forKey: key)) ?? nil) ?? fallback
        }
        changed = get(.changed, d.changed)
        changedBy = get(.changedBy, d.changedBy)
        order = get(.order, d.order)
        off = get(.off, d.off)
        seconds = min(300, max(5, get(.seconds, d.seconds)))
        turns = get(.turns, d.turns)
        keepAwake = get(.keepAwake, d.keepAwake)
        sound = get(.sound, d.sound)
        hidden = get(.hidden, d.hidden)
        language = get(.language, d.language)
        night = get(.night, d.night)
        boardEnabled = get(.boardEnabled, d.boardEnabled)
        waitingAlerts = get(.waitingAlerts, d.waitingAlerts)
        planAlerts = get(.planAlerts, d.planAlerts)
        let options = get(.cardOptions, d.cardOptions)
        for card in ReportCard.allCases {
            self[fullWidth: card] = options["wide." + card.rawValue] == true
            self[conditional: card] = options["conditional." + card.rawValue] == true
        }
        let limits = get(.boardLimits, d.boardLimits)
        for card in ReportCard.allCases {
            if let value = limits[card.rawValue] { self[limit: card] = value }
        }
        boardSource = get(.boardSource, d.boardSource)
        portraitColumns = min(2, max(1, get(.portraitColumns, d.portraitColumns)))
        landscapeColumns = min(3, max(1, get(.landscapeColumns, d.landscapeColumns)))
        if let kinds = try? c.decode([String].self, forKey: .boardCards) {
            var seen = Set<ReportCard>()
            boardCards = kinds.compactMap(ReportCard.init(rawValue:)).filter { seen.insert($0).inserted }
        }
        if let order = try? c.decode([String].self, forKey: .boardOrder) {
            var seen = Set<ReportCard>()
            boardOrder = order.compactMap(ReportCard.init(rawValue:)).filter { seen.insert($0).inserted }
        }
        revisions = try? c.decodeIfPresent([String: Revision].self, forKey: .revisions)
    }
}

/// What the iPhone app last read, written beside its settings at most every few minutes, so the Mac can say whether
/// it is reading.
struct PhoneSeen: Codable, Equatable, Sendable {
    enum Reader: String, Sendable, CaseIterable {
        case phone = "iPhone", pad = "iPad"
        var fileName: String { self == .phone ? PhoneSettings.seenName : "pad-seen.json" }
    }

    var read: Date
    var macs: Int
    var build: String?
    var version: String?
    var counts: Counts?

    struct Counts: Codable, Equatable, Sendable {
        var direct = 0
        var relayed = 0
        var unknown = 0
        var stale = 0
        var pending = 0
        var problems = 0
        // Aggregate only. An absent revision cannot establish a mismatch.
        var matchingDirect: Int?
        var unversionedDirect: Int?
    }

    private static func revision(_ value: String?) -> String? {
        guard let value, (7...40).contains(value.utf8.count),
              value.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }) else { return nil }
        return value
    }

    /// Only files actually read from the primary folder. A local cache or second folder
    /// cannot prove delivery through this one. No machine names or identifiers are sent.
    static func receipt(scan: RemoteFolder.Scan, pending: [String], at now: Date,
                        build: String?, version: String?) -> Self? {
        guard scan.listed else { return nil }
        var counts = Counts()
        let reader = revision(build)
        var matching = 0, missing = 0
        for mac in scan.macs {
            if mac.offline(at: now) { counts.stale += 1; continue }
            switch mac.phoneDelivery {
            case .direct:
                counts.direct += 1
                if let revision = revision(mac.build?.commit) {
                    if revision == reader { matching += 1 }
                } else { missing += 1 }
            case .relayed: counts.relayed += 1
            case nil: counts.unknown += 1
            }
        }
        if reader != nil && counts.direct > 0 {
            counts.matchingDirect = matching
            counts.unversionedDirect = missing
        }
        counts.pending = scan.pendingFiles(after: pending).count
        counts.problems = scan.problems.count
        return Self(read: now, macs: scan.macs.count, build: build, version: version, counts: counts)
    }

    func current(at now: Date) -> Bool { (-120..<900).contains(now.timeIntervalSince(read)) }

    func shouldReplace(_ old: Self?, at now: Date) -> Bool {
        guard let old else { return true }
        let elapsed = now.timeIntervalSince(old.read)
        return elapsed < -120 || elapsed >= 300 || build != old.build || version != old.version ||
            (elapsed >= 60 && (counts != old.counts || macs != old.macs))
    }

    static func url(in folder: URL, reader: Reader = .phone) -> URL {
        folder.appendingPathComponent(PhoneSettings.folder, isDirectory: true).appendingPathComponent(reader.fileName)
    }

    static func read(from folder: URL, reader: Reader = .phone) -> PhoneSeen? {
        inspect(from: folder, reader: reader, request: nil).receipt
    }

    /// Only the settings tab requests a pending receipt. The fleet diagnostic stays passive.
    static func inspect(from folder: URL, reader: Reader,
                        request: ((URL, URL?) -> Void)? = RemoteFolder.requestDownload,
                        status: RemoteFolder.DownloadStatus = { _, values in values?.ubiquitousItemDownloadingStatus })
        -> (receipt: PhoneSeen?, pending: Bool) {
        let file = url(in: folder, reader: reader)
        let placeholder = file.deletingLastPathComponent().appendingPathComponent("." + file.lastPathComponent + ".icloud")
        var pending = false
        func ready() throws -> Bool {
            try RemoteFolder.validateFile(file)
            try RemoteFolder.validateFile(placeholder)
            if FileManager.default.fileExists(atPath: placeholder.path) {
                pending = true
                request?(file, placeholder)
                return false
            }
            guard FileManager.default.fileExists(atPath: file.path) else { return false }
            var probe = file
            probe.removeAllCachedResourceValues()
            let values = try probe.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey])
            if let state = status(probe, values), state != .current {
                pending = true
                request?(file, nil)
                return false
            }
            return true
        }
        do {
            guard try ready() else { return (nil, pending) }
            let data = try RemoteFolder.contents(file, wait: 5)
            guard try ready() else { return (nil, pending) }
            return (try PhoneSettings.coder().1.decode(PhoneSeen.self, from: data), false)
        } catch { return (nil, false) }
    }

    func write(to folder: URL, reader: Reader = .phone) throws {
        let dir = folder.appendingPathComponent(PhoneSettings.folder, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = Self.url(in: folder, reader: reader)
        try RemoteFolder.validateFile(file)
        try RemoteFolder.checkedPayload(PhoneSettings.coder().0.encode(self)).write(to: file, options: .atomic)
    }
}

/// Only fixed card kinds cross devices. No local alias, symbol, file path, endpoint or account.
enum ReportCard: String, Codable, CaseIterable, Sendable {
    case cpu, memory, gpu, temperature, storage, battery, network
    case agents = "agents-summary", tokens = "tokens-today", models, clock, date

    var title: String {
        if self == .models { return Words.t("Local models") }
        return BoardTileKind.named(rawValue)?.name ?? rawValue
    }

    static let standard: [Self] = [.cpu, .memory, .temperature, .storage, .agents, .tokens]

    static func template(_ preset: BoardPreset) -> [Self] {
        switch preset {
        case .focus: [.clock, .agents, .tokens, .battery]
        case .maintenance: [.cpu, .memory, .storage, .temperature, .gpu, .network]
        case .work: [.agents, .tokens, .models, .gpu]
        case .travel: [.date, .clock, .battery, .network]
        case .bedside: [.clock, .date, .battery]
        case .tracking: []
        case .finance: [] // No market service in the phone report.
        }
    }

    static func imported(_ board: WidgetBoard) -> [Self] {
        var seen = Set<Self>()
        return board.tiles.compactMap { tile in
            guard let card = Self(rawValue: tile.kind), seen.insert(card).inserted else { return nil }
            return card
        }
    }
}

extension PhoneSettings {
    /// A pinned Mac never falls back to another machine after a missed report.
    func boardMac(in macs: [RemoteStatus], at now: Date) -> RemoteStatus? {
        let visible = macs.filter { !hidden.contains($0.id) && now.timeIntervalSince($0.written) < RemoteStatus.forgetAfter }
        if !boardSource.isEmpty { return visible.first { $0.id == boardSource } }
        return visible.sorted {
            if $0.offline(at: now) != $1.offline(at: now) { return !$0.offline(at: now) }
            return $0.id < $1.id
        }.first
    }

    subscript(fullWidth card: ReportCard) -> Bool {
        get { cardOptions["wide." + card.rawValue] == true }
        set { cardOptions["wide." + card.rawValue] = newValue ? true : nil }
    }

    subscript(conditional card: ReportCard) -> Bool {
        get { cardOptions["conditional." + card.rawValue] == true }
        set { cardOptions["conditional." + card.rawValue] = newValue && !card.thresholds.isEmpty ? true : nil }
    }

    func cardRows(columns: Int, mac: RemoteStatus?, at now: Date) -> [[ReportCard]] {
        var rows: [[ReportCard]] = []
        var line: [ReportCard] = []
        for card in boardCards {
            // A missing reading is not evidence of recovery. Keep the unavailable card visible.
            if self[conditional: card], self[limit: card] > 0, let mac,
               card.measured(mac, at: now) != nil, !warning(card, mac: mac, at: now) { continue }
            if self[fullWidth: card] {
                if !line.isEmpty { rows.append(line); line = [] }
                rows.append([card])
            } else {
                line.append(card)
                if line.count >= columns { rows.append(line); line = [] }
            }
        }
        if !line.isEmpty { rows.append(line) }
        return rows
    }

    func boardColumns(wide: Bool, override: Int, width: Double, accessible: Bool) -> Int {
        let wanted = override == 0 ? (wide ? landscapeColumns : portraitColumns) : override
        if accessible || width < 290 { return 1 }
        return min(wide && width >= 420 ? 3 : 2, max(1, wanted))
    }
}

/// Editor-local snapshots never capture unrelated preferences, author IDs or sync revisions.
struct ReportHistory {
    private struct Board: Equatable {
        let enabled: Bool
        let cards: [ReportCard]
        let options: [String: Bool]
        let limits: [String: Int]
        let source: String
        let portrait: Int
        let landscape: Int

        init(_ s: PhoneSettings) {
            enabled = s.boardEnabled
            cards = s.boardCards
            options = s.cardOptions
            limits = s.boardLimits
            source = s.boardSource
            portrait = s.portraitColumns
            landscape = s.landscapeColumns
        }

        func restore(_ s: inout PhoneSettings) {
            s.boardEnabled = enabled
            s.boardCards = cards
            s.cardOptions = options
            s.boardLimits = limits
            s.boardSource = source
            s.portraitColumns = portrait
            s.landscapeColumns = landscape
        }
    }

    private var past: [Board] = []
    private var future: [Board] = []
    private var current: Board?

    func available(_ settings: PhoneSettings, redo: Bool) -> Bool {
        current == Board(settings) && !(redo ? future : past).isEmpty
    }

    mutating func record(_ settings: inout PhoneSettings, edit: (inout PhoneSettings) -> Void) {
        let before = Board(settings)
        edit(&settings)
        let after = Board(settings)
        guard before != after else { return }
        if current != before { past.removeAll() }
        past.append(before)
        if past.count > 30 { past.removeFirst() }
        future.removeAll()
        current = after
    }

    mutating func step(_ settings: inout PhoneSettings, redo: Bool) {
        guard available(settings, redo: redo), let before = current else { return }
        if redo {
            past.append(before)
            current = future.removeLast()
        } else {
            future.append(before)
            current = past.removeLast()
        }
        current?.restore(&settings)
    }
}

#if os(macOS)
/// A failed Mac edit survives closing the settings window. Never replay into
/// a different directory, even if it has taken over the same path.
struct PhoneSettingsDraft: Equatable, Sendable {
    private let file: URL
    private let folder: URL
    private let state: URL

    init?(folder: URL, state: URL) {
        self.folder = folder
        self.state = state
        var info = stat()
        guard lstat(folder.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
        let birth = info.st_birthtimespec
        let key = "\(info.st_dev):\(info.st_ino):\(birth.tv_sec):\(birth.tv_nsec):\(folder.standardizedFileURL.path)"
        let id = SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
        file = state.appendingPathComponent("phone-drafts", isDirectory: true).appendingPathComponent(id)
    }

    func read() -> PhoneSettings? {
        guard let data = try? RemoteFolder.boundedData(file), !data.isEmpty else { return nil }
        return try? PhoneSettings.coder().1.decode(PhoneSettings.self, from: data)
    }

    private func store(_ settings: PhoneSettings?) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try RemoteFolder.validateFile(file)
        let data = try settings.map { try PhoneSettings.coder().0.encode($0) } ?? Data()
        try RemoteFolder.checkedPayload(data).write(to: file, options: .atomic)
    }

    /// Serialize through the host's settings queue. A newer edit may have
    /// started in another window before the previous failure was reported.
    func save(_ settings: PhoneSettings) throws -> PhoneSettings {
        guard Self(folder: folder, state: state)?.file == file else { throw CocoaError(.fileWriteUnknown) }
        let previous = read()
        let merged = PhoneSettings.newer(settings, previous) ?? settings
        let saved: PhoneSettings
        do {
            saved = try merged.write(to: folder)
        } catch {
            if previous != merged { try store(merged) }
            throw error
        }
        if previous != nil { try store(nil) }
        return saved
    }
}
#endif
