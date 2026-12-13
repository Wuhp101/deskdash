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
            // The age of old numbers gets a line of its own above the page: laid over the page's top corner it hid
            // the last caption of a row (the system page's five figures).
            VStack(alignment: .trailing, spacing: 2) {
                StaleNote(entry: entry)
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
        .configurationDisplayName(Words.t("Photos"))
        .description(Words.t("The photos page's pictures, a new one every few minutes."))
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

    /// The settings' own market symbols, fetched, for a markets page among `pages`, and why some have no price.
    static func markets(_ configuration: RotationSettings, _ pages: [String]) async -> ([WidgetFeed.Market]?, String?) {
        let own = Quotes.symbols(configuration.symbols)
        let symbols = own.isEmpty ? Quotes.symbols(WidgetPages.read().symbols) : own
        guard pages.contains("markets"), !symbols.isEmpty else { return (nil, nil) }
        return (await Quotes.fetch(symbols), Quotes.note(symbols))
    }

    func placeholder(in context: Context) -> FeedEntry {
        FeedEntry(date: Date(), feed: .demo(Date()), page: "clock")
    }

    func snapshot(for configuration: RotationSettings, in context: Context) async -> FeedEntry {
        var e = FeedSource.entry(preview: context.isPreview)
        let pages = Self.pages(e.feed, order: configuration.order)
        e.pages = pages
        (e.markets, e.quoteNote) = await Self.markets(configuration, pages)
        e.rotationEnabled = configuration.turns
        e.rotationHeld = Turn.held("\(context.family)")
        e.page = pages[Turn.current("\(context.family)", count: pages.count, every: configuration.interval.seconds,
                                    auto: configuration.turns && !e.rotationHeld, at: e.date)]
        return e
    }

    func timeline(for configuration: RotationSettings, in context: Context) async -> Timeline<FeedEntry> {
        let now = Date()
        let every = configuration.interval.seconds
        let base = FeedSource.entry(at: now)
        let pages = Self.pages(base.feed, order: configuration.order)
        let (markets, quoteNote) = await Self.markets(configuration, pages)
        let key = "\(context.family)"
        let held = Turn.held(key)
        let rotating = configuration.turns && !held
        _ = Turn.current(key, count: pages.count, every: every, auto: rotating, at: now)
        // Pausing holds only the page. Keep the clock ticking and never request a reload in the past.
        let turns = rotating ? Turn.boundaries(key, after: now, count: 10, every: every) : []
        let dates = WidgetSchedule.dates(from: now, turns: turns)
        let entries = dates.map { date -> FeedEntry in
            var e = FeedEntry(date: date, feed: base.feed, cover: base.cover, photo: base.photo)
            e.markets = markets
            e.quoteNote = quoteNote
            e.pages = pages
            e.rotationEnabled = configuration.turns
            e.rotationHeld = held
            e.page = pages[Turn.index(key, at: date, count: pages.count, every: rotating ? every : .infinity)]
            return e
        }
        return Timeline(entries: entries, policy: .after(now + 300))
    }
}

/// Keep the content available to links. Each action owns its visible part of the footer.
struct TurnButtons: View {
    let entry: FeedEntry
    @Environment(\.widgetFamily) private var family

