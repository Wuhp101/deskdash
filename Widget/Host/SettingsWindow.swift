import AppKit
import Photos
import ServiceManagement
import SwiftUI
import WidgetKit

// The settings window (docs/settings-redesign.md): five sections in a sidebar, as macOS's own System Settings has
// them, in a window that can be made larger. Overview shows this Mac's widgets as they draw now and one line for each
// thing that has to work (the feeder, the limits, the weather, the photos, the other Macs), with a button where a line
// can be fixed. Every other section opens with a picture of the widgets its settings change, drawn by the widgets' own
// views (Widget/Extension, compiled into the app with -D WIDGET_PREVIEW) from this Mac's feed.
//
// `model.tab` is still the page shown ("pages", "weather"...), as deskdash-widgets://settings/<tab> names it; the
// section is the one that holds it.

enum Studio {
    static let accent = Color(red: 0.025, green: 0.47, blue: 0.46)
}

struct SettingsSection: Identifiable {
    let id: String
    let title: String
    let symbol: String
    let tabs: [String]
}

struct SettingsView: View {
    @ObservedObject var model: SettingsModel

    /// Every page, by the id deskdash-widgets://settings/<tab> uses, with its title.
    static var tabs: [(id: String, title: String)] { [
        ("overview", t("Overview")),
        ("pages", t("Pages")), ("boards", t("Boards")),
        ("weather", t("Clock & Weather")), ("photos", t("Photos")), ("agents", t("Agents")), ("meters", t("Limits")),
        ("tokens", t("Tokens")),
        ("macs", t("Macs")), ("iphone", t("iPhone")), ("general", t("General")),
    ] }

    static var sections: [SettingsSection] { [
        SettingsSection(id: "overview", title: t("Overview"), symbol: "square.grid.2x2", tabs: ["overview"]),
        SettingsSection(id: "widgets", title: t("Widgets"), symbol: "rectangle.3.group", tabs: ["pages", "boards"]),
        SettingsSection(id: "sources", title: t("Sources"), symbol: "antenna.radiowaves.left.and.right",
                        tabs: ["weather", "photos", "agents", "meters", "tokens"]),
        SettingsSection(id: "macs", title: t("Other Macs"), symbol: "laptopcomputer", tabs: ["macs", "iphone"]),
        SettingsSection(id: "general", title: t("General"), symbol: "gearshape", tabs: ["general"]),
    ] }

    /// A page's id from a link, the pages S3 folded into others included ("markets" is in Pages now).
    static func tab(_ id: String) -> String? {
        let id = id == "markets" ? "pages" : id
        return tabs.contains { $0.id == id } ? id : nil
    }

    static func section(of tab: String) -> SettingsSection {
        sections.first { $0.tabs.contains(tab) } ?? sections[0]
    }

    var body: some View {
        NavigationSplitView {
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    Label {
                        Text(Words.t("[brand] DeskDash"))
                    } icon: {
                        Image(nsImage: NSApp.applicationIconImage)
                            .resizable().scaledToFit().frame(width: 32, height: 32)
                    }
                        .font(.system(size: 18, weight: .bold, design: .rounded))
                        .padding(.horizontal, 10).padding(.vertical, 12)
                    ForEach(Self.sections) { section in
                        let active = section.tabs.contains(model.tab)
                        Button {
                            if !active { model.tab = model.lastTab[section.id] ?? section.tabs[0] }
                        } label: {
                            HStack(spacing: 9) {
                                Image(systemName: section.symbol).frame(width: 20)
                                Text(section.title).lineLimit(1).minimumScaleFactor(0.8)
                            }
                            .font(.system(size: 14, weight: active ? .semibold : .regular))
                            .foregroundStyle(active ? Color.white : .primary)
                            .padding(.horizontal, 10).frame(maxWidth: .infinity, minHeight: 38, alignment: .leading)
                            .background(active ? Studio.accent : Color.clear, in: RoundedRectangle(cornerRadius: 11))
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 10)
            }
            .navigationSplitViewColumnWidth(min: 160, ideal: 180, max: 240)
        } detail: {
            SectionView(model: model, section: Self.section(of: model.tab))
        }
        .fontDesign(.rounded)
        .tint(Studio.accent)
        .frame(minWidth: 800, idealWidth: 920, minHeight: 600, idealHeight: 700)
    }
}

/// One section: its pages as segments when it has more than one, the picture of the widgets they change, the settings.
struct SectionView: View {
    @ObservedObject var model: SettingsModel
    let section: SettingsSection

