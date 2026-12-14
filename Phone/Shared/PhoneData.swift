import Foundation
import Security
import UIKit

// deskdash on the iPhone (docs/iphone.md): the Macs' status files from the folder they already share (iCloud Drive's
// deskdash folder, docs/other-macs.md), read by the app and handed to its widgets. No server and no ports: the folder
// is the whole protocol, as between the Macs. This file is compiled into both the app and the widget extension.
//
//   the app      picks the folder once (a security-scoped bookmark), reads it every 15 s while it shows and now and
//                then in the background, and writes what it read into the app group as snapshot.json
//   the widgets  read the folder themselves where iOS lets them (the bookmark), else snapshot.json

/// What the iPhone shows: every Mac heard from, as of `written`.
struct PhoneSnapshot: Codable, Equatable, Sendable {
    var written: Date
    var macs: [RemoteStatus]
    /// Made-up Macs, for a first look before a folder is chosen.
    var demo: Bool? = nil
    var scope: PhoneReportScope? = nil
    /// What the last pass over the folder saw, to say why no Mac shows: how many items it lists, the files still
    /// coming down from iCloud, and the files that could not be read, with why.
    var items: Int? = nil
    var downloading: [String]? = nil
    var problems: [String: String]? = nil

    /// The same report must age at the same rate on an open phone, a widget and a Mac.
    func offline(_ mac: RemoteStatus, at now: Date) -> Bool { mac.offline(at: now) }

    var allHidden: Bool {
        let hidden = Set(PhoneShared.settings.hidden)
        return !macs.isEmpty && macs.allSatisfy { hidden.contains($0.id) }
    }

    /// The Macs to show: heard from within a month, online first, then the ones waiting on the person, then by name.
    func shown(at now: Date) -> [RemoteStatus] {
        let hidden = PhoneShared.settings.hidden
        return macs.filter { now.timeIntervalSince($0.written) < RemoteStatus.forgetAfter && !hidden.contains($0.id) }
            .sorted { a, b in
                let (ao, bo) = (offline(a, at: now), offline(b, at: now))
                if ao != bo { return !ao }
                let (aw, bw) = (a.reportedActivity?.waiting ?? 0, b.reportedActivity?.waiting ?? 0)
                if aw != bw { return aw > bw }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
    }

    /// Sessions waiting on the person, across the Macs that are online.
    func waiting(at now: Date) -> Int {
        ReportSummary(shown(at: now), at: now).waiting
    }

    func work(at now: Date) -> [ReportedWork] {
        ReportedWork.rows(shown(at: now), at: now)
    }

    /// The plan meters every Mac reports, merged (the newest reading of each wins), as the Macs' own widgets do.
    func meters(at now: Date) -> [Meter] {
        return RemoteStatus.merge([], shown(at: now), now: now)
    }

    /// Only recent, comparable daily and weekly windows. Keep legacy coverage visible, by agent
    /// and by Mac (the Macs with any, most first).
    func tokens(at now: Date) -> TokenTotals {
        TokenTotals(shown(at: now), at: now)
    }

    static func demo(_ now: Date) -> PhoneSnapshot {
        var macs = WidgetFeed.demoMacs(now)
        for index in macs.indices {
            macs[index].tokens?.stamp(at: now)
            macs[index].phoneDelivery = macs[index].id == "demo-office" ? .relayed : .direct
            macs[index].observedAt = min(now, macs[index].written + 6)
        }
        let feed = WidgetFeed.demo(now)
        if !macs.isEmpty {
            macs[0].sessions = feed.sessions
            macs[0].meters = feed.meters
        }
        if macs.count > 3 {
            macs[3].sessions = [
                .init(kind: "claude", name: "Sample project", project: "notes", state: "waiting", since: now - 4 * 60),
                .init(kind: "codex", name: "Sample task", project: "site", state: "waiting", since: now - 9 * 60),
            ]
        }
        return PhoneSnapshot(written: now, macs: macs, demo: true)
    }
}

/// What the app and its widgets share: the folder's bookmark, the last snapshot. Through the app group the Info.plist
/// names (`DeskdashAppGroup`), or, when it names a keychain access group instead (`DeskdashKeychainGroup`, for a build
/// whose App IDs have no app group, which only the developer website can make), through the keychain.
enum SharedStore {
    static let appGroup = Bundle.main.object(forInfoDictionaryKey: "DeskdashAppGroup") as? String
    static let keychainGroup = Bundle.main.object(forInfoDictionaryKey: "DeskdashKeychainGroup") as? String

