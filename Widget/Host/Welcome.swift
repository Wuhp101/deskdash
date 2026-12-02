import AppKit
import IOKit.ps
import ServiceManagement
import SwiftUI

// The welcome: what a first run of deskdash Widgets.app shows in place of the tabs (FirstRun.needed, in
// Sources/deskdash/FirstRun.swift), in five short steps, each skippable: what was found on this Mac, plan limits, the
// weather's place, how to add a widget, and the feeder. General → "Show the welcome again" and
// deskdash-widgets://welcome[/<step>] bring it back. Every change applies at once, as in the tabs, so leaving the
// welcome early loses nothing.

/// The window's content: the welcome or the tabs, and the app's links (`AppRoute`).
struct RootView: View {
    @StateObject private var model = SettingsModel()
    @ObservedObject private var welcome = WelcomeModel.shared

    var body: some View {
        Group {
            if welcome.showing {
                WelcomeView(model: model, welcome: welcome)
            } else {
                SettingsView(model: model)
            }
        }
        .onOpenURL { url in
            switch AppRoute.parse(url) {
            case .settings(let tab):
                if let tab, SettingsView.tabs.contains(where: { $0.id == tab }) { model.tab = tab }
                welcome.showing = false
            case .welcome(let step):
                welcome.show(step: step)
            case nil:
                break
            }
        }
    }
}

final class WelcomeModel: ObservableObject {
    static let shared = WelcomeModel()

    @Published var showing: Bool
    @Published var step = 0
    @Published var found: Detection
    /// What the last Copy put on the clipboard (and in place), or why it could not.
    @Published var copied: (id: String, note: String)?

    /// Where the app's own files are: the picture and the scripts it hands out (Contents/Resources).
    nonisolated(unsafe) static var resources = Bundle.main.resourceURL
    /// Where Copy puts the text (another one in Widget/welcome-snapshot.swift, so trying it leaves the clipboard alone).
    nonisolated(unsafe) static var pasteboard = NSPasteboard.general

    init(showing: Bool = FirstRun.needed(), found: Detection = WelcomeModel.thisMac()) {
        self.showing = showing
        self.found = found
    }

    static func thisMac() -> Detection {
        let home = WidgetFeed.home
        let places = Detection.places(home: home, trial: FirstRun.trial)
        return Detection.scan(home: home, apps: places.apps, bins: places.bins, battery: hasBattery,
                              jq: FileManager.default.isExecutableFile(atPath: "/usr/bin/jq"))
    }

    /// An internal battery, as macOS's power sources list it.
    static var hasBattery: Bool {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return false }
        return list.contains { source in
            (IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any])?[kIOPSTypeKey] as? String
                == kIOPSInternalBatteryType
        }
    }

    func show(step id: String? = nil) {
        found = Self.thisMac()
        step = id.flatMap { AppRoute.steps.firstIndex(of: $0) } ?? 0
        copied = nil
        showing = true
    }

    /// Finished or skipped: the tabs from now on.
    func finish(tab: String? = nil, _ model: SettingsModel) {
        FirstRun.markDone()
        if let tab { model.tab = tab }
        showing = false
    }

    // MARK: Claude's limits

    /// Puts one of the app's scripts in deskdash's own folder (~/.local/state/deskdash/hooks), and copies `text` to
    /// the clipboard. Claude's own files are never touched; the person pastes the text where it goes.
    func copy(_ id: String, _ text: String, script: String) {
        let source = Self.resources?.appendingPathComponent("hooks/" + script)
        guard let source, FileManager.default.fileExists(atPath: source.path) else {
            copied = (id, t("This copy of the app carries no \(script). From a source checkout, use the script in hooks/ there.",
                            "這份 App 沒有附 \(script)。從原始碼安裝的話，請用原始碼 hooks/ 裡的那支。"))
            return
        }
        let fm = FileManager.default
        let target = ClaudeSetup.hooks.appendingPathComponent(script)
        do {
            try fm.createDirectory(at: ClaudeSetup.hooks, withIntermediateDirectories: true)
            if fm.fileExists(atPath: target.path) { try fm.removeItem(at: target) }
            try fm.copyItem(at: source, to: target)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: target.path)
            // A status line someone already had keeps running after deskdash's, as the installer arranges it.
            if script == ClaudeSetup.statusLineScript, let other = found.otherStatusLine {
                let next = ClaudeSetup.limits.appendingPathComponent("statusline-next")
                if !fm.fileExists(atPath: next.path) {
                    try fm.createDirectory(at: ClaudeSetup.limits, withIntermediateDirectories: true)
                    try Data(ClaudeSetup.next(other).utf8).write(to: next, options: .atomic)
                    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: next.path)
                }
            }
        } catch {
            copied = (id, error.localizedDescription)
            return
        }
        Self.pasteboard.clearContents()
        Self.pasteboard.setString(text, forType: .string)
        copied = (id, t("Copied. The script is in place: \(Self.tilde(target.path))",
                        "已複製。腳本已放好：\(Self.tilde(target.path))"))
    }

    static func tilde(_ path: String) -> String {
        let home = WidgetFeed.home
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }
}

