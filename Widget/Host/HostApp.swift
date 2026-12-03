import AppKit
import Photos
import SwiftUI
import WidgetKit

// deskdash Widgets.app: carries the widget extension (macOS loads widgets from an app), and is the widgets' settings:
// the rotating widgets' pages (which, in which order), and what deskdash gathers for them on this Mac (the weather's
// place, the photos, the language...), which it writes to deskdash's own config (~/.config/deskdash/config.json, read
// again by `deskdash widgets` as it changes). A widget's own Edit sheet keeps what belongs to one widget: whether it
// turns by itself, how fast, its market symbols. The rotating widget's gear opens this window
// (deskdash-widgets://settings). `deskdash-widgets reload` asks the widgets to read their data again now.

#if !SNAPSHOT
@main
#endif
enum Main {
    static func main() {
        if CommandLine.arguments.dropFirst().first == "reload" {
            WidgetCenter.shared.reloadAllTimelines()
            FeederService.yieldToScript()  // after scripts/build-widget.sh installs: its LaunchAgent runs the feeder
            RunLoop.main.run(until: Date() + 0.5)  // let the request reach the widget service before exiting
            exit(0)
        }
        Words.use(ConfigFile.load().root["language"] as? String ?? "")
        HostApp.main()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        WidgetCenter.shared.reloadAllTimelines()
        FeederService.shared.start()  // the feeder at login, registered on the first run (FeederService.swift)
        NSApp.activate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

struct HostApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup("deskdash") {
            RootView()  // the welcome on a first run (Welcome.swift), the tabs after
        }
        .windowResizability(.contentSize)
        .handlesExternalEvents(matching: ["settings", "welcome"])
    }
}

/// The app's words (Sources/deskdash/Words.swift, tables in Widget/Words): in config's `language`, else macOS's.
func t(_ key: String) -> String { Words.t(key) }

/// A sentence with values in it: the key is a format ("Move %@ up"), as are its translations.
func t(_ key: String, _ values: Any...) -> String { Words.format(key, values) }

// MARK: the settings

/// deskdash's config file for this Mac, edited key by key: what is not shown here (or set by hand) is kept.
struct ConfigFile {
    static let url = URL(fileURLWithPath: WidgetFeed.home + "/.config/deskdash/config.json")

    var root: [String: Any]

    static func load() -> ConfigFile {
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return ConfigFile(root: [:]) }
        // JSON5's comments and trailing commas, as deskdash allows them, taken out for JSONSerialization.
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false).map { line -> String in
            var out = "", inString = false, escaped = false, prev: Character = " "
            for c in line {
                if !inString, prev == "/", c == "/" { out.removeLast(); break }
                if c == "\"", !escaped { inString.toggle() }
                escaped = c == "\\" && !escaped
                out.append(c)
                prev = c
            }
            return out
        }
        let cleaned = lines.joined(separator: "\n")
            .replacingOccurrences(of: #",(\s*[}\]])"#, with: "$1", options: .regularExpression)
        let root = (try? JSONSerialization.jsonObject(with: Data(cleaned.utf8))) as? [String: Any] ?? [:]
        return ConfigFile(root: root)
    }

    func value(_ section: String, _ key: String) -> Any? { (root[section] as? [String: Any])?[key] }

    mutating func set(_ section: String, _ key: String, _ value: Any?) {
        var part = root[section] as? [String: Any] ?? [:]
        part[key] = value
        root[section] = part.isEmpty ? nil : part
    }

    func save() {
        guard let data = try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys]) else { return }
        try? FileManager.default.createDirectory(at: Self.url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: Self.url, options: .atomic)
    }
}

/// A result of Open-Meteo's city search (free, no key), as deskdash's own Settings uses it.
struct Place: Identifiable, Decodable {
    let id: Int
    let name: String
    let latitude: Double
    let longitude: Double
    let admin1: String?
    let country: String?
    let timezone: String?

    var title: String {
        var parts: [String] = []
        for part in [name, admin1, country].compactMap({ $0 }) where !part.isEmpty && !parts.contains(part) { parts.append(part) }
        return parts.joined(separator: ", ")
    }
}

final class SettingsModel: ObservableObject {
    @Published var pages = WidgetPages.read()
    @Published var config = ConfigFile.load()
    @Published var tab = "pages"
    @Published var query = ""
    @Published var places: [Place] = []
    @Published var searching = false
    @Published var albums: [String] = []
    @Published var photosAccess = PHPhotoLibrary.authorizationStatus(for: .readWrite)

    // MARK: pages

    func isOn(_ page: String) -> Bool { !pages.off.contains(page) }

    func set(_ page: String, on: Bool) {
        pages.off.removeAll { $0 == page }
        if !on { pages.off.append(page) }
        savePages()
    }

