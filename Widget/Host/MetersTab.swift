import AppKit
import SwiftUI
import WidgetKit

// The Meters tab: every meter the feed has (Claude's and Codex's windows, and the files in
// ~/.local/state/deskdash/meters/), grouped as the widgets group them, and the owner's choices for them: shown or
// hidden, their order, their names, and which meter of a group the small sizes show. The choices are `MeterPrefs`
// (Sources/deskdash/Meter.swift), kept as meters.json beside pages.json; the widgets apply them as they draw, so the
// feed keeps every meter and this tab can list the hidden ones too.

final class MetersModel: ObservableObject {
    /// Where the feed is read and the choices written: beside the feed, or a scratch folder for a development copy
    /// (`DESKDASH_WIDGETS_DIR`), which then never touches the installed widgets' files.
    static let folder: URL = ProcessInfo.processInfo.environment["DESKDASH_WIDGETS_DIR"]
        .map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) } ?? WidgetFeed.directory
    static var metersFolder: URL { URL(fileURLWithPath: WidgetFeed.home + MeterFile.folder, isDirectory: true) }

    @Published var prefs: MeterPrefs
    /// Every meter there is, as the feed has them (names as their sources give them).
    @Published var meters: [Meter] = []
    /// Whether the feed was there: without it, only Claude's own file is.
    @Published var feedFound = true
    @Published var now = Date()
    @Published var guide = false
    /// Given its meters rather than reading them (the offscreen pictures).
    private var fixed = false

    init() {
        MeterPrefs.directory = Self.folder
        prefs = MeterPrefs.read()
        load()
    }

    /// For the offscreen pictures: these meters and choices, nothing read or written.
    init(meters: [Meter], prefs: MeterPrefs, now: Date) {
        self.prefs = prefs
        self.meters = meters
        self.now = now
        fixed = true
        MeterPrefs.directory = URL(fileURLWithPath: "/nonexistent")
    }

    func load() {
        guard !fixed else { return }
        now = Date()
        let url = Self.folder.appendingPathComponent(WidgetFeed.fileName)
        let feed = (try? Data(contentsOf: url)).flatMap { try? WidgetFeed.coder().1.decode(WidgetFeed.self, from: $0) }
        feedFound = feed != nil
        if let all = feed?.meters?.all, !all.isEmpty {
            meters = all
        } else if let limits = feed?.limits, !limits.isEmpty {
            meters = limits.flatMap { Meter.adapt($0) }
        } else if let data = try? Data(contentsOf: URL(fileURLWithPath: WidgetFeed.home + "/.local/state/deskdash/limits/claude.json")),
                  let claude = Meter.claudeFile(data) {
            meters = Meter.adapt(claude.limits, models: claude.models)
        } else {
            meters = []
        }
    }

    /// Every group in the widgets' order, hidden ones included, with the names the sources give.
    var groups: [[Meter]] {
        var plain = prefs
        plain.groupNames = [:]
        plain.labels = [:]
        return plain.arranged(meters, at: now)
    }

    private func save() {
        try? prefs.write()
        WidgetCenter.shared.reloadAllTimelines()
    }

    // MARK: groups

    func isShown(group key: String) -> Bool { !prefs.hiddenGroups.contains(key) }

    func set(group key: String, shown: Bool) {
        prefs.hiddenGroups.removeAll { $0 == key }
        if !shown { prefs.hiddenGroups.append(key) }
        save()
    }

    /// One place up (-1) or down (+1): the whole order is written, so it stays as seen.
    func step(group key: String, _ by: Int) {
        var keys = groups.map { $0[0].groupKey }
        guard let i = keys.firstIndex(of: key), keys.indices.contains(i + by) else { return }
        keys.swapAt(i, i + by)
        prefs.groupOrder = keys
        save()
    }

    func groupName(_ key: String) -> Binding<String> {
        Binding(get: { self.prefs.groupNames[key] ?? "" },
                set: { self.prefs.groupNames[key] = $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0; self.save() })
    }

    /// The meter the small sizes show: "" for the tightest.
    func prefer(_ key: String) -> Binding<String> {
        Binding(get: { self.prefs.prefer[key] ?? "" },
                set: { self.prefs.prefer[key] = $0.isEmpty ? nil : $0; self.save() })
    }

    // MARK: meters

    func isShown(_ id: String) -> Bool { !prefs.hidden.contains(id) }

    func set(_ id: String, shown: Bool) {
        prefs.hidden.removeAll { $0 == id }
        if !shown { prefs.hidden.append(id) }
        save()
    }

    func step(_ id: String, in key: String, _ by: Int) {
        guard var ids = groups.first(where: { $0[0].groupKey == key })?.map(\.id),
              let i = ids.firstIndex(of: id), ids.indices.contains(i + by) else { return }
        ids.swapAt(i, i + by)
        prefs.order[key] = ids
        save()
    }

    func move(in key: String, from source: IndexSet, to destination: Int) {
        guard var ids = groups.first(where: { $0[0].groupKey == key })?.map(\.id) else { return }
        ids.move(fromOffsets: source, toOffset: destination)
        prefs.order[key] = ids
        save()
    }

    func label(_ id: String) -> Binding<String> {
        Binding(get: { self.prefs.labels[id] ?? "" },
                set: { self.prefs.labels[id] = $0.trimmingCharacters(in: .whitespaces).isEmpty ? nil : $0; self.save() })
    }

    // MARK: all

    /// The widgets' own order again; what is shown, the names and the small sizes' meters stay.
    func defaultOrder() {
        prefs.groupOrder = []
        prefs.order = [:]
        save()
    }

    func showAll() {
        prefs.hidden = []
        prefs.hiddenGroups = []
        save()
    }

    func revealFolder() {
        let folder = Self.metersFolder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSWorkspace.shared.activateFileViewerSelecting([folder])
    }

    // MARK: words

    /// Where a meter comes from: built in (Claude, ChatGPT through Codex), or its file.
    static func source(_ m: Meter) -> String {
        if let mac = m.reportedBy { return Words.t("Reported by %@", mac) }
        if let file = m.source { return t("File meters/%@", file) }
        if m.id.hasPrefix("claude-") {
            return t("Built in: Claude (status line or desktop app)")
        }
        if m.id.hasPrefix("chatgpt-") { return t("Built in: ChatGPT, from Codex's logs") }
        return t("A file in meters/")
    }

    static func ago(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        let (d, h, m) = (s / 86400, s % 86400 / 3600, s % 3600 / 60)
        let span = d > 0 ? t("%@d %@h", d, h) : h > 0 ? t("%@h %@m", h, m)
            : m > 0 ? t("%@ min", m) : t("under a minute")
        return t("%@ ago", span)
    }

    /// When it last reported, and a plain note when that is long ago.
    static func reported(_ m: Meter, now: Date) -> (text: String, stale: String?) {
        guard let updated = m.updatedAt else { return (t("Never reported a time"), nil) }
        let age = now.timeIntervalSince(updated)
        let text = t("Reported %@", ago(age))
        guard age > Meter.staleAfter else { return (text, nil) }
        let builtIn = m.source == nil && (m.id.hasPrefix("claude-") || m.id.hasPrefix("chatgpt-"))
        let why = builtIn
            ? Words.t("No newer report. Current usage is unknown.")
            : t("Nothing new since: is the script that writes it still running?")
        return (text, why)
    }
}