    var body: some View {
        let titles = SettingsView.tabs.filter { section.tabs.contains($0.id) }
        VStack(alignment: .leading, spacing: 12) {
            if section.id != "overview" {
                HStack(spacing: 12) {
                    Text(section.title)
                        .font(.system(size: 22, weight: .bold, design: .rounded))
                        .padding(.leading, 4).fixedSize()
                    Spacer(minLength: 0)
                    if section.tabs.count > 1 {
                        TabBar(tabs: titles, selection: Binding(get: { model.tab },
                            set: { model.tab = $0; model.lastTab[section.id] = $0 }))
                    }
                }
            }
            if section.id != "overview" { PreviewStrip(tab: model.tab, pages: model.pages) }
            Group {
                switch model.tab {
                case "overview": OverviewPage(model: model)
                case "general": GeneralTab(model: model)
                case "weather": WeatherTab(model: model)
                case "photos": PhotosTab(model: model)
                case "agents": AgentsTab(model: model)
                case "meters": LimitsTab(model: model)
                case "tokens": TokensTab(model: model)
                case "boards": BoardsTab()
                case "macs": MacsTab(model: model)
                case "iphone": PhoneTab(model: model)
                default: PagesTab(model: model)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .top)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        // A page's list would otherwise ask for the height of all its rows, and push the window's top off its edge.
        .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
        .navigationTitle(section.title)
    }
}

// MARK: the widgets, drawn in the app

/// The feed the widgets draw from, read again when deskdash writes it, with the sample one where there is none yet.
/// Pictures of the widgets are drawn once per feed (ImageRenderer), not live: nothing in the window moves on its own.
@MainActor
final class PreviewFeed: ObservableObject {
    static let shared = PreviewFeed()

    @Published private(set) var entry: FeedEntry
    /// No feed on this Mac yet: the pictures show sample numbers, and say so.
    @Published private(set) var sample: Bool
    private var stamp: Date?
    private var cache: [String: NSImage] = [:]

    init() {
        let now = Date()
        entry = FeedEntry(date: now, feed: .demo(now))
        sample = true
        load()
    }

    /// Reads the feed if deskdash wrote it since the last read.
    func load() {
        let file = WidgetFeed.directory.appendingPathComponent(WidgetFeed.fileName)
        let modified = (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
        guard modified != stamp || modified == nil && !sample else { return }
        stamp = modified
        let now = Date()
        // Not FeedSource.entry: it switches the words to the feed's language, and the app keeps its own.
        if let feed = WidgetFeed.read() {
            let dir = WidgetFeed.directory
            func image(_ name: String?) -> NSImage? { name.flatMap { NSImage(contentsOf: dir.appendingPathComponent($0)) } }
            entry = FeedEntry(date: now, feed: feed, cover: image(feed.track?.cover), photo: image(feed.photo?.file))
            sample = false
        } else {
            entry = FeedEntry(date: now, feed: .demo(now))
            sample = true
        }
        cache = [:]
    }

    /// The settings changed what a page draws (pages, meters, boards): draw them again.
    func redraw() {
        cache = [:]
        objectWillChange.send()
    }

    /// A page as a widget of `family` draws it, or a Board widget showing `board`, at twice the points for the screen.
    func picture(_ page: String, _ family: WidgetFamily, board: String? = nil) -> NSImage? {
        let key = "\(page)/\(family)/\(board ?? "")"
        if let image = cache[key] { return image }
        let size = Self.points(family)
        let view: AnyView
        if page == "board" {
            let boardSize = BoardSize(family)
            let b = WidgetBoards.read().board(board, for: boardSize)
            let quotes = BoardQuotes.local(BoardQuotes.symbols(b), entry.feed?.markets ?? [], exact: true)
            let e = BoardEntry(date: entry.date, base: entry, board: b, quotes: quotes, meters: BoardMeter.all(entry.feed, at: entry.date))
            view = AnyView(BoardView(entry: e, size: boardSize)
                .frame(width: size.width, height: size.height)
                .clipped()
                .background(Palette.backdrop))
        } else {
            view = AnyView(PageView(page: page, entry: entry, family: family)
                .padding(page == "photos" ? 14 : 16)
                .frame(width: size.width, height: size.height)
                .clipped()
                .background(PageBackground(entry: entry, page: page)))
        }
        let renderer = ImageRenderer(content: view
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .environment(\.colorScheme, .dark))
        renderer.scale = 2
        let image = renderer.nsImage
        cache[key] = image
        return image
    }

    /// The sizes macOS gives desktop widgets, in points.
    static func points(_ family: WidgetFamily) -> CGSize {
        switch family {
        case .systemMedium: CGSize(width: 344, height: 164)
        case .systemLarge: CGSize(width: 344, height: 344)
        case .systemExtraLarge: CGSize(width: 704, height: 344)
        default: CGSize(width: 164, height: 164)
        }
    }
}

/// One widget's picture at `scale` of its size on the desktop.
struct WidgetPicture: View {
    @ObservedObject var feed = PreviewFeed.shared
    let page: String
    let family: WidgetFamily
    var board: String?
    var scale: CGFloat = 0.5

    var body: some View {
        let size = PreviewFeed.points(family)
        Group {
            if let image = feed.picture(page, family, board: board) {
                Image(nsImage: image).resizable().interpolation(.high)
            } else {
                RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color.secondary.opacity(0.2))
            }
        }
        .frame(width: size.width * scale, height: size.height * scale)
        .shadow(color: .black.opacity(0.25), radius: 3, y: 1)
    }
}

/// The top of a section: the widgets its settings change, as they draw now.
struct PreviewStrip: View {
    let tab: String
    let pages: WidgetPages
    @ObservedObject private var feed = PreviewFeed.shared

    /// What each page of the settings changes, and what to say under it.
    private var shown: (widgets: [(String, WidgetFamily)], note: String)? {
        switch tab {
        case "weather": return ([("clock", .systemSmall), ("clock", .systemMedium)], t("The clock and the weather."))
        case "photos": return ([("photos", .systemSmall), ("photos", .systemMedium)], t("The photos widget."))
        case "agents": return ([("agents", .systemSmall), ("agents", .systemMedium)], t("The agents widget."))
        case "tokens": return ([("tokens", .systemSmall), ("tokens", .systemMedium)], t("The tokens widget."))
        case "meters": return ([("limits", .systemSmall), ("limits", .systemMedium)], t("The limits widget."))
        case "macs": return ([("macs", .systemSmall), ("macs", .systemMedium)], t("The Other Macs widget."))
        default: return nil  // General changes no picture; Pages is pictures itself, Boards draws its own, larger
        }
    }

    var body: some View {
        if let shown {
            HStack(spacing: 18) {
                ForEach(Array(shown.widgets.enumerated()), id: \.offset) { _, w in
                    WidgetPicture(page: w.0, family: w.1, scale: 0.52)
                }
                VStack(alignment: .leading, spacing: 5) {
                    Text(shown.note).font(.headline).foregroundStyle(.white)
                    if feed.sample {
                        Text(t("Sample numbers: no data on this Mac yet."))
                            .font(.callout).foregroundStyle(Palette.secondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(14)
            .background(desktopBackground, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .onAppear { feed.load() }
            .onReceive(Timer.publish(every: 15, on: .main, in: .common).autoconnect()) { _ in feed.load() }
        }
    }
}

/// A quiet desktop colour behind the pictures, so the dark widgets read as they do on a desktop.
let desktopBackground = LinearGradient(colors: [Color(red: 0.08, green: 0.18, blue: 0.25), Color(red: 0.11, green: 0.36, blue: 0.38)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing)

/// Lays its views out in rows, as wide as there is room, top-aligned.
struct FlowLayout: Layout {
    var spacing: CGFloat = 10

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let rows = arrange(proposal.width ?? .infinity, subviews)
        let width = rows.map { $0.width }.max() ?? 0
        let height = rows.map(\.height).reduce(0, +) + spacing * CGFloat(max(0, rows.count - 1))
        return CGSize(width: proposal.width ?? width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for row in arrange(bounds.width, subviews) {
            var x = bounds.minX
            for i in row.items {
                let size = subviews[i].sizeThatFits(.unspecified)
                subviews[i].place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }

    private struct Row { var items: [Int] = []; var width: CGFloat = 0; var height: CGFloat = 0 }

    private func arrange(_ width: CGFloat, _ subviews: Subviews) -> [Row] {
        var rows: [Row] = [Row()]
        for i in subviews.indices {
            let size = subviews[i].sizeThatFits(.unspecified)
            if !rows[rows.count - 1].items.isEmpty, rows[rows.count - 1].width + spacing + size.width > width { rows.append(Row()) }
            var row = rows[rows.count - 1]
            row.width += (row.items.isEmpty ? 0 : spacing) + size.width
            row.height = max(row.height, size.height)
            row.items.append(i)
            rows[rows.count - 1] = row
        }
        return rows.filter { !$0.items.isEmpty }
    }
}

// MARK: Overview

/// A widget on this Mac's desktop, as WidgetKit lists them: its kind's page and its size.
struct PlacedWidget: Hashable {
    var page: String
    var family: WidgetFamily
    var board: String?

    /// What WidgetKit says is on the desktops, as pictures: a rotating widget shows its first page, a Board widget
    /// its board.
    static func from(_ infos: [WidgetInfo], pages: WidgetPages) -> [PlacedWidget] {
        infos.compactMap { info in
            let page: String
            var board: String?
            switch info.kind {
            case "deskdash.rotate": page = pages.shown.first ?? "clock"
            case "deskdash.board":
                page = "board"
                board = info.widgetConfigurationIntent(of: BoardSettings.self)?.board?.id
            default:
                guard info.kind.hasPrefix("deskdash.") else { return nil }
                page = String(info.kind.split(separator: ".").last ?? "")
            }
            return PlacedWidget(page: page, family: info.family, board: board)
        }
        .sorted { ($0.family.rawValue, $0.page) < ($1.family.rawValue, $1.page) }
    }
}

@MainActor
final class OverviewModel: ObservableObject {
    static let shared = OverviewModel()

    /// nil until WidgetKit answers.
    @Published var placed: [PlacedWidget]?
    /// Set by the offscreen renders (Widget/welcome-snapshot.swift), which have no desktop to ask.
    nonisolated(unsafe) static var sample: [PlacedWidget]?

    func load(pages: WidgetPages) {
        if let sample = Self.sample { placed = sample; return }
        WidgetCenter.shared.getCurrentConfigurations { result in
            let infos = (try? result.get()) ?? []
            DispatchQueue.main.async { self.placed = PlacedWidget.from(infos, pages: pages) }
        }
    }
}

struct OverviewPage: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject private var overview = OverviewModel.shared
    @ObservedObject private var feed = PreviewFeed.shared
    @ObservedObject private var feeder = FeederService.shared

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                let rows = statusRows
                let issues = rows.filter { $0.level == .bad } + rows.filter { $0.level == .warn }
                wall
                VStack(alignment: .leading, spacing: 18) {
                    statusGroup(Words.t("Needs you"), issues, .orange)
                    statusGroup(Words.t("Working"), rows.filter { $0.level == .ok }, Studio.accent)
                    statusGroup(Words.t("[overview] Inactive"), rows.filter { $0.level == .off }, .secondary)
                }
                .accessibilityElement(children: .contain)
                .accessibilityLabel(Words.t("Status"))
            }
            .padding(.bottom, 8)
        }
        .onAppear {
            feed.load()
            feeder.refresh()
            overview.load(pages: model.pages)
        }
        .onReceive(Timer.publish(every: 15, on: .main, in: .common).autoconnect()) { _ in
            feed.load()
            feeder.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            overview.load(pages: model.pages)
        }
    }

    @ViewBuilder private func statusGroup(_ title: String, _ rows: [StatusRow], _ tint: Color) -> some View {
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(title).font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
                    Text("\(rows.count)").font(.caption.bold()).monospacedDigit()
                        .padding(.horizontal, 8).padding(.vertical, 2).background(tint.opacity(0.15), in: Capsule())
                }
                VStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.offset) { i, row in
                        if i > 0 { Divider().padding(.leading, 60) }
                        row
                    }
                }
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 16))
                .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(Color.primary.opacity(0.09)))
            }
        }
    }

    // MARK: the widgets on the desktop

    @ViewBuilder private var wall: some View {
        let placed = overview.placed ?? []
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(t("On this Mac's desktop")).font(.system(size: 23, weight: .bold, design: .rounded))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if feed.sample {
                    Text(t("Sample numbers: no data on this Mac yet.")).font(.callout).foregroundStyle(.secondary)
                }
            }
            Group {
                if placed.isEmpty {
                    HStack(spacing: 14) {
                        WidgetPicture(page: "clock", family: .systemSmall, scale: 0.5)
                        WidgetPicture(page: "limits", family: .systemSmall, scale: 0.5)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(overview.placed == nil ? t("Looking for the widgets on the desktop…")
                                 : t("No DeskDash widget on the desktop yet."))
                                .font(.callout.weight(.medium)).foregroundStyle(.white)
                            Text(t("Right-click the desktop → Edit Widgets, and look for DeskDash."))
                                .font(.footnote).foregroundStyle(.white.opacity(0.8))
                        }
                    }
                } else {
                    FlowLayout(spacing: 10) {
                        ForEach(Array(placed.prefix(16).enumerated()), id: \.offset) { _, w in
                            WidgetPicture(page: w.page, family: w.family, board: w.board, scale: 0.5)
                        }
                    }
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(desktopBackground, in: RoundedRectangle(cornerRadius: 19, style: .continuous))
        }
    }

    // MARK: the status lines

    private var statusRows: [StatusRow] {
        let feedData = feed.sample ? nil : feed.entry.feed
        let rows: [StatusRow?] = [
            feederRow,
            limitsRow("Claude", prefix: "claude", key: "claude", feed: feedData, always: true),
            limitsRow("ChatGPT（Codex）", prefix: "chatgpt", key: "codex", feed: feedData, always: false),
            weatherRow(feedData),
            photosRow,
        ]
        return rows.compactMap { $0 } + macsRows(feedData)
    }

    private var feederRow: StatusRow {
        let title = t("Background feeder")
        let age = feeder.lastFeed.map { Date().timeIntervalSince($0) }
        switch feeder.state {
        case .on, .script:
            guard let age, let last = feeder.lastFeed else {
                return StatusRow(level: .warn, symbol: "arrow.triangle.2.circlepath", title: title, detail: t("Starting…"))
            }
            if age > 15 * 60 {
                return StatusRow(level: .warn, symbol: "arrow.triangle.2.circlepath", title: title,
                                 detail: t("On, but the widgets' data is from %@", MacsTab.ago(last, Date())))
            }
            return StatusRow(level: .ok, symbol: "arrow.triangle.2.circlepath", title: title,
                             detail: t("Running · data updated %@", MacsTab.ago(last, Date())))
        case .needsApproval:
            return StatusRow(level: .warn, symbol: "arrow.triangle.2.circlepath", title: title,
                             detail: t("macOS asks you to allow it in Login Items."),
                             action: (t("Open Login Items"), { SMAppService.openSystemSettingsLoginItems() }))
        case .off:
            return StatusRow(level: .bad, symbol: "arrow.triangle.2.circlepath", title: title,
                             detail: t("Off: the widgets show only the clock."),
                             action: (t("Turn On"), { feeder.set(on: true) }))
        case .missing:
            return StatusRow(level: .bad, symbol: "arrow.triangle.2.circlepath", title: title,
                             detail: t("This copy of the app cannot start it."))
        }
    }

    /// A plan's limits: read, how long ago, or why not. `always`: shown even when nothing has been read.
    private func limitsRow(_ name: String, prefix: String, key: String, feed: WidgetFeed?, always: Bool) -> StatusRow? {
        let title = t("%@ limits", name)
        let open = (t("Settings"), { model.tab = "meters" })
        if (model.config.value("limits", key) as? String) == "" {
            return always ? StatusRow(level: .off, symbol: "gauge.with.dots.needle.33percent", title: title,
                                      detail: t("Not read: turned off."), action: open) : nil
        }
        let fromMeters = feed?.meters?.all.filter { $0.id.hasPrefix(prefix + "-") }.compactMap(\.updatedAt).max()
        let fromLimits = feed?.limits.filter { $0.kind == key }.map(\.updated).max()
        guard let read = [fromMeters, fromLimits].compactMap({ $0 }).max() else {
            return always ? StatusRow(level: .warn, symbol: "gauge.with.dots.needle.33percent", title: title,
                                      detail: t("Not read yet."), action: open) : nil
        }
        // Claude's are copied as it is used (the status line, or the desktop app's sessions), so an hour without is
        // worth a look; Codex's come only from its own sessions, and are just old when it has not been used.
        let old = Date().timeIntervalSince(read) > 3600
        return StatusRow(level: !old ? .ok : always ? .warn : .off, symbol: "gauge.with.dots.needle.33percent", title: title,
                         detail: t("[limits] Read %@", MacsTab.ago(read, Date())))
    }

    private func weatherRow(_ feed: WidgetFeed?) -> StatusRow {
        let title = t("Weather")
        guard !model.place.isEmpty else {
            return StatusRow(level: .off, symbol: "cloud.sun", title: title, detail: t("No place chosen."),
                             action: (t("Choose…"), { model.tab = "weather" }))
        }
        guard let weather = feed?.weather else {
            return StatusRow(level: .warn, symbol: "cloud.sun", title: title, detail: t("Not read yet."),
                             action: (t("Settings"), { model.tab = "weather" }))
        }
        let degrees = Int((model.config.value("weather", "fahrenheit") as? Bool == true ? weather.temperature * 9 / 5 + 32
                           : weather.temperature).rounded())
        return StatusRow(level: .ok, symbol: "cloud.sun", title: title, detail: "\(model.place) · \(degrees)°")
    }

    private var photosRow: StatusRow {
        let title = t("Photos")
        let album = model.config.value("photos", "album") as? String ?? ""
        let folder = model.config.value("photos", "folder") as? String ?? ""
        if album.isEmpty && folder.isEmpty {
            return StatusRow(level: .off, symbol: "photo", title: title, detail: t("None chosen."),
                             action: (t("Choose…"), { model.tab = "photos" }))
        }
        if !album.isEmpty, model.photosAccess == .denied || model.photosAccess == .restricted {
            return StatusRow(level: .bad, symbol: "photo", title: title, detail: t("Photos access is off for DeskDash."),
                             action: (t("Open System Settings"), {
                                 NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos")!)
                             }))
        }
        return StatusRow(level: .ok, symbol: "photo", title: title,
                         detail: album.isEmpty ? (folder as NSString).abbreviatingWithTildeInPath : t("Album “%@”", album))
    }

    private func macsRows(_ feed: WidgetFeed?) -> [StatusRow] {
        let folder = RemoteFolder.shared(model.config.value("share", "folder") as? String ?? "")
        guard !folder.isEmpty else {
            return [StatusRow(level: .off, symbol: "laptopcomputer", title: t("Other Macs"), detail: t("Not sharing."),
                              action: (t("Set Up…"), { model.tab = "macs" }))]
        }
        let macs = (feed?.remotes ?? []).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        guard !macs.isEmpty else {
            return [StatusRow(level: .off, symbol: "laptopcomputer", title: t("Other Macs"),
                              detail: t("No other Mac in the shared folder yet."), action: (t("Settings"), { model.tab = "macs" }))]
        }
        let now = Date()
        return macs.map { mac in
            let age = MacsTab.ago(mac.written, now)
            let late = mac.offline(at: now)
            let behind = MacsTab.behind(mac)
            let report = late ? (mac.reportDelayed(at: now) ? t("Delayed · %@", age) : t("Last report %@", age))
                              : t("Recent report") + " · " + age
            let version = behind ? " · " + t("Older build: update it on that Mac (%@)", MacsTab.buildText(mac.build)) : ""
            return StatusRow(level: behind || late ? .warn : .ok,
                             symbol: "laptopcomputer", title: mac.name, detail: report + version, mark: ReportMark(mac, at: now),
                             action: (t("Details"), { model.selectedDevice = DeviceLink(mac.id) }))
        }
    }
}

