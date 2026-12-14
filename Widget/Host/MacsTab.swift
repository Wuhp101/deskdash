import AppKit
import SwiftUI

// The Macs tab: the shared folder through which this Mac and the owner's other Macs see each other (config `share`,
// Sources/deskdash/Share.swift and RemoteStatus.swift, docs/other-macs.md): the folder, this Mac's name, whether it
// publishes, whether session names go along, and the Macs found there with when each last wrote. It reads the folder
// itself, so what it lists does not wait for the feeder.

/// The folder as last read: the other Macs, this Mac's own file, what is still coming from iCloud, what cannot be read.
final class MacsFinder: ObservableObject {
    @Published var scan = RemoteFolder.Scan()
    @Published var targetBuild: Int64?
    @Published var receipts: [String: UpdateReceipt] = [:]
    @Published var own: RemoteStatus?
    @Published var error: String?
    @Published var read: Date?
    private var folderFor = ""
    private var request: UUID?

    var ownID: String? { RemoteFolder.ownID() }

    /// Reads `folder` off the main thread (iCloud may make a read wait while it brings a file down).
    func load(_ folder: String, periodic: Bool = false) {
        if periodic, folderFor == folder, request != nil { return }
        let token = UUID()
        request = token
        if folderFor != folder {
            (scan, own, receipts, targetBuild, read) = (RemoteFolder.Scan(), nil, [:], nil, nil)
        }
        folderFor = folder
        guard !folder.isEmpty else {
            request = nil
            (scan, own, read) = (RemoteFolder.Scan(), nil, nil)
            return
        }
        DispatchQueue.global(qos: .utility).async {
            let (scan, own, updates, target) = Self.look(folder, ownID: RemoteFolder.ownID())
            DispatchQueue.main.async {
                guard self.request == token, self.folderFor == folder else { return }
                self.request = nil
                let now = Date()
                var fresh = scan
                fresh.macs = scan.reconciled(with: self.scan.macs, at: now)
                (self.scan, self.own, self.receipts, self.targetBuild, self.read) = (fresh, own, updates, target, now)
            }
        }
    }

    /// The same, at once, for drawing the tab offscreen.
    func loadNow(_ folder: String) {
        request = nil
        folderFor = folder
        (scan, own, receipts, targetBuild) = Self.look(folder, ownID: ownID)
        read = Date()
    }

    private static func look(_ folder: String, ownID: String?) -> (RemoteFolder.Scan, RemoteStatus?, [String: UpdateReceipt], Int64?) {
        let url = URL(fileURLWithPath: RemoteFolder.expand(folder), isDirectory: true)
        let scan = RemoteFolder.scan(url, ownID: ownID)
        let own = ownID.flatMap { id -> RemoteStatus? in
            guard !id.hasPrefix("."), !id.contains("/"), !id.contains("\0"),
                  let data = try? RemoteFolder.boundedData(url.appendingPathComponent(RemoteFolder.fileName(id))),
                  let report = try? RemoteFolder.coder().decode(RemoteStatus.self, from: data),
                  report.id == id, report.plausible(at: Date()) else { return nil }
            return report
        }
        var updates: [String: UpdateReceipt] = [:]
        for id in scan.macs.map(\.id) + [ownID].compactMap({ $0 }) {
            updates[id] = UpdateReceipt.read(home: WidgetFeed.home, id: id, request: RemoteFolder.requestDownload)
        }
        return (scan, own, updates, UpdateReceipt.target(home: WidgetFeed.home, request: RemoteFolder.requestDownload))
    }
}

struct MacsTab: View {
    @ObservedObject var model: SettingsModel
    @StateObject private var finder: MacsFinder
    @Environment(\.colorScheme) private var scheme

    private var warning: Color {
        scheme == .dark ? .orange : Color(red: 0.58, green: 0.26, blue: 0.02)
    }

    init(model: SettingsModel, finder: MacsFinder = MacsFinder()) {
        self.model = model
        _finder = StateObject(wrappedValue: finder)
    }

    static let iCloudRoot = WidgetFeed.home + "/Library/Mobile Documents/com~apple~CloudDocs"

