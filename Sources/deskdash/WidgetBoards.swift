import Foundation

// The Board widget's boards: named grids of tiles the user arranges in deskdash Widgets.app (the Boards tab), drawn by
// the Board widget (Widget/Extension/Board.swift). Kept as boards.json beside pages.json, the one folder the widget's
// sandbox reads. Compiled into the app, the extension and deskdash itself, so it uses Foundation only.
//
// A board is an ordered list of tiles, each with a span in grid cells. They are placed in order, each at the first free
// place it fits, row by row (as a CSS grid's dense auto-flow), so reordering the list is all the editing a layout needs,
// and an `empty` tile holds a gap. The grid's cell is about the same size in every widget size (70 to 80 points), so a
// tile looks the same on a small widget as on an extra large one:
//
//     small 164x164        2x2     cells 69x69     (one 2x2 tile is "one large")
//     medium 344x164       4x2     cells 76x69
//     large 344x344        4x4     cells 76x76
//     extra large 704x344  8x4     cells 80x76
//
// (The widget draws edge to edge with its own 10 pt margin and 6 pt gaps, rather than the system's 16 pt margins: with
// those, a small widget's cells were 62 points and a figure in one had to shrink below what reads at arm's length.)

/// A widget size, as boards.json names it.
enum BoardSize: String, Codable, CaseIterable, Sendable {
    case small, medium, large, extraLarge

    /// The grid's columns and rows.
    var grid: (columns: Int, rows: Int) {
        switch self {
        case .small: (2, 2)
        case .medium: (4, 2)
        case .large: (4, 4)
        case .extraLarge: (8, 4)
        }
    }

    /// The widget's size in points on macOS (as chronod reports it).
    var points: (width: Double, height: Double) {
        switch self {
        case .small: (164, 164)
        case .medium: (344, 164)
        case .large: (344, 344)
        case .extraLarge: (704, 344)
        }
    }

    var name: String {
        switch self {
        case .small: Words.t("Small")
        case .medium: Words.t("Medium")
        case .large: Words.t("Large")
        case .extraLarge: Words.t("Extra Large")
        }
    }
}

/// How many cells a tile covers, across and down.
struct BoardSpan: Codable, Hashable, Sendable, CustomStringConvertible {
    var columns: Int
    var rows: Int

    init(_ columns: Int, _ rows: Int) { (self.columns, self.rows) = (columns, rows) }

    static let unit = BoardSpan(1, 1)
    var area: Int { columns * rows }
    var description: String { "\(columns)×\(rows)" }

    // "2x1" in boards.json: short, and readable by whoever edits it by hand.
    init(from decoder: Decoder) throws {
        let text = try decoder.singleValueContainer().decode(String.self)
        let parts = text.lowercased().split(separator: "x").compactMap { Int($0) }
        guard parts.count == 2, parts[0] > 0, parts[1] > 0 else {
            throw DecodingError.dataCorrupted(.init(codingPath: decoder.codingPath, debugDescription: "span \(text)"))
        }
        self.init(parts[0], parts[1])
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        try c.encode("\(columns)x\(rows)")
    }
}

/// One tile: what it shows, how big, and for a ticker or a meter, which one.
struct BoardTile: Codable, Equatable, Sendable {
    var kind: String
    var span: BoardSpan
    /// A ticker's symbol ("AAPL", "2039.HK", "BTC"), or a meter's id ("claude.week"). Empty: the feed's first ticker, or
    /// the meter closest to running out; a meter's "2", "3": the second, third closest (what the defaults use, since
    /// which meters a Mac has differs).
    var argument: String? = nil

    init(_ kind: String, _ span: BoardSpan = .unit, _ argument: String? = nil) {
        (self.kind, self.span, self.argument) = (kind, span, argument)
    }

    /// "ticker(AAPL)", "meter(claude.week)", "clock": the plan's names.
    var title: String { argument.map { $0.isEmpty ? kind : "\(kind)(\($0))" } ?? kind }
}

