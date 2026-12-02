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

let chinese = Locale.preferredLanguages.first?.hasPrefix("zh") ?? false

func t(_ en: String, _ zh: String) -> String { chinese ? zh : en }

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
                set: { self.config.root["language"] = $0.isEmpty ? nil : $0; self.config.save(); self.objectWillChange.send() })
    }

    func search() {
        let name = query.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        searching = true
        Task { @MainActor in
            struct Response: Decodable { let results: [Place]? }
            var url = URLComponents(string: "https://geocoding-api.open-meteo.com/v1/search")!
            url.queryItems = [URLQueryItem(name: "name", value: name), URLQueryItem(name: "count", value: "8"),
                              URLQueryItem(name: "language", value: chinese ? "zh" : "en"),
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

    static let tabs: [(id: String, title: String)] = [
        ("pages", t("Pages", "輪播頁面")), ("general", t("General", "一般")), ("weather", t("Clock & Weather", "時鐘天氣")),
        ("photos", t("Photos", "照片")), ("markets", t("Markets", "市場")), ("agents", t("Agents & Limits", "代理與額度")),
        ("meters", t("Meters", "額度項目")),
        ("boards", t("Boards", "看板")),
        ("macs", t("Macs", "其他 Mac")),
    ]

    var body: some View {
        // A row of segments rather than a TabView: in a window's toolbar, macOS folds a TabView's tabs out of sight.
        VStack(spacing: 14) {
            Picker("", selection: $model.tab) {
                ForEach(Self.tabs, id: \.id) { Text($0.title).tag($0.id) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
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
                    Text(t("Turn pages by themselves", "自動輪播")).font(.headline)
                    Text(t("Off, every rotating widget holds the page it shows; a click still turns it.",
                           "關掉時，所有輪播小工具停在目前那一頁，點左右半邊仍可換頁。"))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Spacer()
                Toggle(t("Turn pages by themselves", "自動輪播"), isOn: Binding(
                    get: { model.pages.paused != true },
                    set: { model.pages.paused = $0 ? nil : true; model.savePages() }))
                    .toggleStyle(.switch)
                    .labelsHidden()
            }
            Divider()
            Note(t("Tick the pages the rotating widgets show, and drag them into order (or use the arrows). Changes apply at once.",
                   "勾選輪播小工具要播的頁面，拖曳或用右邊的箭頭調整順序。改了立刻生效。"))
            HStack {
                Button(t("Select All", "全選")) { model.all(true) }
                Button(t("Select None", "全不選")) { model.all(false) }
                Spacer()
                Button(t("Default Order", "恢復預設順序")) { model.resetOrder() }
            }
            List {
                ForEach(model.pages.order, id: \.self) { page in
                    HStack {
                        Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary)
                        Toggle(WidgetPages.name(page, chinese: chinese), isOn: Binding(
                            get: { model.isOn(page) }, set: { model.set(page, on: $0) }))
                        Spacer()
                        Button { model.step(page, -1) } label: { Image(systemName: "chevron.up") }
                            .disabled(page == model.pages.order.first)
                            .help(t("Move up", "上移"))
                            .accessibilityLabel(t("Move \(page) up", "上移\(WidgetPages.name(page, chinese: chinese))"))
                        Button { model.step(page, 1) } label: { Image(systemName: "chevron.down") }
                            .disabled(page == model.pages.order.last)
                            .help(t("Move down", "下移"))
                            .accessibilityLabel(t("Move \(page) down", "下移\(WidgetPages.name(page, chinese: chinese))"))
                    }
                    .buttonStyle(.borderless)
                    .padding(.vertical, 2)
                }
                .onMove { model.move(from: $0, to: $1) }
            }
            .listStyle(.bordered(alternatesRowBackgrounds: true))
            if model.pages.shown.isEmpty {
                Note(t("With none ticked, the widgets show the clock.", "全部不選時，小工具會顯示時鐘。"))
            }
            Note(t("Whether a widget turns by itself, how long each page stays, and its own market symbols: right-click the widget → Edit.",
                   "自動輪播、每頁停留多久、單一小工具的市場代號：在小工具上按右鍵 →「編輯」。"))
        }
        .padding(8)
    }
}

struct GeneralTab: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            Picker(t("Language", "語言"), selection: model.language) {
                Text(t("Same as macOS", "跟隨系統")).tag("")
                Text("English").tag("en")
                Text("繁體中文").tag("zh-Hant")
            }
            Toggle(t("24-hour clock", "24 小時制"), isOn: model.binding("clock", "use24h", true))
            FeederSection()
            WelcomeAgainSection()
            Section {
                Note(t("These are deskdash's settings on this Mac, apart from the dock screen's. deskdash never keeps the "
                       + "screen awake or plays sounds here: the Mac's own settings decide.",
                       "這些是 deskdash 在這台 Mac 上的設定，跟擴充螢幕那台分開。這裡的 deskdash 不會讓螢幕常亮，也不會發出聲音，一切照 Mac 本身的設定。"))
                Button(t("Show the config file", "在 Finder 顯示設定檔")) {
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
            Section(t("Place", "地點")) {
                LabeledContent(t("Now", "目前"), value: model.place.isEmpty ? t("None", "未設定") : model.place)
                HStack {
                    TextField(t("Search for a city", "搜尋城市"), text: $model.query).onSubmit { model.search() }
                    Button(t("Search", "搜尋")) { model.search() }.disabled(model.searching)
                }
                ForEach(model.places) { place in
                    Button(place.title) { model.choose(place) }.buttonStyle(.link)
                }
            }
            Section(t("Clock", "時鐘")) {
                Picker(t("Time zone", "時區"), selection: Binding(get: { model.clockFollowsPlace },
                                                               set: { model.setClockFollowsPlace($0) })) {
                    Text(t("This Mac's", "跟隨這台 Mac")).tag(false)
                    Text(t("The place's", "跟隨天氣地點")).tag(true)
                }
                .pickerStyle(.segmented)
            }
            Section(t("Weather", "天氣")) {
                Picker(t("Temperature", "溫度單位"), selection: model.binding("weather", "fahrenheit", false)) {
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
            Section(t("Pictures from", "照片來源")) {
                Picker(t("Album in Photos", "「照片」裡的相簿"), selection: Binding(
                    get: { album },
                    set: { model.config.set("photos", "album", $0); model.config.save(); model.objectWillChange.send() })) {
                    Text(t("None", "不使用")).tag("")
                    ForEach(model.albums.contains(album) || album.isEmpty ? model.albums : [album] + model.albums, id: \.self) {
                        Text($0).tag($0)
                    }
                }
                if model.photosAccess == .denied || model.photosAccess == .restricted {
                    Note(t("Photos access is off for deskdash Widgets: System Settings → Privacy & Security → Photos.",
                           "deskdash Widgets 沒有「照片」權限：系統設定 → 隱私權與安全性 → 照片。"))
                }
                LabeledContent(t("Or a folder", "或資料夾")) {
                    HStack {
                        Text(folder.isEmpty ? t("None", "未設定") : (folder as NSString).abbreviatingWithTildeInPath)
                            .foregroundStyle(.secondary)
                        Button(t("Choose…", "選擇…")) { model.chooseFolder() }
                    }
                }
                Note(t("An album, if one is chosen, comes first.", "選了相簿時以相簿為準。"))
            }
            Section(t("Showing them", "顯示方式")) {
                Picker(t("New picture every", "幾分鐘換一張"), selection: model.binding("photos", "widgetMinutes", 5.0)) {
                    ForEach([1.0, 2, 5, 10, 30, 60], id: \.self) { Text(t("\(Int($0)) min", "\(Int($0)) 分鐘")).tag($0) }
                }
                Toggle(t("Shuffle", "隨機播放"), isOn: model.binding("photos", "shuffle", true))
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
            Section(t("Symbols", "市場代號")) {
                TextField(t("e.g. 2039.HK, AAPL, 0050.TW, BTC-USD", "例：2039.HK, AAPL, 0050.TW, BTC-USD"),
                          text: Binding(get: { model.pages.symbols ?? "" },
                                        set: { model.pages.symbols = $0; model.savePages() }))
                Note(t("As Yahoo Finance writes them, separated by commas: Hong Kong 2039.HK, Taiwan 2330.TW, US AAPL, crypto "
                       + "BTC-USD. For the Markets widgets and markets pages whose own Edit leaves the symbols empty. "
                       + "Left empty here too, they show deskdash's Hyperliquid crypto prices.",
                       "照 Yahoo 財經的寫法，用逗號分隔：港股 2039.HK、台股 2330.TW、美股 AAPL、加密貨幣 BTC-USD。"
                       + "小工具「編輯」裡沒填代號時用這裡的；這裡也留空，就顯示 deskdash 的 Hyperliquid 加密貨幣即時價格。"))
            }
        }
        .formStyle(.grouped)
    }
}

struct AgentsTab: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        Form {
            Section(t("Agents", "代理工作")) {
                Toggle(t("List idle sessions where there is room", "有空位時列出閒置的工作"),
                       isOn: Binding(get: { model.pages.showIdle ?? true },
                                     set: { model.pages.showIdle = $0; model.savePages() }))
                Picker(t("Leave out idle ones after", "閒置多久後不再顯示"), selection: model.binding("agents", "maxIdleHours", 12.0)) {
                    ForEach([1.0, 3, 6, 12, 24, 72], id: \.self) { Text(t("\(Int($0)) h", "\(Int($0)) 小時")).tag($0) }
                }
                Picker(t("A finished one shows DONE for", "完成的工作顯示「完成」多久"), selection: model.binding("agents", "doneMinutes", 15.0)) {
                    ForEach([5.0, 15, 30, 60], id: \.self) { Text(t("\(Int($0)) min", "\(Int($0)) 分鐘")).tag($0) }
                }
            }
            Section(t("Plan limits", "額度")) {
                Toggle("Claude", isOn: model.pathBinding("limits", "claude"))
                Toggle("ChatGPT（Codex）", isOn: model.pathBinding("limits", "codex"))
            }
            Section(t("Tokens counted", "Token 計入哪些代理")) {
                Toggle("Claude Code", isOn: model.pathBinding("tokens", "claude"))
                Toggle("Codex", isOn: model.pathBinding("tokens", "codex"))
                Toggle("Gemini CLI", isOn: model.pathBinding("tokens", "gemini"))
                Toggle("Muse Code", isOn: model.pathBinding("tokens", "muse"))
            }
        }
        .formStyle(.grouped)
    }
}