// MARK: the welcome

struct WelcomeView: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var welcome: WelcomeModel

    static let titles = [
        t("What deskdash found on this Mac", "deskdash 在這台 Mac 找到的"),
        t("Plan limits", "方案額度"),
        t("Weather and clock", "天氣和時鐘"),
        t("Put a widget on the desktop", "把小工具放上桌面"),
        t("Keep the widgets fed", "讓小工具有資料"),
    ]

    var body: some View {
        let last = AppRoute.steps.count - 1
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text(t("Welcome to deskdash Widgets", "歡迎使用 deskdash Widgets")).font(.title2.bold())
                Spacer()
                StepDots(count: AppRoute.steps.count, current: welcome.step)
            }
            Text("\(welcome.step + 1). " + Self.titles[welcome.step]).font(.headline)
            ScrollView {
                Group {
                    switch AppRoute.steps[welcome.step] {
                    case "limits": LimitsStep(model: model, welcome: welcome)
                    case "place": PlaceStep(model: model)
                    case "widgets": WidgetsStep()
                    case "feeder": FeederStep()
                    default: FoundStep(model: model, found: welcome.found)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 6)
            }
            Divider()
            HStack {
                Button(t("Skip the welcome", "略過導覽")) { welcome.finish(model) }
                    .buttonStyle(.link)
                Spacer()
                if welcome.step > 0 {
                    Button(t("Back", "上一步")) { welcome.step -= 1; welcome.copied = nil }
                }
                Button(welcome.step == last ? t("Done", "完成") : t("Next", "下一步")) {
                    if welcome.step == last { welcome.finish(model) } else { welcome.step += 1; welcome.copied = nil }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(22)
        .frame(width: 620, height: 560)
    }
}

struct StepDots: View {
    let count: Int
    let current: Int

    var body: some View {
        HStack(spacing: 6) {
            ForEach(0..<count, id: \.self) { i in
                Circle().fill(i == current ? Color.accentColor : Color.secondary.opacity(0.35)).frame(width: 7, height: 7)
            }
        }
        .accessibilityLabel(t("Step \(current + 1) of \(count)", "第 \(current + 1) 步，共 \(count) 步"))
    }
}

/// A row: a symbol, a name with a line under it, and what to do on the right.
struct FoundRow<Trailing: View>: View {
    let symbol: String
    let name: String
    let detail: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: symbol).font(.system(size: 18)).frame(width: 26).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 1) {
                Text(name).font(.body.weight(.medium))
                Text(detail).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            trailing
        }
        .padding(.vertical, 5)
    }
}

// MARK: 1. found

struct FoundStep: View {
    @ObservedObject var model: SettingsModel
    let found: Detection

    /// Both of an agent's paths, tokens and limits, on or off together.
    private func agent(_ key: String, limits: Bool = true) -> Binding<Bool> {
        Binding(get: { (model.config.value("tokens", key) as? String) != "" },
                set: { on in
                    model.config.set("tokens", key, on ? nil : "")
                    if limits { model.config.set("limits", key, on ? nil : "") }
                    model.config.save()
                    model.objectWillChange.send()
                })
    }