/// What kinds of tile there are: their names and the spans each one can draw itself at.
struct BoardTileKind: Sendable {
    let id: String
    /// In the chosen language (Words.swift): `all` is made again each time it is asked for, so it follows a change.
    let name: String
    let symbol: String  // an SF Symbol, for the app's grid
    let spans: [BoardSpan]
    /// What its argument is, if it takes one.
    let argument: Argument?

    enum Argument: Sendable { case symbol, meter }

    static var all: [BoardTileKind] {
        func s(_ c: Int, _ r: Int) -> BoardSpan { BoardSpan(c, r) }
        return [
            .init(id: "clock", name: Words.t("Clock"), symbol: "clock", spans: [s(1, 1), s(2, 1), s(2, 2), s(4, 1), s(4, 2)], argument: nil),
            .init(id: "date", name: Words.t("Date"), symbol: "calendar", spans: [s(1, 1), s(2, 1)], argument: nil),
            .init(id: "weather", name: Words.t("Weather"), symbol: "cloud.sun", spans: [s(1, 1), s(2, 1), s(2, 2)], argument: nil),
            .init(id: "meter", name: Words.t("Plan limit"), symbol: "gauge.with.dots.needle.33percent",
                  spans: [s(1, 1), s(2, 1), s(2, 2), s(4, 1)], argument: .meter),
            .init(id: "agents-summary", name: Words.t("Agents at a glance"), symbol: "person.2",
                  spans: [s(1, 1), s(2, 1), s(2, 2)], argument: nil),
            .init(id: "agent-list", name: Words.t("Agent sessions"), symbol: "list.bullet.rectangle",
                  spans: [s(2, 2), s(4, 1), s(4, 2), s(4, 4)], argument: nil),
            .init(id: "tokens-today", name: Words.t("Tokens today"), symbol: "number", spans: [s(1, 1), s(2, 1), s(2, 2)], argument: nil),
            .init(id: "tokens-heatmap", name: Words.t("Token heatmap"), symbol: "square.grid.3x3.fill",
                  spans: [s(2, 1), s(2, 2), s(4, 1), s(4, 2)], argument: nil),
            .init(id: "cpu", name: Words.t("CPU"), symbol: "cpu", spans: [s(1, 1), s(2, 1), s(2, 2)], argument: nil),
            .init(id: "gpu", name: Words.t("GPU"), symbol: "square.stack.3d.up", spans: [s(1, 1), s(2, 1)], argument: nil),
            .init(id: "memory", name: Words.t("Memory"), symbol: "memorychip", spans: [s(1, 1), s(2, 1), s(2, 2)], argument: nil),
            .init(id: "storage", name: Words.t("Storage"), symbol: "internaldrive", spans: [s(1, 1), s(2, 1), s(2, 2)], argument: nil),
            .init(id: "battery", name: Words.t("Battery"), symbol: "battery.75percent", spans: [s(1, 1), s(2, 1)], argument: nil),
            .init(id: "network", name: Words.t("Network"), symbol: "arrow.up.arrow.down", spans: [s(1, 1), s(2, 1)], argument: nil),
            .init(id: "temperature", name: Words.t("[tile] Temperature"), symbol: "thermometer.medium",
                  spans: [s(1, 1), s(2, 1), s(2, 2)], argument: nil),
            .init(id: "ticker", name: Words.t("Ticker"), symbol: "chart.line.uptrend.xyaxis",
                  spans: [s(1, 1), s(2, 1), s(2, 2)], argument: .symbol),
            .init(id: "now-playing", name: Words.t("Now playing"), symbol: "music.note",
                  spans: [s(1, 1), s(2, 1), s(2, 2), s(4, 1), s(4, 2)], argument: nil),
            .init(id: "photo", name: Words.t("Photo"), symbol: "photo", spans: [s(1, 1), s(2, 1), s(2, 2), s(4, 2), s(4, 4)], argument: nil),
            .init(id: "empty", name: Words.t("Empty"), symbol: "square.dashed", spans: [s(1, 1), s(2, 1), s(2, 2)], argument: nil),
        ]
    }

    static func named(_ id: String) -> BoardTileKind? { all.first { $0.id == id } }

