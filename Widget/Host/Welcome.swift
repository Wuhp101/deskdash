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
            if model.config.needsReload {
                VStack(spacing: 16) {
                    Text(Words.t("Settings unavailable")).font(.headline)
                    Text(Words.t("Check config.json, then reload. Unsaved edits will be discarded."))
                        .multilineTextAlignment(.center)
                    Button(Words.t("Look again")) { model.config = ConfigFile.load() }
                }.padding(32).frame(minWidth: 400, minHeight: 220)
            } else if welcome.showing {
                WelcomeView(model: model, welcome: welcome).fontDesign(.rounded)
            } else {
                SettingsView(model: model)
            }
        }
        .sheet(item: $model.selectedDevice) { link in
            MacReportSheet(model: model, link: link)
        }
        .id(Words.language)  // everything drawn again in a language chosen in General
        // A link (the widget's gear) goes to the window that is open, rather than opening one more each time.
        .handlesExternalEvents(preferring: ["settings", "welcome", "device"], allowing: ["*"])
        .onOpenURL { url in
            if let link = DeviceLink(url: url) {
                welcome.showing = false
                model.selectedDevice = link
                return
            }
            switch AppRoute.parse(url) {
            case .settings(let tab):
                model.selectedDevice = nil
                if let tab = tab.flatMap(SettingsView.tab) { model.tab = tab }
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

    /// The "add a widget" step's picture of widgets in the chosen language (welcome-widgets-<language>.png, rendered by
    /// Widget/snapshot.swift --welcome-picture), else in English (welcome-widgets.png).
    static var picture: URL? {
        [Words.language == "en" ? nil : "welcome-widgets-\(Words.language).png", "welcome-widgets.png"].compactMap { $0 }
            .compactMap { resources?.appendingPathComponent($0) }
            .first { FileManager.default.fileExists(atPath: $0.path) }
    }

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
            copied = (id, t("This copy of the app carries no %@. From a source checkout, use the script in hooks/ there.", script))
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
        copied = (id, t("Copied. The script is in place: %@", Self.tilde(target.path)))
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
        t("What deskdash found on this Mac"),
        t("[widget] Plan limits"),
        t("Weather and clock"),
        t("Put a widget on the desktop"),
        t("Keep the widgets fed"),
    ]

    var body: some View {
        let last = AppRoute.steps.count - 1
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text(t("Welcome to deskdash Widgets")).font(.title2.bold())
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
                Button(t("Skip the welcome")) { welcome.finish(model) }
                    .buttonStyle(.link)
                Spacer()
                if welcome.step > 0 {
                    Button(t("Back")) { welcome.step -= 1; welcome.copied = nil }
                }
                Button(welcome.step == last ? t("Done") : t("Next")) {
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
        .accessibilityLabel(t("Step %@ of %@", current + 1, count))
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
            Note(t("Turn off what the widgets should leave out. deskdash looked only at whether these folders and apps exist."))
                .padding(.bottom, 6)
            if found.claude {
                FoundRow(symbol: "sparkle", name: "Claude Code",
                         detail: [found.claudeTerminal ? t("in a terminal") : nil,
                                  found.claudeApp ? t("in the Claude app") : nil]
                             .compactMap { $0 }.joined(separator: " · ") + " · " + t("sessions, tokens, plan limits")) {
                    Toggle("Claude Code", isOn: agent("claude")).toggleStyle(.switch).labelsHidden()
                }
            }
            if !found.codex.isEmpty {
                FoundRow(symbol: "chevron.left.forwardslash.chevron.right", name: "Codex",
                         detail: found.codex.map { "~/" + $0 }.joined(separator: ", ") + " · " + t("sessions, tokens, plan limits")) {
                    Toggle("Codex", isOn: agent("codex")).toggleStyle(.switch).labelsHidden()
                }
            }
            if found.gemini {
                FoundRow(symbol: "diamond", name: "Gemini CLI", detail: "~/.gemini · " + t("tokens")) {
                    Toggle("Gemini CLI", isOn: agent("gemini", limits: false)).toggleStyle(.switch).labelsHidden()
                }
            }
            if found.muse {
                FoundRow(symbol: "wand.and.stars", name: "Muse Code", detail: "~/.local/share/muse · " + t("tokens")) {
                    Toggle("Muse Code", isOn: agent("muse", limits: false)).toggleStyle(.switch).labelsHidden()
                }
            }
            if found.music || found.spotify {
                FoundRow(symbol: "music.note", name: t("Now playing"),
                         detail: [found.music ? "Music" : nil, found.spotify ? "Spotify" : nil].compactMap { $0 }.joined(separator: t(" and "))
                             + " · " + t("a page while something plays")) {
                    Toggle(t("Now playing"), isOn: Binding(get: { model.isOn("music") }, set: { model.set("music", on: $0) }))
                        .toggleStyle(.switch).labelsHidden()
                }
            }
            if found.battery {
                FoundRow(symbol: "battery.75percent", name: t("Battery"),
                         detail: t("The clock page shows it in place of the disk.")) {
                    Text(t("Nothing to set")).font(.footnote).foregroundStyle(.secondary)
                }
            }
            FoundRow(symbol: "clock", name: t("Clock, weather, system, markets, photos"),
                     detail: t("Need nothing installed: worth having on their own.")) {
                Image(systemName: "checkmark").foregroundStyle(.green)
            }
            if !missing.isEmpty {
                Note(t("Not found: %@. Each shows up here once it has run on this Mac.",
                       missing.joined(separator: t("[list separator], "))))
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
            Note(t("Each tool reports its plan's limits its own way. deskdash never signs in anywhere and never reads a key."))
            if !found.codex.isEmpty {
                Part(symbol: "checkmark.circle.fill", tint: .green, title: "Codex",
                     text: t("Codex reports its own limits after every reply. Nothing to set up."))
            }
            if found.claudeTerminal { terminal(found) }
            if found.claudeApp { desktop() }
            if !found.claude && found.codex.isEmpty {
                Part(symbol: "info.circle", tint: .secondary, title: "Claude Code · Codex",
                     text: t("Neither was found on this Mac. Their limits show once one of them runs here."))
            }
            Part(symbol: "plus.circle", tint: .secondary, title: t("Other providers"),
                 text: t("Credits or a budget elsewhere (OpenRouter, an API account): a small script of yours writes a file, and deskdash shows it.")) {
                Button(t("Open Meters: add your own")) { welcome.finish(tab: "meters", model) }
            }
        }
    }

    @ViewBuilder private func terminal(_ found: Detection) -> some View {
        if found.statusLine {
            Part(symbol: "checkmark.circle.fill", tint: .green, title: t("Claude Code in a terminal"),
                 text: t("Its status line is deskdash's: the limits arrive with Claude Code's replies."))
        } else {
            let script = ClaudeSetup.hooks.appendingPathComponent(ClaudeSetup.statusLineScript).path
            let lines = ClaudeSetup.statusLineJSON(script: script)
            Part(symbol: "terminal", tint: .accentColor, title: t("Claude Code in a terminal"),
                 text: t("Claude Code passes its limits to a status line. Add this line inside the outer braces of "
                         + "~/.claude/settings.json; they arrive after the next reply.")) {
                Snippet(text: lines, lines: 3)
                CopyButton(id: "statusline", welcome: welcome) {
                    welcome.copy("statusline", lines, script: ClaudeSetup.statusLineScript)
                }
                Note(t("deskdash leaves Claude Code's settings to you: one missing comma and it can't read them. Copy also puts "
                       + "the script this line runs in deskdash's own folder."))
                if let other = found.otherStatusLine {
                    Note(t("Your status line (%@) keeps working: deskdash's runs it after itself and shows its line.", other))
                }
                if !found.jq {
                    Note(t("The script needs jq: macOS 15 and later have it; on macOS 14, install it with Homebrew."))
                }
            }
        }
    }

    private func desktop() -> some View {
        let script = ClaudeSetup.hooks.appendingPathComponent(ClaudeSetup.usageScript).path
        let text = ClaudeSetup.claudeMD(script: script)
        return Part(symbol: "macwindow", tint: .accentColor, title: t("Claude Code in the Claude app"),
                    text: t("The app runs no status line, but Claude in it can read the app's usage card. Paste this into "
                            + "~/.claude/CLAUDE.md, and Claude passes the limits on as you work, at most every 15 minutes (a little of your plan each time).")) {
            Snippet(text: text, lines: 5)
            CopyButton(id: "claudemd", welcome: welcome) {
                welcome.copy("claudemd", text, script: ClaudeSetup.usageScript)
            }
            Note(t("deskdash never edits that file: it is yours, and Claude reads all of it in every session."))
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
            Button(t("Copy"), action: action)
            if let copied = welcome.copied, copied.id == id { Note(copied.note) }
        }
    }
}

// MARK: 3. place

struct PlaceStep: View {
    @ObservedObject var model: SettingsModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Note(t("For the weather on the clock page. Optional: without a place, the clock shows no weather."))
            LabeledContent(t("Place"), value: model.place.isEmpty ? t("None yet") : model.place)
            HStack {
                TextField(t("Search for a city"), text: $model.query).onSubmit { model.search() }
                Button(t("Search")) { model.search() }.disabled(model.searching)
            }
            ForEach(model.places) { place in
                Button(place.title) { model.choose(place) }.buttonStyle(.link)
            }
            Divider().padding(.vertical, 2)
            HStack {
                Text(t("Temperature"))
                Spacer()
                Picker(t("Temperature"), selection: model.binding("weather", "fahrenheit", false)) {
                    Text("°C").tag(false)
                    Text("°F").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 140)
            }
            Toggle(t("24-hour clock"), isOn: model.binding("clock", "use24h", true)).toggleStyle(.switch)
            Note(t("Searching sends the name you type to Open-Meteo's free city search; the weather comes from Open-Meteo too."))
        }
    }
}