    var body: some View {
        let missing = [("Claude Code", found.claude), ("Codex", !found.codex.isEmpty), ("Gemini CLI", found.gemini),
                       ("Muse Code", found.muse), ("Spotify", found.spotify)].filter { !$0.1 }.map(\.0)
        VStack(alignment: .leading, spacing: 4) {
            Note(t("Turn off what the widgets should leave out. deskdash looked only at whether these folders and apps exist.",
                   "不想顯示的就關掉。deskdash 只看這些資料夾和 App 在不在，沒有讀內容。"))
                .padding(.bottom, 6)
            if found.claude {
                FoundRow(symbol: "sparkle", name: "Claude Code",
                         detail: [found.claudeTerminal ? t("in a terminal", "終端機") : nil,
                                  found.claudeApp ? t("in the Claude app", "Claude 桌面版") : nil]
                             .compactMap { $0 }.joined(separator: " · ") + " · " + t("sessions, tokens, plan limits", "工作、token、方案額度")) {
                    Toggle("Claude Code", isOn: agent("claude")).toggleStyle(.switch).labelsHidden()
                }
            }
            if !found.codex.isEmpty {
                FoundRow(symbol: "chevron.left.forwardslash.chevron.right", name: "Codex",
                         detail: found.codex.map { "~/" + $0 }.joined(separator: ", ") + " · " + t("sessions, tokens, plan limits", "工作、token、方案額度")) {
                    Toggle("Codex", isOn: agent("codex")).toggleStyle(.switch).labelsHidden()
                }
            }
            if found.gemini {
                FoundRow(symbol: "diamond", name: "Gemini CLI", detail: "~/.gemini · " + t("tokens", "token")) {
                    Toggle("Gemini CLI", isOn: agent("gemini", limits: false)).toggleStyle(.switch).labelsHidden()
                }
            }
            if found.muse {
                FoundRow(symbol: "wand.and.stars", name: "Muse Code", detail: "~/.local/share/muse · " + t("tokens", "token")) {
                    Toggle("Muse Code", isOn: agent("muse", limits: false)).toggleStyle(.switch).labelsHidden()
                }
            }
            if found.music || found.spotify {
                FoundRow(symbol: "music.note", name: t("Now playing", "正在播放"),
                         detail: [found.music ? "Music" : nil, found.spotify ? "Spotify" : nil].compactMap { $0 }.joined(separator: t(" and ", "和"))
                             + " · " + t("a page while something plays", "播放時出現的一頁")) {
                    Toggle(t("Now playing", "正在播放"), isOn: Binding(get: { model.isOn("music") }, set: { model.set("music", on: $0) }))
                        .toggleStyle(.switch).labelsHidden()
                }
            }
            if found.battery {
                FoundRow(symbol: "battery.75percent", name: t("Battery", "電池"),
                         detail: t("The clock page shows it in place of the disk.", "時鐘頁會顯示電量，取代磁碟那一格。")) {
                    Text(t("Nothing to set", "不用設定")).font(.footnote).foregroundStyle(.secondary)
                }
            }
            FoundRow(symbol: "clock", name: t("Clock, weather, system, markets, photos", "時鐘、天氣、系統、市場、照片"),
                     detail: t("Need nothing installed: worth having on their own.", "不必安裝其他東西，單獨用也很好。")) {
                Image(systemName: "checkmark").foregroundStyle(.green)
            }
            if !missing.isEmpty {
                Note(t("Not found: \(missing.joined(separator: ", ")). Each shows up here once it has run on this Mac.",
                       "沒找到：\(missing.joined(separator: "、"))。在這台 Mac 用過之後，就會出現在這裡。"))
                    .padding(.top, 6)
            }
        }
    }
}

// MARK: 2. limits

struct LimitsStep: View {
    @ObservedObject var model: SettingsModel
    @ObservedObject var welcome: WelcomeModel