struct MetersTab: View {
    @StateObject private var model = MetersModel()

    var body: some View { MetersView(model: model) }
}

struct MetersView: View {
    @ObservedObject var model: MetersModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Note(t("Every meter the limits widgets can show, grouped as they show them. Hide, order and rename them here; "
                   + "a group's small-size meter is the one the small widget, the medium cards and the clock show. "
                   + "Changes apply at once."))
            HStack {
                Button(t("Add Your Own…")) { model.guide = true }
                Button(t("Show the Meters Folder")) { model.revealFolder() }
                Spacer()
                Button(t("Show All")) { model.showAll() }
                    .disabled(model.prefs.hidden.isEmpty && model.prefs.hiddenGroups.isEmpty)
                Button(t("Default Order")) { model.defaultOrder() }
                    .disabled(model.prefs.groupOrder.isEmpty && model.prefs.order.isEmpty)
            }
            let groups = model.groups
            if groups.isEmpty {
                Spacer()
                Text(t("No meters yet")).font(.headline).frame(maxWidth: .infinity)
                Note(model.feedFound
                     ? t("Claude's and ChatGPT's limits appear once they have been used on this Mac; anything else, as a "
                         + "file you write (Add Your Own…).")
                     : t("deskdash isn't running on this Mac yet, so there is nothing to list."))
                    .frame(maxWidth: .infinity)
                Spacer()
            } else {
                List {
                    ForEach(Array(groups.enumerated()), id: \.element[0].groupKey) { i, group in
                        Section {
                            ForEach(group, id: \.id) { meter in
                                MeterRow(model: model, meter: meter, group: group)
                            }
                            .onMove { model.move(in: group[0].groupKey, from: $0, to: $1) }
                        } header: {
                            GroupHeader(model: model, group: group, first: i == 0, last: i == groups.count - 1)
                        }
                    }
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
            }
        }
        .padding(8)
        .onAppear { model.load() }
        .sheet(isPresented: $model.guide) { MetersGuide(done: { model.guide = false }) }
    }
}

