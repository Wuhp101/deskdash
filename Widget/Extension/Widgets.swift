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

/// The dashboard's own pages in its order, a minute each, as the dock screen turns them. The page follows the clock
/// (minutes since 1970), so a fresh timeline after each reload carries on the same turn rather than starting over.
struct RotationProvider: TimelineProvider {
    static let seconds: TimeInterval = 60
    static let drawn: Set<String> = ["clock", "music", "photos", "agents", "limits", "tokens", "system", "markets"]

    static func pages(_ feed: WidgetFeed?) -> [String] {
        let pages = (feed?.pages ?? []).filter { drawn.contains($0) }
        return pages.isEmpty ? ["clock"] : pages
    }

    /// The page at `date`: a minute each, counted from the last turn by hand (`Turn`).
    static func page(at date: Date, of pages: [String]) -> String {
        pages[Turn.index(at: date, count: pages.count)]
    }

    func placeholder(in context: Context) -> FeedEntry {
        FeedEntry(date: Date(), feed: .demo(Date()), page: "clock")
    }

    func getSnapshot(in context: Context, completion: @escaping (FeedEntry) -> Void) {
        var e = FeedSource.entry(preview: context.isPreview)
        e.page = Self.page(at: e.date, of: Self.pages(e.feed))
        completion(e)
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<FeedEntry>) -> Void) {
        let now = Date()
        let base = FeedSource.entry(at: now)
        let pages = Self.pages(base.feed)
        let dates = [now] + Turn.boundaries(after: now, count: 9)
        let entries = dates.map { date -> FeedEntry in
            var e = FeedEntry(date: date, feed: base.feed, cover: base.cover, photo: base.photo)
            e.page = Self.page(at: date, of: pages)
            return e
        }
        completion(Timeline(entries: entries, policy: .after(now + 10 * Self.seconds)))
    }
}

/// The widget's left half goes back a page, its right half on: the dock screen's click and arrow keys.
struct TurnButtons: View {
    var body: some View {
        HStack(spacing: 0) {
            Button(intent: TurnPage(step: -1)) { Color.clear.contentShape(Rectangle()) }
            Button(intent: TurnPage(step: 1)) { Color.clear.contentShape(Rectangle()) }
        }
        .buttonStyle(.plain)
    }
}

/// Which page of how many, as small dots in the bottom margin.
struct PageDots: View {
    let entry: FeedEntry

    var body: some View {
        let pages = RotationProvider.pages(entry.feed)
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
        StaticConfiguration(kind: "deskdash.rotate", provider: RotationProvider()) { entry in
            FamilyPage(page: entry.page ?? "clock", entry: entry)
                .overlay { TurnButtons() }
                .overlay(alignment: .bottom) { PageDots(entry: entry) }
                .containerBackground(for: .widget) { PageBackground(entry: entry, page: entry.page ?? "clock") }
                .transition(.push(from: .trailing))
        }
        .configurationDisplayName(Words.t("deskdash", "deskdash 輪播"))
        .description(Words.t("The dashboard's pages, a minute each, as on the dock screen.",
                             "和擴充螢幕一樣輪流顯示各頁，每頁一分鐘。"))
        .supportedFamilies([.systemMedium, .systemLarge, .systemExtraLarge])
    }
}

// MARK: the pages

struct LimitsWidget: Widget {
    var body: some WidgetConfiguration {
        pageWidget("deskdash.limits", "limits", Words.t("Claude limits", "Claude 額度"),
                   Words.t("What is left of your plan's limits.", "方案額度還剩多少，什麼時候重置。"),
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

struct MarketsWidget: Widget {
    var body: some WidgetConfiguration {
        pageWidget("deskdash.markets", "markets", Words.t("Markets", "市場"),
                   Words.t("Hyperliquid prices with the last day's moves.", "Hyperliquid 報價和一天的走勢。"))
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
    }
}
