import SwiftUI

// The iPhone tab (Other Macs › iPhone): the settings the iPhone app reads from the shared folder, as settings/phone.json
// (Sources/deskdash/PhoneSettings.swift, docs/iphone.md). The iPhone changes the same file from its own settings; the
// newer change wins per field. Also when the iPhone last read the folder (settings/phone-seen.json).

/// The shared settings as last read from the folder, and this tab's changes, written straight back.
final class PhoneSettingsStore: ObservableObject {
    @Published var settings = PhoneSettings()
    @Published var seen: PhoneSeen?
    @Published var padSeen: PhoneSeen?
    @Published var macs: [RemoteStatus] = []
    @Published var scanNote: String?
    @Published var read: Date?
    @Published var error: String?
    private var folder: URL?
    private var destination: PhoneSettingsDraft?
    private var pendingRead: UUID?
    private static let writes = DispatchQueue(label: "deskdash.mac.phone-settings", qos: .utility)

    /// Reads `path` off the main thread (iCloud may make a read wait while it brings a file down).
    func load(_ path: String, periodic: Bool = false) {
        RemoteFolder.allowEvictedFiles()
        if periodic && pendingRead != nil { return }
        pendingRead = nil
        guard !path.isEmpty else {
            destination = nil
            scanNote = nil
            padSeen = nil
            settings = PhoneSettings()
            (seen, macs, error) = (nil, [], nil)
            (folder, read) = (nil, nil)
            return
        }
        let url = URL(fileURLWithPath: RemoteFolder.expand(path), isDirectory: true)
        if folder != url {
            destination = nil
            scanNote = nil
            padSeen = nil
            settings = PhoneSettings()
            (seen, macs, read, error) = (nil, [], nil, nil)
        }
        folder = url
        let token = UUID()
        pendingRead = token
        DispatchQueue.global(qos: .utility).async {
            let target = PhoneSettingsDraft(folder: url, state: WidgetFeed.directory)
            let draft = Self.writes.sync { target?.read() }
            let remote = PhoneSettings.read(from: url)
            let settings = PhoneSettings.newer(remote, draft)
            let (seen, phonePending) = PhoneSeen.inspect(from: url, reader: .phone)
            let (pad, padPending) = PhoneSeen.inspect(from: url, reader: .pad)
            let scan = RemoteFolder.scan(url, ownID: nil)
            let downloads = scan.downloading.count + [phonePending, padPending].filter { $0 }.count
            DispatchQueue.main.async {
                guard self.folder == url, self.pendingRead == token else { return }
                self.pendingRead = nil
                if self.destination != nil && self.destination != target {
                    self.settings = PhoneSettings()
                    self.macs = []
                    self.error = nil
                }
                self.destination = target
                // Reconcile an offline edit that iCloud replaced after a successful local save.
                // Only a pending edit can justify a retry without a readable remote copy.
                if let settings {
                    let local = self.settings
                    let merged = local == PhoneSettings() ? settings : PhoneSettings.newer(local, settings) ?? settings
                    self.settings = merged
                    if draft != nil || merged != remote { self.save(merged, to: url) }
                }
                self.padSeen = pad
                let now = Date()
                if !scan.listed {
                    self.scanNote = Words.t("The folder cannot be read: it is not there, or macOS has not let this app read it yet.")
                } else if downloads > 0 || !scan.problems.isEmpty {
                    self.scanNote = Words.t("%d downloads pending · %d read errors", downloads, scan.problems.count)
                } else {
                    self.scanNote = nil
                }
                (self.seen, self.macs, self.read) = (seen, scan.reconciled(with: self.macs, at: now), now)
            }
        }
    }

    /// A change made here: written into the folder at once, for the iPhone's next read.
    func change(by name: String, _ edit: (inout PhoneSettings) -> Void) {
        guard let folder else { return }
        let s = settings.editing(by: name, edit)
        settings = s
        save(s, to: folder)
    }

    private func save(_ s: PhoneSettings, to folder: URL) {
        let target = destination
        Self.writes.async {
            do {
                let draft = target ?? PhoneSettingsDraft(folder: folder, state: WidgetFeed.directory)
                let saved = try draft?.save(s) ?? s.write(to: folder)
                DispatchQueue.main.async {
                    guard self.folder == folder, target == nil || self.destination == target else { return }
                    self.settings = PhoneSettings.newer(self.settings, saved) ?? saved
                    self.error = nil
                }
            } catch {
                let message = error.localizedDescription
                DispatchQueue.main.async {
                    guard self.folder == folder, target == nil || self.destination == target else { return }
                    self.error = t("Could not write the iPhone's settings into the folder: %@", message)
                }
            }
        }
    }
}

struct PhoneTab: View {
    @ObservedObject var model: SettingsModel
    @StateObject private var store = PhoneSettingsStore()

    /// The iPhone app's own iCloud folder when this Mac has it (nothing to choose), else the shared folder.
    private var folder: String {
        RemoteFolder.phoneFolder?.path ?? model.config.value("share", "folder") as? String ?? ""
    }
    private var name: String {
        let set = model.config.value("share", "name") as? String ?? ""
        return set.isEmpty ? MacsTab.computerName : set
    }