/// One line of Overview: a light, what it is, how it is, and a button where it can be put right.
struct StatusRow: View {
    enum Level { case ok, warn, bad, off }

    let level: Level
    let symbol: String
    let title: String
    let detail: String
    var mark: ReportMark? = nil
    var action: (title: String, run: () -> Void)?

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let mark { mark.icon(20) }
                else { Image(systemName: symbol).font(.system(size: 16, weight: .medium)) }
            }.foregroundStyle(color)
                .frame(width: 34, height: 34)
                .background(color.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 14, weight: .semibold))
                Text(detail).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
            Spacer(minLength: 8)
            if let action {
                if level == .bad {
                    Button(action.title, action: action.run).buttonStyle(.borderedProminent)
                } else {
                    Button(action.title, action: action.run).buttonStyle(.bordered)
                }
            } else {
                Image(systemName: level == .ok ? "checkmark.circle.fill" : level == .off ? "minus.circle" : "exclamationmark.circle.fill")
                    .font(.title3).foregroundStyle(color)
                    .accessibilityLabel(level == .ok ? t("Working") : level == .off ? t("Off") : t("Needs you"))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
    }

    private var color: Color {
        switch level {
        case .ok: Studio.accent
        case .warn: .orange
        case .bad: .red
        case .off: .secondary
        }
    }
}
