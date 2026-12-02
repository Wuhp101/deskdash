import AppIntents
import SwiftUI
import WidgetKit

// The widgets: one per dashboard page, and one that rotates through them as the dock screen does.

/// A page by name, for the family; the rotating widget and the snapshot tool draw any of them.
struct PageView: View {
    let page: String
    let entry: FeedEntry
    let family: WidgetFamily

    var body: some View {
        if page == "limits" {
            LimitsPage(entry: entry, family: family)
        } else if let feed = entry.feed {
            ZStack(alignment: .topTrailing) {
                switch page {
                case "music": MusicPage(entry: entry, feed: feed, family: family)
                case "agents": AgentsPage(entry: entry, feed: feed, family: family)
                case "tokens": TokensPage(entry: entry, feed: feed, family: family)
                case "system": SystemPage(entry: entry, feed: feed, family: family)
                case "markets": MarketsPage(entry: entry, feed: feed, family: family)
                case "photos": PhotoPage(entry: entry, feed: feed, family: family)
                case "macs": MacsPage(entry: entry, feed: feed, family: family)
                default: ClockPage(entry: entry, feed: feed, family: family)
                }
                StaleNote(entry: entry)
            }
        } else {
            NoFeed(title: "DESKDASH")
        }
    }
}

/// The widget's family from its environment, for PageView.
struct FamilyPage: View {
    let page: String
    let entry: FeedEntry
    @Environment(\.widgetFamily) private var family

    var body: some View { PageView(page: entry.page ?? page, entry: entry, family: family) }
}

/// One page as a widget of its own. (A Widget needs a plain init(), so each page gets a small type below.)
func pageWidget(_ kind: String, _ page: String, _ name: String, _ summary: String,
                _ families: [WidgetFamily] = [.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge])
    -> some WidgetConfiguration {
    StaticConfiguration(kind: kind, provider: FeedProvider()) { entry in
        FamilyPage(page: page, entry: entry)
            .containerBackground(for: .widget) { PageBackground(entry: entry, page: page) }
    }
    .configurationDisplayName(name)
    .description(summary)
    .supportedFamilies(families)
}

/// The photo reaches the widget's edges: no margins.
struct PhotoWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "deskdash.photos", provider: FeedProvider()) { entry in
            FamilyPage(page: "photos", entry: entry)
                .padding(14)
                .containerBackground(for: .widget) { PageBackground(entry: entry, page: "photos") }
        }
        .configurationDisplayName(Words.t("Photos", "照片"))
        .description(Words.t("The photos page's pictures, a new one every few minutes.", "照片頁的相片，每幾分鐘換一張。"))
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge])
        .contentMarginsDisabled()
    }
}

// MARK: rotation

/// A rotating widget's own settings, from its Edit menu (right-click → Edit "deskdash"): whether it turns by itself,
/// how fast, and the market symbols its markets page shows. Which pages, in which order, is set for all of them in
/// deskdash Widgets.app (`WidgetPages`), where a list can be dragged into order.
struct RotationSettings: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "deskdash pages"
    static let description = IntentDescription("Pages and their order: open the deskdash Widgets app.")

    @Parameter(title: "Turn pages by themselves", default: true) var auto: Bool
    @Parameter(title: "Each page for", default: .minute) var interval: RotationInterval
    @Parameter(title: "Market symbols", default: "") var symbols: String

    init() {}

    /// The pages set in deskdash Widgets.app, in order.
    var order: [String] { WidgetPages.read().shown }

    /// Turning by itself: on here, and not paused for every widget in deskdash Widgets.app.
    var turns: Bool { auto && WidgetPages.read().paused != true }
}

enum RotationInterval: String, AppEnum {
    case halfMinute, minute, twoMinutes, fiveMinutes

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Interval"
    static let caseDisplayRepresentations: [RotationInterval: DisplayRepresentation] = [
        .halfMinute: "30 seconds", .minute: "1 minute", .twoMinutes: "2 minutes", .fiveMinutes: "5 minutes",
    ]

    var seconds: TimeInterval {
        switch self {
        case .halfMinute: 30
        case .minute: 60
        case .twoMinutes: 120
        case .fiveMinutes: 300
        }
    }
}

/// The pages set in deskdash Widgets.app, in their order, each for the time in the widget's settings. The page
/// follows the clock, counted from the last turn by hand (`Turn`), so a fresh timeline after each reload carries on
/// the same turn rather than starting over.
struct RotationProvider: AppIntentTimelineProvider {
    static let drawn: Set<String> = ["clock", "music", "photos", "agents", "limits", "tokens", "system", "markets", "macs"]

    /// The pages set, in the order set, that have something to show now (music only while something plays).
    static func pages(_ feed: WidgetFeed?, order: [String] = WidgetPages.all) -> [String] {
        let showing = Set(feed?.pages ?? [])
        let pages = order.filter { drawn.contains($0) && showing.contains($0) }
        return pages.isEmpty ? ["clock"] : pages
    }