    var body: some View {
        Form {
            if folder.isEmpty {
                Section { Note(t("Open DeskDash on the iPhone once, signed in to the same iCloud account: this Mac then finds its folder by itself. Or choose a shared folder in the Macs tab.")) }
            } else {
                status
                pages
                ReportBoardControls(settings: store.settings, macs: store.macs) { edit in change(edit) }
                Section {
                    Menu(Words.t("Copy cards from a Mac board")) {
                        ForEach(WidgetBoards.read().boards) { board in
                            let cards = ReportCard.imported(board)
                            Button(board.name + " · " + board.size.name + " (\(cards.count)/\(board.tiles.count))") {
                                change { $0.boardCards = cards; $0.boardEnabled = true }
                            }.disabled(cards.isEmpty)
                        }
                    }
                } footer: {
                    Text(Words.t("Copies supported card types in order, once each. Local names, symbols and account settings stay on this Mac."))
                }
                display
                macs
            }
        }
        .formStyle(.grouped)
        .onAppear { store.load(folder) }
        .onChange(of: folder) { _, new in store.load(new) }
        .task(id: folder) {
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(60)) } catch { return }
                guard !Task.isCancelled else { return }
                store.load(folder, periodic: true)
            }
        }
    }

    private var status: some View {
        Section {
            let now = Date()
            LabeledContent {
                Text(RemoteFolder.phoneFolder != nil ? t("The iPhone's iCloud folder (by itself)") : MacsTab.shown(folder))
                    .foregroundStyle(.secondary)
            } label: {
                Label(t("Folder"), systemImage: RemoteFolder.phoneFolder != nil ? "icloud" : "folder")
            }
            if let seen = store.seen {
                PhoneReceiptView(seen: seen, now: now, reader: .phone)
            }
            if let pad = store.padSeen {
                PhoneReceiptView(seen: pad, now: now, reader: .pad)
            } else if store.seen == nil && store.read != nil && store.error == nil && RemoteFolder.phoneFolder != nil {
                Label(Words.t("[phone] Waiting for iPhone"), systemImage: "iphone")
                    .foregroundStyle(.secondary)
            } else if store.seen == nil && store.read != nil && store.error == nil {
                Note(t("No iPhone has read this folder yet. On the iPhone: DeskDash › Choose the deskdash folder › iCloud Drive › deskdash."))
            }
            if store.settings.changed > .distantPast {
                LabeledContent(t("Last changed")) {
                    Text("\(MacsTab.ago(store.settings.changed, now)) · \(store.settings.changedBy)")
                        .foregroundStyle(.secondary)
                }
            }
            if let error = store.error { Note(error) }
            HStack {
                Note(t("The same settings are on the iPhone (the gear): a change on either side reaches the other at its next read, the later change winning."))
                Spacer()
                Button(t("Look again")) { store.load(folder) }
            }
        } header: {
            Label(t("iPhone"), systemImage: "iphone").font(.headline)
        }
    }

    private var pages: some View {
        Section(t("Pages")) {
            let ordered = store.settings.ordered
            ForEach(Array(ordered.enumerated()), id: \.element) { i, page in
                HStack {
                    Toggle(PhoneSettings.name(page), isOn: Binding(
                        get: { !store.settings.off.contains(page) },
                        set: { on in change { s in
                            s.off.removeAll { $0 == page }
                            if !on { s.off.append(page) }
                        } }))
                    Spacer()
                    Button { move(page, by: -1) } label: { Image(systemName: "chevron.up") }
                        .buttonStyle(.borderless).disabled(i == 0)
                        .accessibilityLabel(t("Earlier"))
                    Button { move(page, by: 1) } label: { Image(systemName: "chevron.down") }
                        .buttonStyle(.borderless).disabled(i == ordered.count - 1)
                        .accessibilityLabel(t("Later"))
                }
            }
            Note(t("A page with nothing to show is skipped."))
        }
    }

    private var display: some View {
        Section(t("Display")) {
            Toggle(t("Turn pages by themselves"), isOn: binding(\.turns))
            Picker(t("Each page"), selection: binding(\.seconds)) {
                ForEach([8.0, 10, 15, 20, 30, 60], id: \.self) { Text(t("%d seconds", Int($0))).tag($0) }
                if ![8.0, 10, 15, 20, 30, 60].contains(store.settings.seconds) {
                    Text(t("%d seconds", Int(store.settings.seconds))).tag(store.settings.seconds)
                }
            }
            .disabled(!store.settings.turns)
            Toggle(t("Keep the screen on"), isOn: binding(\.keepAwake))
            Toggle(Words.t("Waiting alerts"), isOn: binding(\.waitingAlerts))
            Toggle(Words.t("Plan limit alerts"), isOn: binding(\.planAlerts))
            Toggle(Words.t("Alert sounds outside night hours"), isOn: binding(\.sound))
            Toggle(t("Dim at night"), isOn: Binding(get: { !store.settings.night.isEmpty },
                                                    set: { on in change { $0.night = on ? quietOrDefault : "" } }))
            if let (from, to) = PhoneSettings.window(store.settings.night) {
                HStack {
                    DatePicker(t("From"), selection: nightEnd(from, start: true), displayedComponents: .hourAndMinute)
                    DatePicker(t("Until"), selection: nightEnd(to, start: false), displayedComponents: .hourAndMinute)
                }
                if let quiet = quiet, quiet != store.settings.night {
                    Button(t("Use this Mac's quiet hours (%@)", quiet)) { change { $0.night = quiet } }
                }
            }
            Picker(t("Language"), selection: binding(\.language)) {
                Text(t("The iPhone's")).tag("")
                ForEach(Words.available, id: \.self) { Text(Words.name(of: $0)).tag($0) }
            }
        }
    }

    private var macs: some View {
        Section(t("Macs on the iPhone")) {
            let macs = store.macs.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            ForEach(macs, id: \.id) { mac in
                Toggle(mac.name, isOn: Binding(
                    get: { !store.settings.hidden.contains(mac.id) },
                    set: { on in change { s in
                        s.hidden.removeAll { $0 == mac.id }
                        if !on { s.hidden.append(mac.id) }
                    } }))
            }
            if let note = store.scanNote { Note(note) }
            else if macs.isEmpty, store.read != nil { Note(t("No Mac has written here yet. A Mac writes within a minute of its folder being set.")) }
            Note(t("Hiding a Mac also hides it on other devices using these shared settings. The Mac keeps reporting."))
        }
    }

    // MARK: helpers

    private func change(_ edit: (inout PhoneSettings) -> Void) { store.change(by: name, edit) }

    private func binding<T>(_ key: WritableKeyPath<PhoneSettings, T>) -> Binding<T> {
        Binding(get: { store.settings[keyPath: key] }, set: { value in change { $0[keyPath: key] = value } })
    }

    private func move(_ page: String, by step: Int) {
        change { s in
            var order = s.ordered
            guard let i = order.firstIndex(of: page), order.indices.contains(i + step) else { return }
            order.swapAt(i, i + step)
            s.order = order
        }
    }

    /// This Mac's quiet hours (config `schedule.quiet`), when it has some in the same shape.
    private var quiet: String? {
        let q = (model.config.value("schedule", "quiet") as? String ?? "").replacingOccurrences(of: " ", with: "")
        return PhoneSettings.window(q) == nil ? nil : q
    }

    private var quietOrDefault: String { quiet ?? "22:00-07:00" }

    /// One end of the night hours as a time of day today, for a picker.
    private func nightEnd(_ minutes: Int, start: Bool) -> Binding<Date> {
        Binding(get: { Calendar.current.startOfDay(for: Date()).addingTimeInterval(Double(minutes) * 60) },
                set: { date in
                    let c = Calendar.current.dateComponents([.hour, .minute], from: date)
                    let picked = String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
                    change { s in
                        guard let (from, to) = PhoneSettings.window(s.night) else { return }
                        let other = start ? to : from
                        let kept = String(format: "%02d:%02d", other / 60, other % 60)
                        s.night = start ? "\(picked)-\(kept)" : "\(kept)-\(picked)"
                    }
                })
    }
}