    var body: some View {
        let pages = entry.pages ?? []
        let count = max(1, pages.count)
        let here = entry.page.flatMap { pages.firstIndex(of: $0) } ?? 0
        let key = "\(family)"
        HStack(spacing: 4) {
            Button(intent: TurnPage(target: (here - 1 + count) % count, widget: key)) {
                Image(systemName: "chevron.left").frame(maxWidth: .infinity).contentShape(Rectangle())
            }.accessibilityLabel(Words.t("Back"))
            if entry.rotationEnabled {
                Button(intent: HoldPage(widget: key, page: here, hold: !entry.rotationHeld)) {
                    Image(systemName: entry.rotationHeld ? "play.fill" : "pause.fill").frame(width: 18)
                }.accessibilityLabel(entry.rotationHeld ? Words.t("Resume rotation") : Words.t("Pause rotation"))
            }
            if family == .systemSmall || count > 10 {
                Text("\(here + 1)/\(count)").monospacedDigit()
            } else { PageDots(entry: entry) }
            Button(intent: TurnPage(target: (here + 1) % count, widget: key)) {
                Image(systemName: "chevron.right").frame(maxWidth: .infinity).contentShape(Rectangle())
            }.accessibilityLabel(Words.t("Next"))
        }
        .font(.system(size: 10, weight: .bold))
        .foregroundStyle(Palette.secondary)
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
                    .overlay(alignment: .bottom) {
                        if entry.feed != nil, (entry.pages?.count ?? 0) > 1 {
                            TurnButtons(entry: entry).frame(height: 16).offset(y: 15)
                        }
                    }
                    .overlay(alignment: .topTrailing) { SettingsLink() }
            }
                .containerBackground(for: .widget) { PageBackground(entry: entry, page: entry.page ?? "clock") }
                .transition(.push(from: .trailing))
        }
        .configurationDisplayName(Words.t("deskdash"))
        .description(Words.t("The dashboard's pages in turn, as on the dock screen. Right-click → Edit to choose them, "
                             + "how long each stays, or to pause."))
        .supportedFamilies([.systemMedium, .systemLarge, .systemExtraLarge])
    }
}

// MARK: the pages

struct LimitsWidget: Widget {
    var body: some WidgetConfiguration {
        pageWidget("deskdash.limits", "limits", Words.t("[widget] Plan limits"),
                   Words.t("What is left of your plans, credits and budgets."),
                   [.systemSmall, .systemMedium, .systemLarge])
    }
}

struct AgentsWidget: Widget {
    var body: some WidgetConfiguration {
        pageWidget("deskdash.agents", "agents", Words.t("Agents"),
                   Words.t("Claude Code and Codex sessions: what needs you, what is working."))
    }
}

struct TokensWidget: Widget {
    var body: some WidgetConfiguration {
        pageWidget("deskdash.tokens", "tokens", Words.t("Tokens"),
                   Words.t("Tokens your agents used today, this week, and every day."))
    }
}

struct SystemWidget: Widget {
    var body: some WidgetConfiguration {
        pageWidget("deskdash.system", "system", Words.t("System"),
                   Words.t("This Mac's CPU, temperature, memory and storage."))
    }
}

struct MacsWidget: Widget {
    var body: some WidgetConfiguration {
        pageWidget("deskdash.macs", "macs", Words.t("Other Macs"),
                   Words.t("Your other Macs through a shared folder: online, load, agents, tokens today."))
    }
}

struct ClockWidget: Widget {
    var body: some WidgetConfiguration {
        pageWidget("deskdash.clock", "clock", Words.t("[widget] Clock"),
                   Words.t("The time, the weather, and the Mac's load."))
    }
}

struct MusicWidget: Widget {
    var body: some WidgetConfiguration {
        pageWidget("deskdash.music", "music", Words.t("Now Playing"),
                   Words.t("What Music or Spotify is playing."))
    }
}

/// The markets widget's settings: the symbols to show, or deskdash's own when left empty.
struct MarketSettings: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "deskdash markets"
    static let description = IntentDescription("Symbols such as AAPL, 2039.HK or BTC-USD, separated by commas.")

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
        if !symbols.isEmpty {
            e.markets = await Quotes.fetch(symbols)
            e.quoteNote = Quotes.note(symbols)
        }
        return e
    }

    /// Prices again every few minutes: stocks move slower than the feed, and each symbol is asked at most once a minute.
    func timeline(for configuration: MarketSettings, in context: Context) async -> Timeline<FeedEntry> {
        let e = await snapshot(for: configuration, in: context)
        return Timeline(entries: [e], policy: .after(Date() + 5 * 60))
    }
}

struct MarketsWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "deskdash.markets", intent: MarketSettings.self, provider: MarketsProvider()) { entry in
            FamilyPage(page: "markets", entry: entry)
                .containerBackground(for: .widget) { Palette.backdrop }
        }
        .configurationDisplayName(Words.t("Markets"))
        .description(Words.t("Stocks, funds or crypto you choose (right-click → Edit), or deskdash's Hyperliquid prices."))
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge])
    }
}

// MARK: the bundle

#if !SNAPSHOT && !WIDGET_PREVIEW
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