    func move(from source: IndexSet, to destination: Int) {
        pages.order.move(fromOffsets: source, toOffset: destination)
        savePages()
    }

    /// One place up (-1) or down (+1), for when dragging is awkward.
    func step(_ page: String, _ by: Int) {
        guard let i = pages.order.firstIndex(of: page), pages.order.indices.contains(i + by) else { return }
        pages.order.swapAt(i, i + by)
        savePages()
    }

    func all(_ on: Bool) {
        pages.off = on ? [] : WidgetPages.all
        savePages()
    }

    /// The dashboard's own order again; which pages are ticked stays as it is.
    func resetOrder() {
        pages.order = WidgetPages.all
        savePages()
    }

    func savePages() {
        try? pages.write()
        WidgetCenter.shared.reloadAllTimelines()
    }

    // MARK: config

    /// A config value as a binding: set, it is written at once, and deskdash reads it within two seconds.
    func binding<T>(_ section: String, _ key: String, _ fallback: T) -> Binding<T> {
        Binding(get: { self.config.value(section, key) as? T ?? fallback },
                set: { self.config.set(section, key, $0); self.config.save(); self.objectWillChange.send() })
    }

    var language: Binding<String> {
        Binding(get: { self.config.root["language"] as? String ?? "" },
                set: {
                    self.config.root["language"] = $0.isEmpty ? nil : $0
                    self.config.save()
                    Words.use($0)  // the app's own words too (RootView draws everything again)
                    self.objectWillChange.send()
                })
    }

    func search() {
        let name = query.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        searching = true
        Task { @MainActor in
            struct Response: Decodable { let results: [Place]? }
            var url = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search")!
            url.queryItems = [URLQueryItem(name: "name", value: name), URLQueryItem(name: "count", value: "8"),
                              URLQueryItem(name: "language", value: Locale.Language(identifier: Words.language).languageCode?.identifier ?? "en"),
                              URLQueryItem(name: "format", value: "json")]
            let found = await (try? URLSession.shared.data(from: url.url!))
                .flatMap { try? JSONDecoder().decode(Response.self, from: $0.0) }
            places = found?.results ?? []
            searching = false
        }
    }

    func choose(_ place: Place) {
        let followed = clockFollowsPlace || config.value("clock", "timeZone") == nil
        config.set("weather", "place", place.name)
        config.set("weather", "latitude", place.latitude)
        config.set("weather", "longitude", place.longitude)
        config.set("weather", "timeZone", place.timezone ?? "")
        if followed { config.set("clock", "timeZone", place.timezone ?? "") }
        config.save()
        places = []
        query = ""
        objectWillChange.send()
    }

    var place: String { config.value("weather", "place") as? String ?? "" }

    var clockFollowsPlace: Bool {
        let zone = config.value("clock", "timeZone") as? String ?? ""
        return !zone.isEmpty && zone == config.value("weather", "timeZone") as? String
    }

    func setClockFollowsPlace(_ on: Bool) {
        config.set("clock", "timeZone", on ? (config.value("weather", "timeZone") as? String ?? "") : "")
        config.save()
        objectWillChange.send()
    }

    /// A path setting on (its default) or off (""): what deskdash reads for limits and tokens.
    func pathBinding(_ section: String, _ key: String) -> Binding<Bool> {
        Binding(get: { (self.config.value(section, key) as? String) != "" },
                set: { self.config.set(section, key, $0 ? nil : ""); self.config.save(); self.objectWillChange.send() })
    }

    // MARK: photos

    func loadAlbums() {
        let read = { [weak self] in
            var names: [String] = []
            for type in [PHAssetCollectionType.album, .smartAlbum] {
                PHAssetCollection.fetchAssetCollections(with: type, subtype: .any, options: nil).enumerateObjects { album, _, _ in
                    if let title = album.localizedTitle, !names.contains(title) { names.append(title) }
                }
            }
            DispatchQueue.main.async { self?.albums = names }
        }
        if photosAccess == .authorized || photosAccess == .limited { return read() }
        PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
            DispatchQueue.main.async {
                self.photosAccess = status
                if status == .authorized || status == .limited { read() }
            }
        }
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        config.set("photos", "folder", url.path)
        config.set("photos", "album", "")
        config.save()
        objectWillChange.send()
    }
}

// MARK: the window

struct SettingsView: View {
    @ObservedObject var model: SettingsModel

    static var tabs: [(id: String, title: String)] { [
        ("pages", t("Pages")), ("general", t("General")), ("weather", t("Clock & Weather")),
        ("photos", t("Photos")), ("markets", t("Markets")), ("agents", t("Agents & Limits")),
        ("meters", t("Meters")),
        ("boards", t("Boards")),
        ("macs", t("Macs")),
    ] }