struct PhoneReceiptView: View {
    let seen: PhoneSeen
    let now: Date
    let reader: PhoneSeen.Reader

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(reader.rawValue).font(.headline)
            LabeledContent(Words.t("Last read the folder")) {
                if seen.read > now + 120 {
                    Text(reader == .pad ? Words.t("Check the iPad clock") : Words.t("Check the iPhone clock")).foregroundStyle(.orange)
                } else {
                    Text(Words.t("%@ · %d Macs", MacsTab.ago(seen.read, now), seen.macs))
                        .foregroundStyle(seen.current(at: now) ? Color.primary : Color.secondary)
                }
            }
            if let build = seen.build {
                LabeledContent(reader == .pad ? Words.t("iPad build") : Words.t("iPhone build")) {
                    Text([seen.version, build].compactMap { $0 }.joined(separator: " · "))
                        .monospacedDigit().lineLimit(1).truncationMode(.middle)
                }
            }
            if let c = seen.counts {
                Divider()
                LabeledContent(Words.t("Recent reports at last read")) {
                    Text(Words.t("%d direct · %d relayed", c.direct, c.relayed))
                }
                if let matches = c.matchingDirect, let missing = c.unversionedDirect,
                   c.direct > 0, c.direct <= seen.macs, (0...c.direct).contains(missing),
                   (0...(c.direct - missing)).contains(matches) {
                    LabeledContent(Words.t("Direct reports vs %@", reader.rawValue)) {
                        Text(Words.t("%d same · %d different · %d unknown", matches, c.direct - missing - matches, missing))
                    }
                }
                if c.unknown > 0 || c.stale > 0 {
                    Text(Words.t("%d routes unknown · %d delayed", c.unknown, c.stale)).foregroundStyle(.secondary)
                }
                if c.pending > 0 || c.problems > 0 {
                    Text(Words.t("%d downloads pending · %d read errors", c.pending, c.problems)).foregroundStyle(.orange)
                }
            }
        }
        .padding(.vertical, 3)
    }
}