struct GroupHeader: View {
    @ObservedObject var model: MetersModel
    let group: [Meter]
    let first: Bool
    let last: Bool

    var body: some View {
        let key = group[0].groupKey
        let shown = model.isShown(group: key)
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Toggle("", isOn: Binding(get: { shown }, set: { model.set(group: key, shown: $0) }))
                    .labelsHidden()
                    .help(t("Show this group"))
                TextField(group[0].name, text: model.groupName(key))
                    .textFieldStyle(.roundedBorder)
                    .frame(maxWidth: 200)
                    .help(t("The header on the widgets; empty keeps \"%@\"", group[0].name))
                if let plan = group.lazy.compactMap(\.plan).first {
                    Text(plan.uppercased()).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if group.count > 1 {
                    Picker(t("Small sizes show"), selection: model.prefer(key)) {
                        Text(t("The tightest")).tag("")
                        ForEach(group, id: \.id) { m in Text(m.label ?? m.name).tag(m.id) }
                    }
                    .fixedSize()
                }
                Button { model.step(group: key, -1) } label: { Image(systemName: "chevron.up") }
                    .disabled(first)
                    .help(t("Move the group up"))
                Button { model.step(group: key, 1) } label: { Image(systemName: "chevron.down") }
                    .disabled(last)
                    .help(t("Move the group down"))
            }
            .buttonStyle(.borderless)
        }
        .padding(.vertical, 4)
        .opacity(shown ? 1 : 0.55)
    }
}

struct MeterRow: View {
    @ObservedObject var model: MetersModel
    let meter: Meter
    let group: [Meter]

    var body: some View {
        let key = meter.groupKey
        let groupShown = model.isShown(group: key)
        let reading = meter.reading(at: model.now)
        let reported = MetersModel.reported(meter, now: model.now)
        let lead = model.prefs.lead(group.map { $0.reading(at: model.now) })?.meter.id == meter.id && group.count > 1
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary).padding(.top, 4)
            Toggle("", isOn: Binding(get: { model.isShown(meter.id) }, set: { model.set(meter.id, shown: $0) }))
                .labelsHidden()
                .disabled(!groupShown)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    TextField(meter.label ?? meter.name, text: model.label(meter.id))
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 200)
                    Text(meter.kind == .window ? t("[meters tab] %@ left", meter.figure(reading))
                         : meter.figure(reading) + (meter.ofLimit.map { " / " + $0 } ?? ""))
                        .monospacedDigit()
                        .foregroundStyle(color(reading))
                    if lead {
                        Text(t("small sizes")).font(.caption2)
                            .padding(.horizontal, 5).padding(.vertical, 1)
                            .background(Capsule().fill(Color.accentColor.opacity(0.2)))
                            .help(t("The small widget, the medium cards and the clock show this one"))
                    }
                }
                Text(MetersModel.source(meter) + "  ·  " + reported.text)
                    .font(.caption).foregroundStyle(.secondary)
                if let stale = reported.stale {
                    Label(stale, systemImage: "clock.badge.exclamationmark")
                        .font(.caption).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer()
            Button { model.step(meter.id, in: key, -1) } label: { Image(systemName: "chevron.up") }
                .disabled(meter.id == group.first?.id)
                .help(t("Move up"))
            Button { model.step(meter.id, in: key, 1) } label: { Image(systemName: "chevron.down") }
                .disabled(meter.id == group.last?.id)
                .help(t("Move down"))
        }
        .buttonStyle(.borderless)
        .padding(.vertical, 2)
        .opacity(groupShown && model.isShown(meter.id) ? 1 : 0.55)
    }

    private func color(_ r: Meter.Reading) -> Color {
        switch r.level {
        case .critical: .red
        case .low, .runningOut: .orange
        case .ok: .primary
        }
    }
}