    var body: some View {
        // A row of segments rather than a TabView: in a window's toolbar, macOS folds a TabView's tabs out of sight.
        VStack(spacing: 14) {
            TabBar(tabs: Self.tabs, selection: $model.tab)
            Group {
                switch model.tab {
                case "general": GeneralTab(model: model)
                case "weather": WeatherTab(model: model)
                case "photos": PhotosTab(model: model)
                case "markets": MarketsTab(model: model)
                case "agents": AgentsTab(model: model)
                case "meters": MetersTab()
                case "boards": BoardsTab()
                case "macs": MacsTab(model: model)
                default: PagesTab(model: model)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .padding(18)
        .frame(width: 620, height: 560)
    }
}

/// The window's tabs: a row of segments, each as wide as its title, that always fits the window. The first size of
/// type at which the whole row fits is the one drawn, so a language with longer titles gets smaller ones, all alike.
/// (It was a segmented Picker, which sizes itself: with nine tabs it sometimes gave every segment the widest one's
/// width, and the row ran off both sides of the window, the first and last tabs out of reach.)
struct TabBar: View {
    let tabs: [(id: String, title: String)]
    @Binding var selection: String

    var body: some View {
        ViewThatFits(in: .horizontal) {
            row(13)
            row(12)
            row(11)
            row(10)
            row(10, squeeze: true)
        }
        .frame(maxWidth: .infinity)
    }

    private func row(_ size: CGFloat, squeeze: Bool = false) -> some View {
        HStack(spacing: 2) {
            ForEach(tabs, id: \.id) { tab in
                let on = tab.id == selection
                Button { selection = tab.id } label: {
                    Text(tab.title)
                        .font(.system(size: size, weight: .medium))
                        .foregroundStyle(on ? Color.white : Color.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(squeeze ? 0.6 : 1)
                        .padding(.horizontal, squeeze ? 4 : size * 0.7)
                        .frame(height: 24)
                        .background(on ? Color.accentColor : Color.clear,
                                    in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(2)
        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .fixedSize(horizontal: !squeeze, vertical: true)
    }
}

struct Note: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

struct PagesTab: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(t("Turn pages by themselves")).font(.headline)
                    Text(t("Off, every rotating widget holds the page it shows; a click still turns it."))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Spacer()
                Toggle(t("Turn pages by themselves"), isOn: Binding(
                    get: { model.pages.paused != true },
                    set: { model.pages.paused = $0 ? nil : true; model.savePages() }))
                    .toggleStyle(.switch)
                    .labelsHidden()
            }
            Divider()
            Note(t("Tick the pages the rotating widgets show, and drag them into order (or use the arrows). Changes apply at once."))
            HStack {
                Button(t("Select All")) { model.all(true) }
                Button(t("Select None")) { model.all(false) }
                Spacer()
                Button(t("Default Order")) { model.resetOrder() }
            }
            List {
                ForEach(model.pages.order, id: \.self) { page in
                    HStack {
                        Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary)
                        Toggle(WidgetPages.name(page), isOn: Binding(
                            get: { model.isOn(page) }, set: { model.set(page, on: $0) }))
                        Spacer()
                        Button { model.step(page, -1) } label: { Image(systemName: "chevron.up") }
                            .disabled(page == model.pages.order.first)
                            .help(t("Move up"))
                            .accessibilityLabel(t("Move %@ up", WidgetPages.name(page)))
                        Button { model.step(page, 1) } label: { Image(systemName: "chevron.down") }
                            .disabled(page == model.pages.order.last)
                            .help(t("Move down"))
                            .accessibilityLabel(t("Move %@ down", WidgetPages.name(page)))
                    }
                    .buttonStyle(.borderless)
                    .padding(.vertical, 2)
                }
                .onMove { model.move(from: $0, to: $1) }
            }
            .listStyle(.bordered(alternatesRowBackgrounds: true))
            if model.pages.shown.isEmpty {
                Note(t("With none ticked, the widgets show the clock."))
            }
            Note(t("Whether a widget turns by itself, how long each page stays, and its own market symbols: right-click the widget → Edit."))
        }
        .padding(8)
    }
}

struct GeneralTab: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            Picker(t("Language"), selection: model.language) {
                Text(t("Same as macOS")).tag("")
                // Every language there is a table for (Widget/Words), each by its own name.
                ForEach(Words.available, id: \.self) { Text(Words.name(of: $0)).tag($0) }
            }
            Toggle(t("24-hour clock"), isOn: model.binding("clock", "use24h", true))
            FeederSection()
            WelcomeAgainSection()
            Section {
                Note(t("These are deskdash's settings on this Mac, apart from the dock screen's. deskdash never keeps the "
                       + "screen awake or plays sounds here: the Mac's own settings decide."))
                Button(t("Show the config file")) {
                    NSWorkspace.shared.activateFileViewerSelecting([ConfigFile.url])
                }
            }
        }
        .formStyle(.grouped)
    }
}