    /// The settings' own market symbols, fetched, for a markets page among `pages`.
    static func markets(_ configuration: RotationSettings, _ pages: [String]) async -> [WidgetFeed.Market]? {
        let own = Quotes.symbols(configuration.symbols)
        let symbols = own.isEmpty ? Quotes.symbols(WidgetPages.read().symbols) : own
        guard pages.contains("markets"), !symbols.isEmpty else { return nil }
        return await Quotes.fetch(symbols)
    }

    func placeholder(in context: Context) -> FeedEntry {
        FeedEntry(date: Date(), feed: .demo(Date()), page: "clock")
    }

    func snapshot(for configuration: RotationSettings, in context: Context) async -> FeedEntry {
        var e = FeedSource.entry(preview: context.isPreview)
        let pages = Self.pages(e.feed, order: configuration.order)
        e.pages = pages
        e.markets = await Self.markets(configuration, pages)
        e.page = pages[Turn.current("\(context.family)", count: pages.count, every: configuration.interval.seconds,
                                    auto: configuration.turns, at: e.date)]
        return e
    }

    func timeline(for configuration: RotationSettings, in context: Context) async -> Timeline<FeedEntry> {
        let now = Date()
        let every = configuration.interval.seconds
        let base = FeedSource.entry(at: now)
        let pages = Self.pages(base.feed, order: configuration.order)
        let markets = await Self.markets(configuration, pages)
        let key = "\(context.family)"
        _ = Turn.current(key, count: pages.count, every: every, auto: configuration.turns, at: now)
        // Paused, one entry: the page holds, and only the numbers on it change as the feed does.
        let dates = [now] + (configuration.turns ? Turn.boundaries(key, after: now, count: 9, every: every) : [])
        let entries = dates.map { date -> FeedEntry in
            var e = FeedEntry(date: date, feed: base.feed, cover: base.cover, photo: base.photo)
            e.markets = markets
            e.pages = pages
            e.page = pages[Turn.index(key, at: date, count: pages.count, every: configuration.turns ? every : .infinity)]
            return e
        }
        // Read the feed again at least every 5 minutes, however long the pages stay.
        return Timeline(entries: entries, policy: .after(min(dates.last ?? now + 300, now + 300)))
    }
}

/// The widget's left half goes back a page, its right half on: the dock screen's click and arrow keys.
struct TurnButtons: View {
    let entry: FeedEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        let pages = entry.pages ?? []
        let count = max(1, pages.count)
        let here = entry.page.flatMap { pages.firstIndex(of: $0) } ?? 0
        HStack(spacing: 0) {
            Button(intent: TurnPage(target: (here - 1 + count) % count, widget: "\(family)")) { Color.clear.contentShape(Rectangle()) }
            Button(intent: TurnPage(target: (here + 1) % count, widget: "\(family)")) { Color.clear.contentShape(Rectangle()) }
        }
        .buttonStyle(.plain)
    }
}

/// A small gear in the top margin's corner that opens deskdash Widgets' settings (pages, places, photos).
struct SettingsLink: View {
    var body: some View {
        Link(destination: URL(string: "deskdash-widgets://settings")!) {
            Image(systemName: "gearshape.fill")
                .font(.system(size: 10))
                .foregroundStyle(Palette.idle)
                .padding(4)
                .contentShape(Rectangle())
        }
        .offset(x: 10, y: -14)
    }
}

/// Which page of how many, as small dots in the bottom margin.
struct PageDots: View {
    let entry: FeedEntry

    var body: some View {
        let pages = entry.pages ?? []
        if pages.count > 1 {
            HStack(spacing: 4) {
                ForEach(Array(pages.enumerated()), id: \.offset) { _, page in
                    Circle()
                        .fill(page == entry.page ? Palette.text : Palette.faint)
                        .frame(width: 4, height: 4)
                }
            }
            .offset(y: 11)
        }
    }
}

struct RotatingWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "deskdash.rotate", intent: RotationSettings.self, provider: RotationProvider()) { entry in
            // The content area's own size, measured, and every page held to it: a page taller than the area would
            // otherwise push the frame, and the dots and the gear with it, to a different place on each page.
            GeometryReader { geo in
                FamilyPage(page: entry.page ?? "clock", entry: entry)
                    .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
                    .clipped()
                    .overlay { if entry.feed != nil { TurnButtons(entry: entry) } }  // without, a click opens the app (NoFeed)
                    .overlay(alignment: .bottom) { PageDots(entry: entry) }
                    .overlay(alignment: .topTrailing) { SettingsLink() }
            }
                .containerBackground(for: .widget) { PageBackground(entry: entry, page: entry.page ?? "clock") }
                .transition(.push(from: .trailing))
        }
        .configurationDisplayName(Words.t("deskdash", "deskdash 輪播"))
        .description(Words.t("The dashboard's pages in turn, as on the dock screen. Right-click → Edit to choose them, "
                             + "how long each stays, or to pause.",
                             "和擴充螢幕一樣輪流顯示各頁。按右鍵 →「編輯」可選要播哪些頁、每頁多久，或暫停輪播。"))
        .supportedFamilies([.systemMedium, .systemLarge, .systemExtraLarge])
    }
}