// MARK: 4. widgets

struct WidgetsStep: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let url = WelcomeModel.picture,
               let picture = NSImage(contentsOf: url) {
                Image(nsImage: picture)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: .infinity)
                    .clipShape(RoundedRectangle(cornerRadius: 10))
                    .accessibilityLabel(t("Sample deskdash widgets on a desktop"))
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(t("1. Right-click an empty part of the desktop → Edit Widgets."))
                Text(t("2. Search for \"deskdash\"."))
                Text(t("3. Drag a widget onto the desktop, in the size you like."))
            }
            .font(.callout)
            Divider().padding(.vertical, 2)
            Part(symbol: "arrow.left.arrow.right", tint: .secondary, title: t("deskdash (rotating)"),
                 text: t("Turns through the pages ticked in the Pages tab; click its left or right half to turn it yourself."))
            Part(symbol: "square.grid.2x2", tint: .secondary, title: t("Board"),
                 text: t("Tiles of your choosing, in any size: compose it in the Boards tab, pick it with right-click → Edit."))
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
                   + "have nothing to show and say \"deskdash isn't running\"."))
            switch state {
            case .on:
                if let lastFeed, Date().timeIntervalSince(lastFeed) < 600 {
                    let ago = Self.ago(lastFeed)
                    Part(symbol: "checkmark.circle.fill", tint: .green, title: t("Running"),
                         text: t("It wrote the widgets' data %@. Nothing to do.", ago))
                } else {
                    Part(symbol: "hourglass", tint: .orange, title: t("On, starting"),
                         text: t("The first data arrives within a minute.")) {
                        Button(t("Check again"), action: check)
                    }
                }
            case .needsApproval:
                Part(symbol: "exclamationmark.circle.fill", tint: .orange, title: t("Waiting for your approval"),
                     text: t("macOS asks you to allow it: in Login Items, turn on deskdash Widgets.")) {
                    Button(t("Open Login Items")) { SMAppService.openSystemSettingsLoginItems() }
                }
            case .off:
                Part(symbol: "pause.circle.fill", tint: .orange, title: t("Off"),
                     text: t("Turn it on: it starts now and at every login, and macOS lists it in Login Items.")) {
                    Button(t("Turn On"), action: turnOn)
                }
            case .script:
                Part(symbol: "checkmark.circle.fill", tint: .green, title: t("Run by scripts/build-widget.sh"),
                     text: t("This Mac starts the feeder from the LaunchAgent the build script installed. Nothing to do."))
            case .missing:
                Part(symbol: "xmark.octagon.fill", tint: .red, title: t("Not in this copy"),
                     text: t("This copy of the app carries no feeder. Install a released copy, or build from source with scripts/build-widget.sh."))
            }
            if let problem { Note(problem) }
            if state == .on || state == .needsApproval {
                Note(t("General → Background feeder turns it off again."))
            }
        }
    }

    /// "2 minutes ago", in the app's language rather than the Mac's region.
    static func ago(_ date: Date) -> String {
        let f = RelativeDateTimeFormatter()
        f.locale = Words.locale
        return f.localizedString(for: date, relativeTo: Date())
    }
}

// MARK: in the General tab

struct WelcomeAgainSection: View {
    var body: some View {
        Section {
            Button(t("Show the Welcome Again")) { WelcomeModel.shared.show() }
        }
    }
}