    /// The spans it can take in a grid of this size, smallest first.
    func spans(in size: BoardSize) -> [BoardSpan] {
        let (c, r) = size.grid
        return spans.filter { $0.columns <= c && $0.rows <= r }
    }

    /// The span it gets for `wanted` in a grid of this size: that one if it is supported and fits, or else the largest
    /// supported one that fits inside it, or the smallest it has.
    func span(_ wanted: BoardSpan, in size: BoardSize) -> BoardSpan? {
        let fits = spans(in: size)
        if fits.contains(wanted) { return wanted }
        return fits.filter { $0.columns <= wanted.columns && $0.rows <= wanted.rows }.max { $0.area < $1.area } ?? fits.first
    }
}

/// A board: its name, the widget size it was arranged for, and its tiles in order.
struct WidgetBoard: Codable, Equatable, Sendable, Identifiable {
    var id: String
    var name: String
    var size: BoardSize
    var tiles: [BoardTile]

    init(id: String = UUID().uuidString, name: String, size: BoardSize, tiles: [BoardTile]) {
        (self.id, self.name, self.size, self.tiles) = (id, name, size, tiles)
    }

    /// Where each tile goes in a grid of `size` (the board's own, unless a widget of another size shows it).
    func layout(in size: BoardSize? = nil) -> BoardLayout { BoardLayout(tiles: tiles, size: size ?? self.size) }
}

/// The tiles placed: each one's index in the board, its cell and span; and the ones that did not fit.
struct BoardLayout: Equatable, Sendable {
    struct Placed: Equatable, Sendable {
        let index: Int
        let column: Int
        let row: Int
        let span: BoardSpan
    }

    let size: BoardSize
    private(set) var placed: [Placed] = []
    /// Tiles that found no room (or are of a kind this build does not know), by index.
    private(set) var left: [Int] = []

    init(tiles: [BoardTile], size: BoardSize) {
        self.size = size
        let (columns, rows) = size.grid
        var taken = Array(repeating: Array(repeating: false, count: columns), count: rows)
        func free(_ c: Int, _ r: Int, _ s: BoardSpan) -> Bool {
            guard c + s.columns <= columns, r + s.rows <= rows else { return false }
            for y in r..<(r + s.rows) { for x in c..<(c + s.columns) where taken[y][x] { return false } }
            return true
        }
        for (i, tile) in tiles.enumerated() {
            guard let span = BoardTileKind.named(tile.kind)?.span(tile.span, in: size) else { left.append(i); continue }
            var spot: (Int, Int)?
            search: for r in 0..<rows { for c in 0..<columns where free(c, r, span) { spot = (c, r); break search } }
            guard let (c, r) = spot else { left.append(i); continue }
            for y in r..<(r + span.rows) { for x in c..<(c + span.columns) { taken[y][x] = true } }
            placed.append(.init(index: i, column: c, row: r, span: span))
        }
    }

    /// The cells no tile covers, row by row.
    var emptyCells: [(column: Int, row: Int)] {
        let (columns, rows) = size.grid
        var out: [(Int, Int)] = []
        for r in 0..<rows {
            for c in 0..<columns where !placed.contains(where: {
                c >= $0.column && c < $0.column + $0.span.columns && r >= $0.row && r < $0.row + $0.span.rows
            }) { out.append((c, r)) }
        }
        return out
    }
}

/// Every board, in the order the app lists them.
struct WidgetBoards: Codable, Equatable, Sendable {
    static let fileName = "boards.json"

    var boards: [WidgetBoard]

    /// The board a widget of `size` shows: the one chosen in its Edit sheet if it still exists, or else the first board
    /// made for that size, or else the first default for it.
    func board(_ id: String?, for size: BoardSize) -> WidgetBoard {
        if let id, let chosen = boards.first(where: { $0.id == id }) { return chosen }
        return boards.first { $0.size == size } ?? Self.defaults.boards.first { $0.size == size }!
    }