    var body: some View {
        let found = welcome.found
        VStack(alignment: .leading, spacing: 14) {
            Note(t("Each tool reports its plan's limits its own way. deskdash never signs in anywhere and never reads a key.",
                   "每個工具回報額度的方式不同。deskdash 不登入任何服務，也不讀任何金鑰。"))
            if !found.codex.isEmpty {
                Part(symbol: "checkmark.circle.fill", tint: .green, title: "Codex",
                     text: t("Codex reports its own limits after every reply. Nothing to set up.",
                             "Codex 每次回覆後都會自己回報額度，不用設定。"))
            }
            if found.claudeTerminal { terminal(found) }
            if found.claudeApp { desktop() }
            if !found.claude && found.codex.isEmpty {
                Part(symbol: "info.circle", tint: .secondary, title: "Claude Code · Codex",
                     text: t("Neither was found on this Mac. Their limits show once one of them runs here.",
                             "這台 Mac 上沒找到這兩個。在這裡用過之後，額度就會出現。"))
            }
            Part(symbol: "plus.circle", tint: .secondary, title: t("Other providers", "其他服務"),
                 text: t("Credits or a budget elsewhere (OpenRouter, an API account): a small script of yours writes a file, and deskdash shows it.",
                         "其他地方的點數或預算（OpenRouter、API 帳戶）：用你自己的小腳本寫一個檔案，deskdash 就會顯示。")) {
                Button(t("Open Meters: add your own", "打開「額度項目」：自己加")) { welcome.finish(tab: "meters", model) }
            }
        }
    }

    @ViewBuilder private func terminal(_ found: Detection) -> some View {
        if found.statusLine {
            Part(symbol: "checkmark.circle.fill", tint: .green, title: t("Claude Code in a terminal", "終端機裡的 Claude Code"),
                 text: t("Its status line is deskdash's: the limits arrive with Claude Code's replies.",
                         "它的狀態列已經是 deskdash 的：Claude Code 每次回覆就會更新額度。"))
        } else {
            let script = ClaudeSetup.hooks.appendingPathComponent(ClaudeSetup.statusLineScript).path
            let lines = ClaudeSetup.statusLineJSON(script: script)
            Part(symbol: "terminal", tint: .accentColor, title: t("Claude Code in a terminal", "終端機裡的 Claude Code"),
                 text: t("Claude Code passes its limits to a status line. Add this line inside the outer braces of "
                         + "~/.claude/settings.json; they arrive after the next reply.",
                         "Claude Code 會把額度交給「狀態列」。把這一行加進 ~/.claude/settings.json 最外層的大括號裡，下次回覆後就會出現。")) {
                Snippet(text: lines, lines: 3)
                CopyButton(id: "statusline", welcome: welcome) {
                    welcome.copy("statusline", lines, script: ClaudeSetup.statusLineScript)
                }
                Note(t("deskdash leaves Claude Code's settings to you: one missing comma and it can't read them. Copy also puts "
                       + "the script this line runs in deskdash's own folder.",
                       "deskdash 不替你改 Claude Code 的設定：少一個逗號它就讀不了。按「複製」也會把這一行要執行的腳本放進 deskdash 自己的資料夾。"))
                if let other = found.otherStatusLine {
                    Note(t("Your status line (\(other)) keeps working: deskdash's runs it after itself and shows its line.",
                           "你原本的狀態列（\(other)）會繼續運作：deskdash 的會接著執行它，顯示它的內容。"))
                }
                if !found.jq {
                    Note(t("The script needs jq: macOS 15 and later have it; on macOS 14, install it with Homebrew.",
                           "這支腳本需要 jq：macOS 15 以後內建；macOS 14 請用 Homebrew 安裝。"))
                }
            }
        }
    }

    private func desktop() -> some View {
        let script = ClaudeSetup.hooks.appendingPathComponent(ClaudeSetup.usageScript).path
        let text = ClaudeSetup.claudeMD(script: script)
        return Part(symbol: "macwindow", tint: .accentColor, title: t("Claude Code in the Claude app", "Claude 桌面版裡的 Claude Code"),
                    text: t("The app runs no status line, but Claude in it can read the app's usage card. Paste this into "
                            + "~/.claude/CLAUDE.md, and Claude passes the limits on as you work, at most every 15 minutes (a little of your plan each time).",
                            "桌面版不執行狀態列，但裡面的 Claude 讀得到 App 的用量卡。把這段貼進 ~/.claude/CLAUDE.md，"
                            + "你工作時 Claude 就會順手更新額度，最多每 15 分鐘一次（每次用掉一點點額度）。")) {
            Snippet(text: text, lines: 5)
            CopyButton(id: "claudemd", welcome: welcome) {
                welcome.copy("claudemd", text, script: ClaudeSetup.usageScript)
            }
            Note(t("deskdash never edits that file: it is yours, and Claude reads all of it in every session.",
                   "deskdash 不會自己改那個檔案：那是你的，而且 Claude 每次對話都會讀整份。"))
        }
    }
}