    var body: some View {
        let selected = model.config.value("share", "folder") as? String ?? ""
        let phone = RemoteFolder.phoneFolder
        let folder = selected.isEmpty ? phone?.path ?? "" : selected
        Form {
            Section(t("Shared folder")) {
                LabeledContent(t("Folder")) {
                    HStack {
                        Text(selected.isEmpty && phone != nil ? t("The iPhone's iCloud folder (by itself)")
                             : folder.isEmpty ? t("None: off") : Self.shown(folder))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.head)
                        Button(t("Choose…")) { chooseFolder() }
                    }
                }
                HStack {
                    Button(t("Use iCloud Drive")) { useICloud() }
                        .disabled(!FileManager.default.fileExists(atPath: Self.iCloudRoot))
                    if !selected.isEmpty {
                        Button(phone == nil ? t("Stop sharing") : Words.t("Use automatic folder")) {
                            model.config.clearFolder(automaticAvailable: phone != nil)
                            model.config.save()
                        }
                    }
                }
                if let error = finder.error { Note(error) }
                if phone == nil && !FileManager.default.fileExists(atPath: Self.iCloudRoot) {
                    Note(t("iCloud Drive is off on this Mac: System Settings → Apple Account → iCloud → iCloud Drive. Or choose "
                           + "a folder another sync shares (Dropbox, Syncthing, a NAS share)."))
                }
                if phone != nil {
                    Note(Words.t("[Macs] Automatic publishing"))
                } else {
                    Note(t("Each Mac writes a small status file into this folder and reads the others'. Choose the same folder on "
                       + "each Mac: one your own sync already shares between them. Nothing goes anywhere else."))
                }
                Note(t("macOS asks once before deskdash may read iCloud Drive (for this app, and for deskdash Feeder, which "
                       + "runs in the background). That question is for the person at this Mac: answer it here."))
            }
            Section(t("This Mac")) {
                TextField(t("Name"), text: model.binding("share", "name", ""), prompt: Text(Self.computerName))
                Toggle(t("Write this Mac's status into the folder"),
                       isOn: model.binding("share", "publish", true))
                Toggle(Words.t("System readings and battery"), isOn: model.binding("share", "systemMetrics", true))
                Toggle(Words.t("AI session counts"), isOn: model.binding("share", "activity", true))
                Toggle(Words.t("Token totals by tool"), isOn: model.binding("share", "usage", true))
                Toggle(Words.t("Built-in plan limits"), isOn: model.binding("share", "allowances", true))
                Toggle(Words.t("Custom meter labels and values"), isOn: model.binding("share", "customMeters", false))
                Toggle(t("Include session names"), isOn: model.binding("share", "sessionNames", false))
                    .disabled(!(model.config.value("share", "activity") as? Bool ?? true))
                Note(t("Off, the other Macs see only how many sessions need you or are working. A session's title and its "
                       + "project's name can say what you are working on, and the file goes wherever the folder syncs."))
            }
            Section(t("Macs found")) {
                TimelineView(.periodic(from: .now, by: 60)) { tick in
                    found(folder, now: tick.date)
                        .onChange(of: tick.date) { _, _ in finder.load(folder, periodic: true) }
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { finder.load(folder) }
        .onChange(of: folder) { _, new in finder.load(new) }
    }

    @ViewBuilder
    private func found(_ folder: String, now: Date) -> some View {
        let scan = finder.scan
        if folder.isEmpty {
            Note(t("Choose a folder first."))
        } else if finder.read != nil, !scan.listed {
            Note(t("The folder cannot be read: it is not there, or macOS has not let this app read it yet."))
        } else {
            if let target = finder.targetBuild {
                LabeledContent(Words.t("Private channel build"), value: String(target))
                    .monospacedDigit()
            }
            if let own = finder.own {
                row(own, now: now, label: t("This Mac") + " · " + own.name)
            }
            let shown = RemoteFolder.shown(scan.macs, at: now)
            let forgotten = scan.macs.filter { mac in !shown.contains { $0.id == mac.id } }
            ForEach(shown + forgotten, id: \.id) { row($0, now: now, label: $0.name) }
            ForEach(scan.downloading, id: \.self) { file in
                LabeledContent(file) { Text(t("coming from iCloud")).foregroundStyle(.secondary) }
            }
            ForEach(scan.problems.keys.sorted(), id: \.self) { file in
                LabeledContent(file) { Text(scan.problems[file] ?? "").foregroundStyle(.secondary) }
            }
            if finder.own == nil, scan.macs.isEmpty, scan.downloading.isEmpty {
                Note(t("No Mac has written here yet. A Mac writes within a minute of its folder being set."))
            }
            HStack {
                if !forgotten.isEmpty {
                    Note(t("Not heard from in 30 days: left off the widgets. Delete its file to forget it."))
                }
                Spacer()
                Button(t("Look again")) { finder.load(folder) }
            }
        }
    }

    private func row(_ mac: RemoteStatus, now: Date, label: String) -> some View {
        let offline = mac.offline(at: now)
        let ago = Self.ago(mac.written, now)
        let behind = Self.behind(mac)
        return LabeledContent {
            VStack(alignment: .trailing, spacing: 2) {
                Text(offline ? t("Last heard from %@", ago) : Words.t("Recent report") + " · " + ago)
                    .foregroundStyle(offline ? warning : Color.secondary)
                Text(Self.buildText(mac.build))
                    .font(.caption)
                    .foregroundStyle(behind ? warning : Color.secondary)
                if let target = finder.targetBuild, !offline {
                    if let release = mac.build?.release, release > 0 {
                        Text(release == target ? Words.t("Matches channel build") : Words.t("Different build · %@", String(release)))
                            .font(.caption).foregroundStyle(release == target ? Color.secondary : warning)
                    } else {
                        Text(Words.t("Running version unconfirmed")).font(.caption).foregroundStyle(warning)
                    }
                }
                if let receipt = finder.receipts[mac.id] {
                    Text(Self.updateText(receipt, mac: mac, now: now))
                        .font(.caption)
                        .foregroundStyle(mac.confirms(receipt, at: now) ? Color.secondary : warning)
                } else if finder.targetBuild != nil {
                    Text(Words.t("No update receipt")).font(.caption).foregroundStyle(.secondary)
                }
            }
        } label: {
            HStack(spacing: 6) {
                ReportMark(mac, at: now).icon(16).foregroundStyle(offline ? Color.gray : Color.green)
                Button { model.selectedDevice = DeviceLink(mac.id) } label: {
                    HStack { Text(label); Image(systemName: "chevron.right").font(.caption) }
                }.buttonStyle(.plain)
            }
        }
    }

    static func updateText(_ receipt: UpdateReceipt, mac: RemoteStatus, now: Date) -> String {
        let ago = Self.ago(receipt.checked, now)
        switch receipt.outcome {
        case .installed:
            if mac.confirms(receipt, at: now) {
                return Words.t("Running build %@", String(receipt.build))
            }
            return Words.t("Installation reported · %@ · %@", String(receipt.build), ago)
        case .waiting: return Words.t("Waiting to update · %@", ago)
        case .restored: return Words.t("Previous version restored · %@", ago)
        case .failed: return Words.t("Update failed · %@", ago)
        case .paused: return Words.t("Updates paused · %@", ago)
        }
    }

    // MARK: builds

    /// A Mac on an older build than this one's (RemoteStatus.Build, stamped by the build scripts).
    static func behind(_ mac: RemoteStatus, than own: RemoteStatus.Build? = .current) -> Bool {
        guard let own else { return false }
        guard let build = mac.build else { return true }  // every build since own's kind says which it is
        return build.behind(own)
    }

    /// "Build 8154967, 11 Dec", or that the Mac does not say (a build from before builds were written).
    static func buildText(_ build: RemoteStatus.Build?) -> String {
        guard let build else { return t("Build not known: older than 11 Dec 2026") }
        let f = DateFormatter()
        f.locale = Words.locale
        f.setLocalizedDateFormatFromTemplate("MMMd")
        return t("Build %@, %@", build.commit, f.string(from: build.date))
    }

    // MARK: actions

    private func set(_ key: String, _ value: Any?) {
        model.config.set("share", key, value)
        model.config.save()
        model.objectWillChange.send()
    }

    /// Sets iCloud Drive's deskdash folder, making it now: the first time, macOS asks whether this app may.
    private func useICloud() {
        let path = RemoteFolder.iCloudDrive
        do {
            try FileManager.default.createDirectory(atPath: RemoteFolder.expand(path), withIntermediateDirectories: true)
            finder.error = nil
            set("folder", path)
        } catch {
            finder.error = t("Could not make the folder in iCloud Drive: %@", error.localizedDescription)
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = t("A folder your Macs already share")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        finder.error = nil
        let home = WidgetFeed.home
        set("folder", url.path.hasPrefix(home + "/") ? "~" + url.path.dropFirst(home.count) : url.path)
    }

    // MARK: words

    static var computerName: String {
        #if SNAPSHOT
        "Studio Mac"
        #else
        Host.current().localizedName ?? "Mac"
        #endif
    }

    /// The folder as a person reads it: "iCloud Drive › deskdash", or the path with ~.
    static func shown(_ folder: String) -> String {
        let path = RemoteFolder.expand(folder)
        if path.hasPrefix(iCloudRoot + "/") {
            return t("iCloud Drive") + " › " + path.dropFirst(iCloudRoot.count + 1).replacingOccurrences(of: "/", with: " › ")
        }
        return (path as NSString).abbreviatingWithTildeInPath
    }

    static func ago(_ date: Date, _ now: Date) -> String {
        let f = RelativeDateTimeFormatter()
        f.locale = Words.locale
        f.unitsStyle = .full
        return now.timeIntervalSince(date) < 60 ? t("just now") : f.localizedString(for: date, relativeTo: now)
    }
}

struct MacReportSheet: View {
    @ObservedObject var model: SettingsModel
    let link: DeviceLink
    @StateObject private var finder = MacsFinder()
    @ObservedObject private var feed = PreviewFeed.shared

    var body: some View {
        TimelineView(.periodic(from: .now, by: 15)) { tick in
            let cached = feed.sample ? [] : (feed.entry.feed?.remotes ?? [])
            let mac = (finder.scan.macs + cached).filter { $0.id == link.id && $0.plausible(at: tick.date) }
                .reduce(nil as RemoteStatus?) { $1.combined(with: $0, at: tick.date) }
            DeviceReport(mac: mac, now: tick.date) { model.selectedDevice = nil }
                .frame(width: 540, height: 480)
                .onChange(of: tick.date, initial: true) { _, _ in
                    feed.load()
                    finder.load(RemoteFolder.shared(model.config.value("share", "folder") as? String ?? ""), periodic: true)
                }
        }
    }
}