    /// The folder boards.json lives in: the feed's. The snapshot tool and its harnesses may point it elsewhere with
    /// DESKDASH_BOARDS_DIR, so a test never touches the real one; a normal build has no such switch.
    static var directory: URL {
        #if SNAPSHOT
        if let dir = ProcessInfo.processInfo.environment["DESKDASH_BOARDS_DIR"], !dir.isEmpty {
            return URL(fileURLWithPath: dir, isDirectory: true)
        }
        #endif
        return WidgetFeed.directory
    }

    static var url: URL { directory.appendingPathComponent(fileName) }

    /// The file's boards, or the defaults while there is none (or it cannot be read). A board with no tiles is kept: the
    /// widget then says it is empty.
    static func read() -> WidgetBoards {
        guard let data = try? Data(contentsOf: url), let boards = try? JSONDecoder().decode(WidgetBoards.self, from: data),
              !boards.boards.isEmpty
        else { return defaults }
        return boards
    }

    func write() throws {
        try FileManager.default.createDirectory(at: Self.directory, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(self).write(to: Self.url, options: .atomic)
    }

    // MARK: defaults

    /// Three boards a size, so a new Board widget is never empty: AI usage, the Mac, and a bit of everything. Stable ids
    /// ("ai-usage-medium"), so a widget that chose one keeps it once the user starts editing.
    static var defaults: WidgetBoards {
        func s(_ c: Int, _ r: Int) -> BoardSpan { BoardSpan(c, r) }
        func tile(_ kind: String, _ span: BoardSpan = .unit, _ arg: String? = nil) -> BoardTile { BoardTile(kind, span, arg) }
        func board(_ key: String, _ name: String, _ size: BoardSize, _ tiles: [BoardTile]) -> WidgetBoard {
            WidgetBoard(id: "\(key)-\(size.rawValue)", name: name, size: size, tiles: tiles)
        }
        let ai = ("ai-usage", Words.t("AI usage"))
        let system = ("system", Words.t("System"))
        let mix = ("everything", Words.t("Everything small"))
        return WidgetBoards(boards: [
            board(ai.0, ai.1, .small, [tile("meter"), tile("agents-summary"), tile("tokens-today"), tile("meter", .unit, "2")]),
            board(system.0, system.1, .small, [tile("cpu"), tile("memory"), tile("temperature"), tile("storage")]),
            board(mix.0, mix.1, .small, [tile("clock"), tile("weather"), tile("ticker"), tile("battery")]),

            board(ai.0, ai.1, .medium, [tile("meter", s(2, 1)), tile("agents-summary", s(2, 1)), tile("tokens-today"),
                                        tile("meter", .unit, "2"), tile("tokens-heatmap", s(2, 1))]),
            board(system.0, system.1, .medium, [tile("cpu", s(2, 1)), tile("memory", s(2, 1)), tile("temperature"), tile("gpu"),
                                                tile("storage"), tile("network")]),
            board(mix.0, mix.1, .medium, [tile("clock", s(2, 1)), tile("weather"), tile("ticker"), tile("meter"), tile("agents-summary"),
                                          tile("tokens-today"), tile("battery")]),

            board(ai.0, ai.1, .large, [tile("meter", s(2, 2)), tile("agents-summary", s(2, 1)), tile("tokens-today", s(2, 1)),
                                       tile("agent-list", s(4, 1)), tile("tokens-heatmap", s(4, 1))]),
            board(system.0, system.1, .large, [tile("cpu", s(2, 1)), tile("memory", s(2, 1)), tile("temperature", s(2, 1)), tile("gpu", s(2, 1)),
                                               tile("storage", s(2, 2)), tile("network"), tile("battery"), tile("now-playing", s(2, 1))]),
            board(mix.0, mix.1, .large, [tile("clock", s(2, 1)), tile("weather", s(2, 1)), tile("meter"), tile("agents-summary"),
                                         tile("tokens-today"), tile("ticker"), tile("cpu"), tile("memory"), tile("battery"), tile("network"),
                                         tile("now-playing", s(4, 1))]),

            board(ai.0, ai.1, .extraLarge, [tile("meter", s(2, 2)), tile("agent-list", s(4, 2)), tile("tokens-today", s(2, 2)),
                                            tile("meter", s(2, 1), "2"), tile("meter", s(2, 1), "3"),
                                            tile("tokens-heatmap", s(4, 2)), tile("agents-summary", s(2, 1)), tile("clock", s(2, 1))]),
            board(system.0, system.1, .extraLarge, [tile("cpu", s(2, 2)), tile("memory", s(2, 2)), tile("temperature", s(2, 2)),
                                                    tile("storage", s(2, 2)), tile("now-playing", s(4, 2)), tile("gpu", s(2, 1)),
                                                    tile("network", s(2, 1)), tile("battery", s(2, 1)), tile("clock", s(2, 1))]),
            board(mix.0, mix.1, .extraLarge, [tile("clock", s(2, 1)), tile("date"), tile("weather"), tile("meter"), tile("meter", .unit, "2"),
                                              tile("agents-summary"), tile("tokens-today"), tile("cpu"), tile("memory"), tile("temperature"),
                                              tile("storage"), tile("battery"), tile("network"), tile("ticker"), tile("ticker", .unit, "ETH"),
                                              tile("now-playing", s(4, 1)), tile("tokens-heatmap", s(4, 1)), tile("gpu"), tile("ticker", .unit, "SOL"),
                                              tile("photo", s(2, 1)), tile("agent-list", s(4, 1))]),
        ])
    }
}

// MARK: meters

/// One meter as a tile draws it: a share of something left, and when it resets. Made from the feed's meters
/// (`WidgetFeed.meters`, as the Meters tab shows, orders and hides them); from a feed written before there were meters,
/// from its limits. `BoardMeter.all(_:)` is the only place the board reads either (the widget's meter tile and the app's
/// meter picker both call it).
struct BoardMeter: Equatable, Sendable {
    var id: String  // "claude.5h", "claude.week", "claude.fable", "codex.week"
    var name: String  // "CLAUDE", "CHATGPT"
    var label: String  // "5H", "WEEK", "FABLE WEEK", in the chosen language
    var left: Double  // percent left, 0...100
    /// The figure to show in place of the percent left (a balance's "$12.40"), if any.
    var figure: String? = nil
    var resetsAt: Date?
    var length: TimeInterval  // the window's length, seconds; 0 when it has none
    var updated: Date
    /// Hide the previous figure and bar until a new reading arrives.
    var rolled = false