/// A part of a step: a symbol, a title, a sentence or two, and what can be done.
struct Part<Content: View>: View {
    let symbol: String
    let tint: Color
    let title: String
    let text: String
    @ViewBuilder var content: Content

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).font(.system(size: 18)).foregroundStyle(tint).frame(width: 26)
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.body.weight(.semibold))
                Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
                content
            }
        }
    }
}

extension Part where Content == EmptyView {
    init(symbol: String, tint: Color, title: String, text: String) {
        self.init(symbol: symbol, tint: tint, title: title, text: text) { EmptyView() }
    }
}

/// Text to copy, in a box: monospaced, selectable, scrolling past `lines`.
struct Snippet: View {
    let text: String
    let lines: Int

    var body: some View {
        ScrollView {
            Text(text)
                .font(.system(size: 11, design: .monospaced))
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
        }
        .frame(height: CGFloat(lines) * 15 + 16)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.1)))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.secondary.opacity(0.25)))
    }
}

struct CopyButton: View {
    let id: String
    @ObservedObject var welcome: WelcomeModel
    let action: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Button(t("Copy", "複製"), action: action)
            if let copied = welcome.copied, copied.id == id { Note(copied.note) }
        }
    }
}

// MARK: 3. place

struct PlaceStep: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Note(t("For the weather on the clock page. Optional: without a place, the clock shows no weather.",
                   "時鐘頁的天氣用的。可以不設：沒有地點時，時鐘頁就不顯示天氣。"))
            LabeledContent(t("Place", "地點"), value: model.place.isEmpty ? t("None yet", "還沒設定") : model.place)
            HStack {
                TextField(t("Search for a city", "搜尋城市"), text: $model.query).onSubmit { model.search() }
                Button(t("Search", "搜尋")) { model.search() }.disabled(model.searching)
            }
            ForEach(model.places) { place in
                Button(place.title) { model.choose(place) }.buttonStyle(.link)
            }
            Divider().padding(.vertical, 2)
            HStack {
                Text(t("Temperature", "溫度單位"))
                Spacer()
                Picker(t("Temperature", "溫度單位"), selection: model.binding("weather", "fahrenheit", false)) {
                    Text("°C").tag(false)
                    Text("°F").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 140)
            }
            Toggle(t("24-hour clock", "24 小時制"), isOn: model.binding("clock", "use24h", true)).toggleStyle(.switch)
            Note(t("Searching sends the name you type to Open-Meteo's free city search; the weather comes from Open-Meteo too.",
                   "搜尋時，輸入的城市名稱會送到 Open-Meteo 的免費城市搜尋；天氣資料也來自 Open-Meteo。"))
        }
    }
}

// MARK: 4. widgets

struct WidgetsStep: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let url = WelcomeModel.resources?.appendingPathComponent(chinese ? "welcome-widgets-zh.png" : "welcome-widgets.png"),
               let picture = NSImage(contentsOf: url) {
                Image(nsImage: picture)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .accessibilityLabel(t("Sample deskdash widgets on a desktop", "桌面上的 deskdash 小工具範例"))
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(t("1. Right-click an empty part of the desktop → Edit Widgets.", "1. 在桌面空白處按右鍵 →「編輯小工具」。"))
                Text(t("2. Search for \"deskdash\".", "2. 搜尋「deskdash」。"))
                Text(t("3. Drag a widget onto the desktop, in the size you like.", "3. 選好大小，把小工具拖到桌面上。"))
            }
            .font(.callout)
            Divider().padding(.vertical, 2)
            Part(symbol: "arrow.left.arrow.right", tint: .secondary, title: t("deskdash (rotating)", "deskdash 輪播"),
                 text: t("Turns through the pages ticked in the Pages tab; click its left or right half to turn it yourself.",
                         "輪流顯示「輪播頁面」裡勾選的頁面；點左半邊或右半邊可以自己翻頁。"))
            Part(symbol: "square.grid.2x2", tint: .secondary, title: t("Board", "看板"),
                 text: t("Tiles of your choosing, in any size: compose it in the Boards tab, pick it with right-click → Edit.",
                         "自己挑格子組成的看板：在「看板」分頁排好，再從小工具的右鍵 →「編輯」選它。"))
        }
    }
}