/// "Add your own": docs/meters.md in short, in the app, so it reads without a network or the repository.
struct MetersGuide: View {
    let done: () -> Void

    static let example = """
        dir=~/.local/state/deskdash/meters; mkdir -p "$dir"
        printf '{"id":"openrouter","name":"OpenRouter","label":"Credits","kind":"balance","value":12.40,"limit":50,"unit":"USD","updatedAt":%s}\\n' \\
          "$(date +%s)" > "$dir/.openrouter.tmp" && mv "$dir/.openrouter.tmp" "$dir/openrouter.json"
        """

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(t("Add your own meter")).font(.title2.bold())
                    para(t("A meter is one number you watch run down or fill up: prepaid credits, a monthly budget, a "
                           + "plan's window. Anything beyond Claude and ChatGPT is a small JSON file that a script of "
                           + "yours writes into this folder, on a timer. deskdash never sees your keys: your script calls "
                           + "your provider and writes only the numbers."))
                    code("~/.local/state/deskdash/meters/<name>.json")
                    Text(t("The three kinds")).font(.headline)
                    bullet("window", t("a share used of a period that resets: value is the percent USED (0-100)."))
                    bullet("balance", t("an amount left that only goes down until topped up: value is what is LEFT; "
                                        + "limit (optional) is what it started from."))
                    bullet("budget", t("an amount spent against a ceiling: value is what is SPENT; limit is the budget."))
                    Text(t("Other fields, all optional")).font(.headline)
                    para(t("id (default: the file's name), name (the header), label, unit (\"USD\", \"credits\", \"%\"), "
                           + "resetsAt and windowSeconds (when the period ends and how long it is: gives the even-pace "
                           + "tick and \"runs out\"), updatedAt (when the numbers were true), group (meters with the same "
                           + "group share a header), plan, warnBelow and critBelow (amber and red below these amounts left)."))
                    Text(t("An example")).font(.headline)
                    code(Self.example)
                    HStack {
                        Button(t("Copy the Example")) {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(Self.example, forType: .string)
                        }
                    }
                    Text(t("Rules")).font(.headline)
                    para(t("Write to a temporary file in the same folder, then rename it over the old one (mv does), so "
                           + "deskdash never reads half a file. Keep it small (under 64 KB, 50 meters). Update updatedAt each "
                           + "time, so old numbers look old. Keep ids stable; Claude's and ChatGPT's (claude-…, chatgpt-…) are "
                           + "taken. Never put a key in the file. To remove a meter, delete its file."))
                    Text(t("Check it")).font(.headline)
                    para(t("This tab lists every meter found, with where it came from and when it last reported. In "
                           + "Terminal, deskdash meters prints what the widget makes of each file and what is wrong with it."))
                    Text(t("Ready-made scripts")).font(.headline)
                    para(t("The repository's examples/meters/ has scripts for OpenRouter credits and the Anthropic and "
                           + "OpenAI API's cost this month, each reading your key from your Keychain, with a LaunchAgent to "
                           + "run one every 15 minutes. They have not been tried against real accounts yet: see each "
                           + "script's header. The full description is docs/meters.md in the repository."))
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            Divider()
            HStack {
                Spacer()
                Button(t("Done"), action: done).keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(width: 560, height: 520)
    }

    private func para(_ text: String) -> some View {
        Text(text).fixedSize(horizontal: false, vertical: true)
    }

    private func bullet(_ kind: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(kind).font(.body.monospaced().bold())
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func code(_ text: String) -> some View {
        Text(text)
            .font(.system(.callout, design: .monospaced))
            .textSelection(.enabled)
            .padding(8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.secondary.opacity(0.12)))
    }
}