    static func all(_ feed: WidgetFeed?, at now: Date = Date()) -> [BoardMeter] {
        if let meters = feed?.meters?.all {
            guard !meters.isEmpty else { return [] }
            return MeterPrefs.read().shown(meters, at: now).flatMap { $0 }.map { m in
                let reading = m.reading(at: now)
                let label = m.label ?? ""
                // A balance or a budget shows its amount; without a limit there is no share, and the bar stays full.
                let figure: String? = m.kind == .window ? nil : Meter.amount(m.value, unit: m.unit)
                return BoardMeter(id: m.id, name: m.name.uppercased(), label: label,
                                  left: (reading.left ?? 1) * 100, figure: figure, resetsAt: reading.meter.resetsAt,
                                  length: m.kind == .balance ? 0 : m.windowSeconds ?? 0, updated: m.updatedAt ?? now,
                                  rolled: reading.rolled)
            }
        }
        var out: [BoardMeter] = []
        for l in feed?.limits ?? [] {
            let name = l.kind == "codex" ? "CHATGPT" : l.kind.uppercased()
            func add(_ key: String, _ label: String, _ w: WidgetFeed.Limits.Window?) {
                guard let w else { return }
                out.append(BoardMeter(id: "\(l.kind).\(key)", name: name, label: label,
                                      left: max(0, min(100, 100 - w.used)), resetsAt: w.resetsAt, length: w.length,
                                      updated: l.updated))
            }
            add("5h", Words.t("5H"), l.session)
            add("week", Words.t("WEEK"), l.week)
            if l.kind == "claude" {
                let url = URL(fileURLWithPath: WidgetFeed.home + "/.local/state/deskdash/limits/claude.json")
                guard let data = try? Data(contentsOf: url), let file = Meter.claudeFile(data),
                      file.limits.updated == l.updated else { continue }
                for m in file.models {
                    add(m.name.lowercased(), Words.t("%1$@ WEEK", m.name.uppercased(), m.name), m.window)
                }
            }
        }
        return out
    }
}

/// Editor-only snapshots. A restored size and selection must refer to the same layout as the tiles.
struct BoardHistory {
    struct Snapshot: Equatable {
        var boards: WidgetBoards
        var size: BoardSize
        var selected: String?
        var tile: Int?
    }

