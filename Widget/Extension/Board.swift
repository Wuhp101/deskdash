import AppIntents
import SwiftUI
import WidgetKit

// The Board widget: a grid of tiles the user arranges in deskdash Widgets.app (the Boards tab), one board per widget,
// chosen in its Edit sheet. Boards live in boards.json beside the feed (`WidgetBoards`, in WidgetBoards.swift); the
// tiles are drawn in Tiles.swift.

extension BoardSize {
    init(_ family: WidgetFamily) {
        switch family {
        case .systemSmall: self = .small
        case .systemMedium: self = .medium
        case .systemLarge: self = .large
        default: self = .extraLarge
        }
    }
}

/// The feed, the board to draw with it, and the prices and meters its tiles need.
struct BoardEntry: TimelineEntry {
    let date: Date
    let base: FeedEntry
    let board: WidgetBoard
    /// Ticker prices by symbol as the tiles name them (upper case).
    var quotes: [String: WidgetFeed.Market] = [:]
    var meters: [BoardMeter] = []
}

// MARK: choosing a board

/// A board, as the widget's Edit sheet lists it.
struct BoardEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Board"
    static let defaultQuery = BoardQuery()

    let id: String
    let name: String
    let size: String
    let tiles: Int

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)", subtitle: "\(size) · \(tiles) tiles")
    }

    init(_ board: WidgetBoard) {
        id = board.id
        name = board.name
        size = board.size.name(chinese: Words.chinese)
        tiles = board.tiles.count
    }
}

/// The boards in boards.json (or the defaults, before there is one), in the app's order.
struct BoardQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [BoardEntity] {
        let boards = WidgetBoards.read().boards
        return identifiers.compactMap { id in boards.first { $0.id == id }.map(BoardEntity.init) }
    }

    func suggestedEntities() async throws -> [BoardEntity] {
        WidgetBoards.read().boards.map(BoardEntity.init)
    }

    /// None chosen: the widget shows the first board of its own size.
    func defaultResult() async -> BoardEntity? { nil }
}

/// A Board widget's own settings: which board.
struct BoardSettings: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "deskdash board"
    static let description = IntentDescription("Arrange boards in the deskdash Widgets app.")

    @Parameter(title: "Board") var board: BoardEntity?

    init() {}
}

// MARK: the timeline

struct BoardProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> BoardEntry {
        let now = Date()
        let feed = WidgetFeed.demo(now)
        return BoardEntry(date: now, base: FeedEntry(date: now, feed: feed),
                          board: WidgetBoards.defaults.board(nil, for: BoardSize(context.family)), meters: BoardMeter.all(feed))
    }

    func snapshot(for configuration: BoardSettings, in context: Context) async -> BoardEntry {
        await Self.entry(board: configuration.board?.id, size: BoardSize(context.family), preview: context.isPreview)
    }

    /// An entry a minute for five minutes (the clock and "resets in" move), then the feed and the boards again; deskdash
    /// and the app ask for a new timeline sooner whenever either changes.
    func timeline(for configuration: BoardSettings, in context: Context) async -> Timeline<BoardEntry> {
        let now = Date()
        let first = await Self.entry(board: configuration.board?.id, size: BoardSize(context.family), at: now)
        let entries = (0..<5).map { i in
            BoardEntry(date: now + Double(i) * 60, base: first.base, board: first.board, quotes: first.quotes, meters: first.meters)
        }
        return Timeline(entries: entries, policy: .after(now + 5 * 60))
    }

    static func entry(board id: String?, size: BoardSize, at date: Date = Date(), preview: Bool = false,
                      fetch: Bool = true) async -> BoardEntry {
        let base = FeedSource.entry(at: date, preview: preview)
        let board = WidgetBoards.read().board(id, for: size)
        let quotes = await BoardQuotes.prices(for: board, feed: base.feed, fetch: fetch)
        return BoardEntry(date: date, base: base, board: board, quotes: quotes, meters: BoardMeter.all(base.feed))
    }
}

/// Prices for a board's ticker tiles. A symbol deskdash's feed already has (its Hyperliquid tickers: "BTC", "ETH") comes
/// from the feed, with no network call; Yahoo's "BTC" is a different thing altogether. Anything else is fetched as the
/// Markets widget does (`Quotes.fetch`: Yahoo Finance, each symbol at most once a minute, the last price kept when
/// offline), and where that fails a crypto pair falls back to the feed's quote ("BTC-USD" → "BTC").
enum BoardQuotes {
    static func prices(for board: WidgetBoard, feed: WidgetFeed?, fetch: Bool = true) async -> [String: WidgetFeed.Market] {
        let markets = feed?.markets ?? []
        let wanted = Self.symbols(board)
        var out = local(wanted, markets, exact: true)
        let rest = wanted.filter { out[$0] == nil }
        if fetch, !rest.isEmpty {
            for m in await Quotes.fetch(rest) { out[m.symbol.uppercased()] = m }
        }
        return out.merging(local(rest.filter { out[$0] == nil }, markets, exact: false)) { a, _ in a }
    }