struct WeatherTab: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            Section(t("Place")) {
                LabeledContent(t("Now"), value: model.place.isEmpty ? t("None") : model.place)
                HStack {
                    TextField(t("Search for a city"), text: $model.query).onSubmit { model.search() }
                    Button(t("Search")) { model.search() }.disabled(model.searching)
                }
                ForEach(model.places) { place in
                    Button(place.title) { model.choose(place) }.buttonStyle(.link)
                }
            }
            Section(t("Clock")) {
                Picker(t("Time zone"), selection: Binding(get: { model.clockFollowsPlace },
                                                               set: { model.setClockFollowsPlace($0) })) {
                    Text(t("This Mac's")).tag(false)
                    Text(t("The place's")).tag(true)
                }
                .pickerStyle(.segmented)
            }
            Section(t("Weather")) {
                Picker(t("Temperature"), selection: model.binding("weather", "fahrenheit", false)) {
                    Text("°C").tag(false)
                    Text("°F").tag(true)
                }
                .pickerStyle(.segmented)
            }
        }
        .formStyle(.grouped)
    }
}

struct PhotosTab: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        let album = model.config.value("photos", "album") as? String ?? ""
        let folder = model.config.value("photos", "folder") as? String ?? ""
        Form {
            Section(t("Pictures from")) {
                Picker(t("Album in Photos"), selection: Binding(
                    get: { album },
                    set: { model.config.set("photos", "album", $0); model.config.save(); model.objectWillChange.send() })) {
                    Text(t("[off] None")).tag("")
                    ForEach(model.albums.contains(album) || album.isEmpty ? model.albums : [album] + model.albums, id: \.self) {
                        Text($0).tag($0)
                    }
                }
                if model.photosAccess == .denied || model.photosAccess == .restricted {
                    Note(t("Photos access is off for deskdash Widgets: System Settings → Privacy & Security → Photos."))
                }
                LabeledContent(t("Or a folder")) {
                    HStack {
                        Text(folder.isEmpty ? t("None") : (folder as NSString).abbreviatingWithTildeInPath)
                            .foregroundStyle(.secondary)
                        Button(t("Choose…")) { model.chooseFolder() }
                    }
                }
                Note(t("An album, if one is chosen, comes first."))
            }
            Section(t("Showing them")) {
                Picker(t("New picture every"), selection: model.binding("photos", "widgetMinutes", 5.0)) {
                    ForEach([1.0, 2, 5, 10, 30, 60], id: \.self) { Text(t("%@ min", Int($0))).tag($0) }
                }
                Toggle(t("Shuffle"), isOn: model.binding("photos", "shuffle", true))
            }
        }
        .formStyle(.grouped)
        .onAppear { model.loadAlbums() }
    }
}

struct MarketsTab: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            Section(t("Symbols")) {
                TextField(t("e.g. 2039.HK, AAPL, 0050.TW, BTC-USD"),
                          text: Binding(get: { model.pages.symbols ?? "" },
                                        set: { model.pages.symbols = $0; model.savePages() }))
                Note(t("As Yahoo Finance writes them, separated by commas: Hong Kong 2039.HK, Taiwan 2330.TW, US AAPL, crypto "
                       + "BTC-USD. For the Markets widgets and markets pages whose own Edit leaves the symbols empty. "
                       + "Left empty here too, they show deskdash's Hyperliquid crypto prices."))
            }
        }
        .formStyle(.grouped)
    }
}

struct AgentsTab: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            Section(t("Agents")) {
                Toggle(t("List idle sessions where there is room"),
                       isOn: Binding(get: { model.pages.showIdle ?? true },
                                     set: { model.pages.showIdle = $0; model.savePages() }))
                Picker(t("Leave out idle ones after"), selection: model.binding("agents", "maxIdleHours", 12.0)) {
                    ForEach([1.0, 3, 6, 12, 24, 72], id: \.self) { Text(t("%@ h", Int($0))).tag($0) }
                }
                Picker(t("A finished one shows DONE for"), selection: model.binding("agents", "doneMinutes", 15.0)) {
                    ForEach([5.0, 15, 30, 60], id: \.self) { Text(t("%@ min", Int($0))).tag($0) }
                }
            }
            Section(t("Plan limits")) {
                Toggle("Claude", isOn: model.pathBinding("limits", "claude"))
                Toggle("ChatGPT（Codex）", isOn: model.pathBinding("limits", "codex"))
            }
            Section(t("Tokens counted")) {
                Toggle("Claude Code", isOn: model.pathBinding("tokens", "claude"))
                Toggle("Codex", isOn: model.pathBinding("tokens", "codex"))
                Toggle("Gemini CLI", isOn: model.pathBinding("tokens", "gemini"))
                Toggle("Muse Code", isOn: model.pathBinding("tokens", "muse"))
            }
        }
        .formStyle(.grouped)
    }
}