    static func data(_ key: String) -> Data? {
        if let group = keychainGroup {
            var query = item(key, group)
            query[kSecReturnData as String] = true
            query[kSecMatchLimit as String] = kSecMatchLimitOne
            var found: CFTypeRef?
            return SecItemCopyMatching(query as CFDictionary, &found) == errSecSuccess ? found as? Data : nil
        }
        return appDefaults.data(forKey: key)
    }

    static func set(_ data: Data?, _ key: String) {
        if let group = keychainGroup {
            let query = item(key, group)
            guard let data else { SecItemDelete(query as CFDictionary); return }
            let change: [String: Any] = [kSecValueData as String: data,
                                         kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlock]
            if SecItemUpdate(query as CFDictionary, change as CFDictionary) == errSecItemNotFound {
                SecItemAdd(query.merging(change) { $1 } as CFDictionary, nil)
            }
            return
        }
        if let data { appDefaults.set(data, forKey: key) } else { appDefaults.removeObject(forKey: key) }
    }

    /// The app group's defaults, or the app's own (the settings only the app reads go here either way).
    static var appDefaults: UserDefaults { appGroup.flatMap { UserDefaults(suiteName: $0) } ?? .standard }

    private static func item(_ key: String, _ group: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "deskdash",
         kSecAttrAccount as String: key, kSecAttrAccessGroup as String: group]
    }
}

enum PhoneShared {
    @MainActor static var reader: PhoneSeen.Reader {
        UIDevice.current.userInterfaceIdiom == .pad ? .pad : .phone
    }

    /// The app's own settings.
    static var defaults: UserDefaults { SharedStore.appDefaults }

    // MARK: the snapshot

    static var scope: PhoneReportScope {
        PhoneReportScope(generation: SharedStore.data("folderGeneration") ?? Data(), demo: demo)
    }

    private static let snapshotLock = NSLock()

    static func readSnapshot() -> PhoneSnapshot? {
        let (_, decoder) = RemoteStatus.coder()
        guard let data = SharedStore.data("snapshot"),
              let saved = try? decoder.decode(PhoneSnapshot.self, from: data),
              saved.demo != true, scope.accepts(saved.scope) else { return nil }
        return saved
    }

    private static func invalidateFolder() {
        SharedStore.set(Data(UUID().uuidString.utf8), "folderGeneration")
        SharedStore.set(nil, "snapshot")
    }

    static func save(_ incoming: PhoneSnapshot) -> PhoneSnapshot? {
        snapshotLock.lock()
        defer { snapshotLock.unlock() }
        let active = scope
        guard active.accepts(incoming.scope), incoming.demo != true, !Task.isCancelled else { return nil }
        let saved = readSnapshot()
        var result = incoming
        result.macs = active.reports(incoming.macs, cached: saved?.macs ?? [], from: saved?.scope, at: Date())
        let (encoder, _) = RemoteStatus.coder()
        guard let data = try? encoder.encode(result), scope == active else { return nil }
        SharedStore.set(data, "snapshot")
        return result
    }

    // MARK: the folder

    /// The chosen folder's name, for the settings.
    static var folderName: String? { SharedStore.data("folderName").flatMap { String(data: $0, encoding: .utf8) } }

    static func remember(folder url: URL) throws {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let bookmark = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        SharedStore.set(bookmark, "folder")
        SharedStore.set(Data(url.lastPathComponent.utf8), "folderName")
        invalidateFolder()
        demo = false
    }

    static func forgetFolder() {
        SharedStore.set(nil, "folder")
        SharedStore.set(nil, "folderName")
        invalidateFolder()
    }

    static var hasFolder: Bool { usesCloud || SharedStore.data("folder") != nil }

    /// Whether the app's own iCloud folder was there at the last look (`cloudFolder`).
    static var usesCloud: Bool { SharedStore.data("cloud") != nil }

    /// The app's own iCloud folder (its iCloud container's Documents), which the Macs find and write into by
    /// themselves (`RemoteFolder.phoneFolder`), so nobody has to choose a folder. Nil when the build has no iCloud
    /// container (the simulator, a profile without iCloud) or this iPhone is not signed in to iCloud Drive; then a
    /// folder chosen in Files is read instead. Blocks while iCloud sets the container up: never on the main thread.
    static func cloudFolder() -> URL? {
        guard let container = FileManager.default.url(forUbiquityContainerIdentifier: nil) else {
            if usesCloud { SharedStore.set(nil, "cloud") }
            return nil
        }
        let documents = container.appendingPathComponent("Documents", isDirectory: true)
        try? FileManager.default.createDirectory(at: documents, withIntermediateDirectories: true)
        if !usesCloud { SharedStore.set(Data([1]), "cloud") }
        return documents
    }