    /// The board's symbols as tiles name them (upper case, each once).
    static func symbols(_ board: WidgetBoard) -> [String] {
        var out: [String] = []
        for tile in board.tiles where tile.kind == "ticker" {
            let s = (tile.argument ?? "").trimmingCharacters(in: .whitespaces).uppercased()
            if !s.isEmpty, !out.contains(s) { out.append(s) }
        }
        return out
    }

    /// The feed's quotes for `symbols`: by the same symbol, or (`exact` off) by a pair's first part.
    static func local(_ symbols: [String], _ markets: [WidgetFeed.Market], exact: Bool) -> [String: WidgetFeed.Market] {
        var out: [String: WidgetFeed.Market] = [:]
        for s in symbols {
            let key = exact ? s : (s.split(separator: "-").first.map(String.init) ?? s)
            if let m = markets.first(where: { $0.symbol.uppercased() == key }) { out[s] = m }
        }
        return out
    }
}

// MARK: the view

/// The board laid out on its grid, for a widget of `size`. Tiles go where `BoardLayout` puts them; a cell's width and
/// height come from the widget's own size, less a 10 pt margin and 6 pt gaps.
struct BoardView: View {
    let entry: BoardEntry
    let size: BoardSize

    static let margin: CGFloat = 10
    static let gap: CGFloat = 6

    var body: some View {
        GeometryReader { geo in
            let (columns, rows) = size.grid
            let cellW = (geo.size.width - 2 * Self.margin - Self.gap * CGFloat(columns - 1)) / CGFloat(columns)
            let cellH = (geo.size.height - 2 * Self.margin - Self.gap * CGFloat(rows - 1)) / CGFloat(rows)
            let layout = entry.board.layout(in: size)
            if entry.base.feed == nil {
                NoFeed(title: entry.board.name.uppercased()).padding(16)
            } else if layout.placed.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Caption(entry.board.name.uppercased())
                    Spacer(minLength: 0)
                    Text(Words.t("This board is empty", "這個看板是空的")).font(.dash(14)).foregroundStyle(Palette.text)
                    Text(Words.t("Click to add tiles in deskdash Widgets → Boards.", "點一下，到 deskdash Widgets 的「看板」加入格子。"))
                        .font(.dash(11, .medium)).foregroundStyle(Palette.secondary)
                }
                .padding(16)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .widgetURL(AppRoute.settings(tab: "boards").url)
            } else {
                ZStack(alignment: .topLeading) {
                    ForEach(layout.placed, id: \.index) { p in
                        let w = cellW * CGFloat(p.span.columns) + Self.gap * CGFloat(p.span.columns - 1)
                        let h = cellH * CGFloat(p.span.rows) + Self.gap * CGFloat(p.span.rows - 1)
                        TileView(tile: entry.board.tiles[p.index], span: p.span, entry: entry, size: CGSize(width: w, height: h))
                            .offset(x: Self.margin + CGFloat(p.column) * (cellW + Self.gap),
                                    y: Self.margin + CGFloat(p.row) * (cellH + Self.gap))
                    }
                }
                .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
                .overlay(alignment: .bottomTrailing) {
                    StaleNote(entry: entry.base)
                        .padding(.horizontal, 5).padding(.vertical, 1)
                        .background(Color.black.opacity(0.75), in: Capsule())
                        .padding(4)
                        .opacity(entry.base.stale ? 1 : 0)
                }
            }
        }
    }
}

/// The widget family from the environment, for BoardView.
struct FamilyBoard: View {
    let entry: BoardEntry
    @Environment(\.widgetFamily) private var family

    var body: some View { BoardView(entry: entry, size: BoardSize(family)) }
}

struct BoardWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "deskdash.board", intent: BoardSettings.self, provider: BoardProvider()) { entry in
            FamilyBoard(entry: entry)
                .containerBackground(for: .widget) { Color.black }
        }
        .configurationDisplayName(Words.t("Board", "看板"))
        .description(Words.t("Tiles you choose and arrange in the deskdash Widgets app. Right-click → Edit picks the board.",
                             "在 deskdash Widgets App 裡挑選、排列的格子。按右鍵 →「編輯」選要顯示哪個看板。"))
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge])
        .contentMarginsDisabled()
    }
}