// MARK: the pages

struct LimitsWidget: Widget {
    var body: some WidgetConfiguration {
        pageWidget("deskdash.limits", "limits", Words.t("Plan limits", "方案額度"),
                   Words.t("What is left of your plans, credits and budgets.", "方案額度、點數和預算還剩多少，什麼時候重置。"),
                   [.systemSmall, .systemMedium, .systemLarge])
    }
}

struct AgentsWidget: Widget {
    var body: some WidgetConfiguration {
        pageWidget("deskdash.agents", "agents", Words.t("Agents", "代理工作"),
                   Words.t("Claude Code and Codex sessions: what needs you, what is working.",
                           "Claude Code 和 Codex 的工作：哪個在等你、哪個在跑。"))
    }
}

struct TokensWidget: Widget {
    var body: some WidgetConfiguration {
        pageWidget("deskdash.tokens", "tokens", Words.t("Tokens", "Token 用量"),
                   Words.t("Tokens your agents used today, this week, and every day.",
                           "代理今天、這週用了多少 token，和每天的熱度圖。"))
    }
}

struct SystemWidget: Widget {
    var body: some WidgetConfiguration {
        pageWidget("deskdash.system", "system", Words.t("System", "系統"),
                   Words.t("This Mac's CPU, temperature, memory and storage.", "這台 Mac 的 CPU、溫度、記憶體和儲存空間。"))
    }
}

struct MacsWidget: Widget {
    var body: some WidgetConfiguration {
        pageWidget("deskdash.macs", "macs", Words.t("Other Macs", "其他 Mac"),
                   Words.t("Your other Macs through a shared folder: online, load, agents, tokens today.",
                           "透過共用資料夾看你的其他 Mac：是否在線、負載、代理、今日 token。"))
    }
}

struct ClockWidget: Widget {
    var body: some WidgetConfiguration {
        pageWidget("deskdash.clock", "clock", Words.t("Clock", "時鐘天氣"),
                   Words.t("The time, the weather, and the Mac's load.", "時間、天氣和這台 Mac 的負載。"))
    }
}

struct MusicWidget: Widget {
    var body: some WidgetConfiguration {
        pageWidget("deskdash.music", "music", Words.t("Now Playing", "正在播放"),
                   Words.t("What Music or Spotify is playing.", "Music 或 Spotify 正在播的歌。"))
    }
}

/// The markets widget's settings: the symbols to show, or deskdash's own when left empty.
struct MarketSettings: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "deskdash markets"
    static let description = IntentDescription("Symbols as Yahoo Finance writes them, separated by commas.")

    @Parameter(title: "Market symbols", default: "") var symbols: String

    init() {}
}

struct MarketsProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> FeedEntry {
        FeedEntry(date: Date(), feed: .demo(Date()))
    }

    func snapshot(for configuration: MarketSettings, in context: Context) async -> FeedEntry {
        var e = FeedSource.entry(preview: context.isPreview)
        let own = Quotes.symbols(configuration.symbols)
        let symbols = own.isEmpty ? Quotes.symbols(WidgetPages.read().symbols) : own  // the app's, if this widget has none
        if !symbols.isEmpty { e.markets = await Quotes.fetch(symbols) }
        return e
    }

    /// Prices again every few minutes: stocks move slower than the feed, and Yahoo is asked at most once a minute.
    func timeline(for configuration: MarketSettings, in context: Context) async -> Timeline<FeedEntry> {
        let e = await snapshot(for: configuration, in: context)
        return Timeline(entries: [e], policy: .after(Date() + 5 * 60))
    }
}

struct MarketsWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "deskdash.markets", intent: MarketSettings.self, provider: MarketsProvider()) { entry in
            FamilyPage(page: "markets", entry: entry)
                .containerBackground(for: .widget) { Color.black }
        }
        .configurationDisplayName(Words.t("Markets", "市場"))
        .description(Words.t("Stocks, funds or crypto you choose (right-click → Edit), or deskdash's Hyperliquid prices.",
                             "自選的股票、基金或加密貨幣（按右鍵 →「編輯」），或 deskdash 的 Hyperliquid 報價。"))
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge])
    }
}

// MARK: the bundle

#if !SNAPSHOT
@main
#endif
struct DeskDashWidgets: WidgetBundle {
    var body: some Widget {
        RotatingWidget()
        LimitsWidget()
        AgentsWidget()
        TokensWidget()
        SystemWidget()
        ClockWidget()
        MusicWidget()
        MarketsWidget()
        PhotoWidget()
        BoardWidget()
        MacsWidget()
    }
}