    /// Showing made-up Macs (the welcome's "Look first" button), until a folder is chosen.
    static var demo: Bool {
        get { SharedStore.data("demo") != nil }
        set { SharedStore.set(newValue ? Data([1]) : nil, "demo") }
    }

    /// The app's own iCloud folder when there is one, else the folder chosen in Files.
    static func folder() -> URL? {
        if let cloud = cloudFolder() { return cloud }
        return chosenFolder()
    }

    /// Every folder to read: the app's own iCloud folder, and the folder chosen in Files as well while there is one, so
    /// a Mac that has not yet learnt of the iCloud folder (an older deskdash) is still seen.
    static func folders() -> [URL] {
        var list: [URL] = []
        if let cloud = cloudFolder() { list.append(cloud) }
        if let chosen = chosenFolder(), !list.contains(where: { $0.standardizedFileURL == chosen.standardizedFileURL }) {
            list.append(chosen)
        }
        return list
    }

    private static func chosenFolder() -> URL? {
        guard let bookmark = SharedStore.data("folder") else { note("chosen folder: none"); return nil }
        var stale = false
        let url: URL
        do {
            url = try URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
        } catch {
            // Seen once the app had iCloud (2026-12-12): iOS refuses the bookmark made before. With the app's own folder
            // there is nothing to choose again (an updated Mac copies the older Macs into it, RemoteFolder.relay), so
            // it is forgotten; without one, Settings offers the folder picker again.
            note("chosen folder: the bookmark does not resolve (\((error as NSError).code))" + (usesCloud ? ", forgotten" : ""))
            if usesCloud { forgetFolder() }
            return nil
        }
        if stale {
            let accessing = url.startAccessingSecurityScopedResource()
            defer { if accessing { url.stopAccessingSecurityScopedResource() } }
            if let fresh = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
                SharedStore.set(fresh, "folder")
                note("chosen folder: stale bookmark renewed")
            } else {
                note("chosen folder: stale bookmark, not renewed")
            }
        }
        return url
    }

    // MARK: the trace

    private static let traceLock = NSLock()
    nonisolated(unsafe) private static var trace: [String] = []

    /// A line for the trace a read pass leaves in the first folder (.deskdash-iphone.log), so a Mac can tell why a
    /// folder was not read. Keep only folder roles, counts and numeric error codes.
    private static func note(_ line: String) {
        traceLock.lock()
        trace.append(line)
        traceLock.unlock()
    }

    /// Appends this pass's lines to the first folder's trace, kept to its last 300 lines.
    private static func writeTrace(to folder: URL) {
        traceLock.lock()
        let lines = trace
        trace = []
        traceLock.unlock()
        guard !lines.isEmpty else { return }
        let time = DateFormatter()
        time.dateFormat = "HH:mm:ss"
        let who = Bundle.main.bundleURL.pathExtension == "appex" ? "widget" : "app"
        let url = folder.appendingPathComponent(".deskdash-iphone.log")
        guard (try? RemoteFolder.validateFile(url)) != nil else { return }
        var kept = ((try? RemoteFolder.boundedData(url)).flatMap { String(data: $0, encoding: .utf8) } ?? "").split(separator: "\n").map(String.init)
        kept.append("\(time.string(from: Date())) \(who) " + lines.joined(separator: "; "))
        try? (kept.suffix(300).joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    /// One pass over the folders (`folders`), each Mac's newest file kept, and what was known before for any Mac whose
    /// file is still coming from iCloud or could not be read this time. The settings and the "seen" mark go into the
    /// first folder only. Nil when there is no folder or none can be listed. Call it off the main thread: iCloud may be
    /// asked to bring a file down.
    static func read(after previous: PhoneSnapshot?, reader: PhoneSeen.Reader) -> PhoneSnapshot? {
        let active = scope
        guard !active.demo else { return nil }
        let all = folders()
        guard let primary = all.first, scope == active else { return nil }
        var reports: [RemoteStatus] = []
        var listed = false, items = 0
        var downloading: [String] = [], problems: [String: String] = [:]
        for folder in all {
            let accessing = folder.startAccessingSecurityScopedResource()
            defer { if accessing { folder.stopAccessingSecurityScopedResource() } }
            let late = bringDown(folder)
            guard !Task.isCancelled, scope == active else { return nil }
            let scan = RemoteFolder.scan(folder, ownID: nil)
            let name = folder == primary && usesCloud ? "iCloud folder" : "chosen folder"
            guard scan.listed else {
                var why = ""
                do { _ = try FileManager.default.contentsOfDirectory(atPath: folder.path) } catch { why = " (\((error as NSError).code))" }
                note("\(name): access \(accessing ? "granted" : "not granted"), not listed\(why)")
                continue
            }
            let pending = scan.pendingFiles(after: late)
            note("\(name): access \(accessing ? "granted" : "not granted"), \(scan.macs.count) Macs, "
                 + "\(pending.count) downloading, \(scan.problems.count) problems")
            listed = true
            if folder == primary {
                syncSettings(folder, in: active)
                guard scope == active else { return nil }
                markSeen(folder, reader: reader, scan: scan, pending: late)
            }
            reports += scan.macs
            items += (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.count ?? 0
            downloading += pending
            problems.merge(scan.problems) { a, _ in a }
        }
        do {
            let accessing = primary.startAccessingSecurityScopedResource()
            defer { if accessing { primary.stopAccessingSecurityScopedResource() } }
            writeTrace(to: primary)
        }
        guard listed, scope == active else { return nil }
        let observed = Date()
        let macs = active.reports(reports, cached: previous?.macs ?? [], from: previous?.scope, at: observed)
        return PhoneSnapshot(written: observed, macs: macs, scope: active, items: items,
                             downloading: Array(Set(downloading)).sorted(), problems: problems)
    }

    // MARK: the settings

    private static let settingsLock = NSLock()
    nonisolated(unsafe) private static var cached: PhoneSettings?

    /// The shared settings (Sources/deskdash/PhoneSettings.swift) as this iPhone has them: the newer of its own and
    /// the folder's, as of its last read. Kept with the snapshot, so the widgets have them too.
    static var settings: PhoneSettings {
        settingsLock.lock()
        defer { settingsLock.unlock() }
        if let cached { return cached }
        let loaded = loadSettings()
        cached = loaded
        return loaded
    }

    /// Forgets the copy in memory, for a process that runs on while the app changes them (the widgets).
    static func reloadSettings() {
        settingsLock.lock()
        cached = nil
        settingsLock.unlock()
    }

    private static func loadSettings() -> PhoneSettings {
        if let data = SharedStore.data("settings"),
           let kept = try? PhoneSettings.coder().1.decode(PhoneSettings.self, from: data) {
            return kept
        }
        // The first run with shared settings: the switches as this iPhone had them.
        var s = PhoneSettings()
        s.turns = !defaults.bool(forKey: "holdPage")
        s.keepAwake = !defaults.bool(forKey: "letSleep")
        s.sound = defaults.bool(forKey: "alertSound")
        return s
    }

    private static let writes = DispatchQueue(label: "deskdash.phone.settings", qos: .utility)

    /// A read can finish after a local edit. Merge into the current cache under the same lock
    /// as the write to the app group. Never hold this lock while waiting for iCloud.
    @discardableResult
    private static func keep(_ incoming: PhoneSettings) -> PhoneSettings {
        settingsLock.lock()
        defer { settingsLock.unlock() }
        let current = loadSettings()
        let local = PhoneSettings.newer(cached, current)
        let merged = PhoneSettings.newer(local, incoming) ?? incoming
        if current != merged, let data = try? PhoneSettings.coder().0.encode(merged) {
            SharedStore.set(data, "settings")
        }
        cached = merged
        return merged
    }

    @discardableResult
    @MainActor static func change(_ edit: (inout PhoneSettings) -> Void) -> PhoneSettings {
        let s = keep(settings.editing(by: reader.rawValue, edit))
        let active = scope
        writes.async {
            guard !active.demo, let folder = folder(), scope == active else { return }
            let accessing = folder.startAccessingSecurityScopedResource()
            defer { if accessing { folder.stopAccessingSecurityScopedResource() } }
            if let saved = try? s.write(to: folder), scope == active { keep(saved) }
        }
        return s
    }

    private static func syncSettings(_ folder: URL, in active: PhoneReportScope) {
        let url = PhoneSettings.url(in: folder)
        try? FileManager.default.startDownloadingUbiquitousItem(at: url)
        let until = Date().addingTimeInterval(3)
        var probe = url
        while Date() < until {
            probe.removeAllCachedResourceValues()
            let status = try? probe.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus
            if status == nil || status == .current { break }
            Thread.sleep(forTimeInterval: 0.2)
        }
        let there = PhoneSettings.read(from: folder)
        guard !Task.isCancelled, scope == active else { return }
        let mine = settings
        let merged = keep(there ?? mine)
        if merged != there, merged.changed > .distantPast, let saved = try? merged.write(to: folder), scope == active {
            keep(saved)
        }
    }

    private static let receiptLock = NSLock()
    nonisolated(unsafe) private static var lastSeen: (URL, PhoneSeen)?

    private static func markSeen(_ folder: URL, reader: PhoneSeen.Reader, scan: RemoteFolder.Scan, pending: [String]) {
        receiptLock.lock()
        defer { receiptLock.unlock() }
        let now = Date()
        let build = Bundle.main.object(forInfoDictionaryKey: "DeskdashCommit") as? String
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        let previous = lastSeen?.0 == folder ? lastSeen?.1 : nil
        guard let receipt = PhoneSeen.receipt(scan: scan, pending: pending, at: now, build: build, version: version),
              receipt.shouldReplace(previous, at: now) else { return }
        do {
            try receipt.write(to: folder, reader: reader)
            lastSeen = (folder, receipt)
        } catch { note("receipt error \((error as NSError).code)") }
    }

    /// Brings every Mac's newest file down from iCloud at once, so the scan after reads them from the iPhone. A folder
    /// with no status file listed is first asked for its list. Waits at most 12 s, however many Macs.
    private static func bringDown(_ folder: URL) -> [String] {
        func files() -> [URL] {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
            return names.compactMap { name in
                switch RemoteFolder.entry(name) {
                case .status(let id)?, .placeholder(let id)?: folder.appendingPathComponent(RemoteFolder.fileName(id))
                case nil: nil
                }
            }
        }
        var urls = files()
        if urls.isEmpty {
            listFromCloud(folder)
            urls = files()
        }
        for url in urls { try? FileManager.default.startDownloadingUbiquitousItem(at: url) }
        // A file iCloud has a newer version of reads as "downloaded", and reads at once: the old version, minutes old,
        // which showed the Mac offline until a later pass. So wait, side by side, until each is current.
        let until = Date().addingTimeInterval(12)
        final class Late: @unchecked Sendable {
            let lock = NSLock()
            var names: [String] = []
        }
        let late = Late()
        DispatchQueue.concurrentPerform(iterations: urls.count) { i in
            var url = urls[i]
            while true {
                url.removeAllCachedResourceValues()
                let status = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus
                if status == nil || status == .current { return }
                if Date() >= until { break }
                Thread.sleep(forTimeInterval: 0.25)
            }
            late.lock.lock()
            late.names.append(url.lastPathComponent)
            late.lock.unlock()
        }
        return late.names
    }

    /// Asks the iCloud Drive provider for the folder's current list, as the Files app does on opening it: a folder no
    /// one has opened on this iPhone lists empty until then. Waits at most 10 s.
    private static func listFromCloud(_ folder: URL) {
        let done = DispatchSemaphore(value: 0)
        let coordinator = NSFileCoordinator(filePresenter: nil)
        DispatchQueue.global(qos: .utility).async {
            var error: NSError?
            coordinator.coordinate(readingItemAt: folder, options: [], error: &error) { _ in }
            done.signal()
        }
        if done.wait(timeout: .now() + 10) == .timedOut { coordinator.cancel() }
    }

    /// Unlike a widget rendering from cache, the background task must report an actual read.
    static func backgroundRefresh(reader: PhoneSeen.Reader) -> Bool {
        guard !Task.isCancelled, !demo else { return false }
        reloadSettings()
        guard let fresh = read(after: readSnapshot(), reader: reader) else { return false }
        return save(fresh) != nil
    }

    /// What to show now: made-up Macs, the folder read now, or the last snapshot.
    /// Also takes up the settings as the app last kept them, and their language (for the widgets, whose process may
    /// outlive a change in the app).
    static func current(reader: PhoneSeen.Reader?) -> PhoneSnapshot? {
        reloadSettings()
        Words.use(settings.language)
        if demo { return .demo(Date()) }
        let last = readSnapshot()
        if let reader, let fresh = read(after: last, reader: reader) {
            return save(fresh)
        }
        return scope.accepts(last?.scope) ? last : nil
    }
}