    private var past: [Snapshot] = []
    private var future: [Snapshot] = []
    var canUndo: Bool { !past.isEmpty }
    var canRedo: Bool { !future.isEmpty }

    mutating func record(_ before: Snapshot) {
        past.append(before)
        if past.count > 50 { past.removeFirst() }
        future.removeAll()
    }

    mutating func undo(_ current: Snapshot) -> Snapshot? {
        guard let previous = past.popLast() else { return nil }
        future.append(current)
        return previous
    }

    mutating func redo(_ current: Snapshot) -> Snapshot? {
        guard let next = future.popLast() else { return nil }
        past.append(current)
        return next
    }
}

extension WidgetBoard {
    /// Appending keeps all existing tiles in place. Never create a hidden copy in an overflowing grid.
    func duplicatingTile(at index: Int) -> WidgetBoard? {
        guard tiles.indices.contains(index), tiles[index].kind != "empty" else { return nil }
        var copy = self
        copy.tiles.append(tiles[index])
        guard copy.layout().left.isEmpty else { return nil }
        return copy
    }
}

/// Templates create content only. Selecting one never changes permissions, sources or subscriptions.
enum BoardPreset: CaseIterable {
    case focus, work, maintenance, travel, bedside, finance, tracking

    var title: String {
        switch self {
        case .focus: Words.t("Focus")
        case .work: Words.t("AI work")
        case .maintenance: Words.t("Device maintenance")
        case .travel: Words.t("Travel")
        case .bedside: Words.t("Bedside")
        case .finance: Words.t("Finance")
        case .tracking: Words.t("Custom tracking")
        }
    }

    private var kinds: [String] {
        switch self {
        case .focus: ["clock", "agents-summary", "date", "now-playing"]
        case .work: ["agents-summary", "meter", "tokens-today", "meter"]
        case .maintenance: ["cpu", "memory", "temperature", "storage"]
        case .travel: ["weather", "clock", "battery", "network"]
        case .bedside: ["clock", "weather", "date", "battery"]
        case .finance: ["ticker", "clock", "date", "network"]
        case .tracking: ["meter", "meter", "meter", "clock"]
        }
    }

    func make(_ size: BoardSize) -> WidgetBoard {
        let wide = BoardSpan(2, 1), square = BoardSpan(2, 2)
        var meter = 0
        var tiles = kinds.map { kind in
            if kind == "meter" { meter += 1 }
            let preferred: BoardSpan = size == .small ? .unit : size == .medium ? wide : square
            let spans = BoardTileKind.named(kind)?.spans(in: size) ?? []
            let span = spans.contains(preferred) ? preferred : wide
            return BoardTile(kind, span, kind == "meter" && meter > 1 ? String(meter) : nil)
        }
        if size == .extraLarge {
            let extras: [String]
            switch self {
            case .work, .tracking: extras = ["tokens-heatmap", "cpu", "memory", "clock"]
            case .maintenance: extras = ["gpu", "network", "battery", "clock"]
            case .focus, .finance: extras = ["battery", "cpu", "memory", "storage"]
            case .travel, .bedside: extras = ["storage", "now-playing"]
            }
            for kind in extras where !tiles.contains(where: { $0.kind == kind }) {
                let spans = BoardTileKind.named(kind)?.spans(in: size) ?? []
                tiles.append(BoardTile(kind, spans.contains(square) ? square : wide))
            }
        }
        return WidgetBoard(name: title, size: size, tiles: tiles)
    }
}