// MARK: 5. feeder

struct FeederStep: View {
    @ObservedObject private var feeder = FeederService.shared

    var body: some View {
        FeederStatus(state: feeder.state, lastFeed: feeder.lastFeed, problem: feeder.problem,
                     turnOn: { feeder.set(on: true) }, check: { feeder.refresh() })
            .onAppear { feeder.refresh() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in feeder.refresh() }
    }
}

/// The feeder's state, in words, with the one thing that fixes it. Apart from FeederService so it can be drawn in
/// each state (Widget/welcome-snapshot.swift).
struct FeederStatus: View {
    let state: FeederService.State
    let lastFeed: Date?
    let problem: String?
    let turnOn: () -> Void
    let check: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Note(t("The widgets draw what a small background program, deskdash's feeder, gathers on this Mac. Without it they "
                   + "have nothing to show and say \"deskdash isn't running\".",
                   "小工具顯示的資料，是由一個在背景執行的小程式（deskdash 的資料程式）在這台 Mac 上收集的。"
                   + "沒有它，小工具就沒東西可顯示，只會說「deskdash 沒有在執行」。"))
            switch state {
            case .on:
                if let lastFeed, Date().timeIntervalSince(lastFeed) < 600 {
                    let ago = Self.ago(lastFeed)
                    Part(symbol: "checkmark.circle.fill", tint: .green, title: t("Running", "執行中"),
                         text: t("It wrote the widgets' data \(ago). Nothing to do.", "小工具的資料更新於\(ago)。不用做什麼。"))
                } else {
                    Part(symbol: "hourglass", tint: .orange, title: t("On, starting", "已開啟，正在啟動"),
                         text: t("The first data arrives within a minute.", "一分鐘內就會有第一筆資料。")) {
                        Button(t("Check again", "再檢查一次"), action: check)
                    }
                }
            case .needsApproval:
                Part(symbol: "exclamationmark.circle.fill", tint: .orange, title: t("Waiting for your approval", "等你允許"),
                     text: t("macOS asks you to allow it: in Login Items, turn on deskdash Widgets.",
                             "macOS 需要你允許：在「登入項目」裡打開 deskdash Widgets。")) {
                    Button(t("Open Login Items", "打開登入項目")) { SMAppService.openSystemSettingsLoginItems() }
                }
            case .off:
                Part(symbol: "pause.circle.fill", tint: .orange, title: t("Off", "關閉"),
                     text: t("Turn it on: it starts now and at every login, and macOS lists it in Login Items.",
                             "打開它：現在就啟動，之後每次登入也會啟動，macOS 會把它列在「登入項目」。")) {
                    Button(t("Turn On", "打開"), action: turnOn)
                }
            case .script:
                Part(symbol: "checkmark.circle.fill", tint: .green, title: t("Run by scripts/build-widget.sh", "由 scripts/build-widget.sh 執行"),
                     text: t("This Mac starts the feeder from the LaunchAgent the build script installed. Nothing to do.",
                             "這台 Mac 由建置腳本安裝的 LaunchAgent 啟動資料程式。不用做什麼。"))
            case .missing:
                Part(symbol: "xmark.octagon.fill", tint: .red, title: t("Not in this copy", "這份 App 沒有附"),
                     text: t("This copy of the app carries no feeder. Install a released copy, or build from source with scripts/build-widget.sh.",
                             "這份 App 沒有附資料程式。請安裝正式版，或用 scripts/build-widget.sh 從原始碼建置。"))
            }
            if let problem { Note(problem) }
            if state == .on || state == .needsApproval {
                Note(t("General → Background feeder turns it off again.", "之後可以在「一般」→「背景資料程式」關掉。"))
            }
        }
    }

    /// "2 minutes ago", in the app's language rather than the Mac's region.
    static func ago(_ date: Date) -> String {
        let f = RelativeDateTimeFormatter()
        f.locale = Locale(identifier: chinese ? "zh-Hant" : "en")
        return f.localizedString(for: date, relativeTo: Date())
    }
}

// MARK: in the General tab

struct WelcomeAgainSection: View {
    var body: some View {
        Section {
            Button(t("Show the Welcome Again", "再看一次導覽")) { WelcomeModel.shared.show() }
        }
    }
}
