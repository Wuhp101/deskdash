import Foundation
import Security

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
    /// What the last pass over the folder saw, to say why no Mac shows: how many items it lists, the files still
    /// coming down from iCloud, and the files that could not be read, with why.
    var items: Int? = nil
    var downloading: [String]? = nil
    var problems: [String: String]? = nil

    /// The Macs to show: heard from within a month, online first, then the ones waiting on the person, then by name.
    func shown(at now: Date) -> [RemoteStatus] {
        macs.filter { now.timeIntervalSince($0.written) < RemoteStatus.forgetAfter }
            .sorted { a, b in
                let (ao, bo) = (a.offline(at: now), b.offline(at: now))
                if ao != bo { return !ao }
                let (aw, bw) = (a.agents?.waiting ?? 0, b.agents?.waiting ?? 0)
                if aw != bw { return aw > bw }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
    }

    /// Sessions waiting on the person, across the Macs that are online.
    func waiting(at now: Date) -> Int {
        shown(at: now).filter { !$0.offline(at: now) }.reduce(0) { $0 + ($1.agents?.waiting ?? 0) }
    }

    /// Every Mac's sessions, with its Mac's name, the ones waiting first, then working, done, idle; newest first.
    func sessions(at now: Date) -> [(mac: String, session: WidgetFeed.Session)] {
        let order = ["waiting": 0, "working": 1, "done": 2, "idle": 3]
        return shown(at: now).filter { !$0.offline(at: now) }
            .flatMap { mac in (mac.sessions ?? []).map { (mac: mac.name, session: $0) } }
            .sorted { a, b in
                let (oa, ob) = (order[a.session.state] ?? 4, order[b.session.state] ?? 4)
                return oa != ob ? oa < ob : a.session.since > b.session.since
            }
    }

    /// The plan meters every Mac reports, merged (the newest reading of each wins), as the Macs' own widgets do.
    var meters: [Meter] { RemoteStatus.merge([], macs) }

    static func demo(_ now: Date) -> PhoneSnapshot {
        var macs = WidgetFeed.demoMacs(now)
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
    /// The app's own settings.
    static var defaults: UserDefaults { SharedStore.appDefaults }

    // MARK: the snapshot

    static func readSnapshot() -> PhoneSnapshot? {
        let (_, decoder) = RemoteStatus.coder()
        guard let data = SharedStore.data("snapshot") else { return nil }
        return try? decoder.decode(PhoneSnapshot.self, from: data)
    }

    static func write(_ snapshot: PhoneSnapshot) {
        let (encoder, _) = RemoteStatus.coder()
        guard let data = try? encoder.encode(snapshot) else { return }
        SharedStore.set(data, "snapshot")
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
        demo = false
    }

    static func forgetFolder() {
        SharedStore.set(nil, "folder")
        SharedStore.set(nil, "folderName")
    }

    static var hasFolder: Bool { SharedStore.data("folder") != nil }

    /// Showing made-up Macs (the welcome's "Look first" button), until a folder is chosen.
    static var demo: Bool {
        get { SharedStore.data("demo") != nil }
        set { SharedStore.set(newValue ? Data([1]) : nil, "demo") }
    }

    static func folder() -> URL? {
        guard let bookmark = SharedStore.data("folder") else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
        else { return nil }
        if stale, let fresh = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
            SharedStore.set(fresh, "folder")
        }
        return url
    }

    /// One pass over the folder, kept with what was known before for any Mac whose file is still coming from iCloud
    /// or could not be read this time. Nil when there is no folder or it cannot be listed. Call it off the main thread:
    /// iCloud may be asked to bring a file down.
    static func read(after previous: PhoneSnapshot?) -> PhoneSnapshot? {
        guard let folder = folder() else { return nil }
        let accessing = folder.startAccessingSecurityScopedResource()
        defer { if accessing { folder.stopAccessingSecurityScopedResource() } }
        let began = Date()
        var log = ["read: cached \(Diagnostics.describe(previous?.macs ?? [], at: began))"]
        log.append("before: " + Diagnostics.files(folder))
        let late = bringDown(folder)
        log.append(String(format: "brought down in %.1f s: ", Date().timeIntervalSince(began)) + Diagnostics.files(folder))
        let scan = RemoteFolder.scan(folder, ownID: nil)
        log.append(String(format: "scanned in %.1f s: ", Date().timeIntervalSince(began))
                   + "read \(Diagnostics.describe(scan.macs, at: Date())); downloading \(scan.downloading.count); "
                   + "problems \(scan.problems.map { "\($0.key.prefix(4)) \($0.value)" })")
        Diagnostics.append(log, in: folder)
        guard scan.listed else { return nil }
        var byID = Dictionary((previous?.demo == true ? [] : previous?.macs ?? []).map { ($0.id, $0) },
                              uniquingKeysWith: { a, _ in a })
        for mac in scan.macs {
            if let kept = byID[mac.id], kept.written > mac.written { continue }
            byID[mac.id] = mac
        }
        let items = (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.count
        return PhoneSnapshot(written: Date(), macs: Array(byID.values), items: items,
                             downloading: Array(Set(scan.downloading + late)).sorted(), problems: scan.problems)
    }

    /// Brings every Mac's newest file down from iCloud at once, so the scan after reads them from the iPhone. A folder
    /// with no status file listed is first asked for its list. Waits at most 12 s, however many Macs.
    @discardableResult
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

    /// What to show now: made-up Macs, the folder read now, or the last snapshot.
    static func current(readFolder: Bool) -> PhoneSnapshot? {
        if demo { return .demo(Date()) }
        let last = readSnapshot()
        if readFolder, let fresh = read(after: last) {
            write(fresh)
            return fresh
        }
        return last
    }
}

/// A temporary log, `.deskdash-iphone.log` in the chosen folder (a dot file: the Macs' readers skip it), so the time
/// the Macs take to show on a real iPhone can be read on a Mac. Only times, counts, the files' first four characters
/// and iCloud states: nothing a Mac reports.
enum Diagnostics {
    static let name = ".deskdash-iphone.log"
    static let who = Bundle.main.bundleIdentifier?.hasSuffix(".widgets") == true ? "widget" : "app"

    /// Each Mac as its id's first four characters and how old its status is.
    static func describe(_ macs: [RemoteStatus], at now: Date) -> String {
        macs.isEmpty ? "none" : macs.sorted { $0.id < $1.id }
            .map { "\($0.id.prefix(4)) \(Int(now.timeIntervalSince($0.written)))s old" }.joined(separator: ", ")
    }

    /// Each status file in the folder as its first four characters and its iCloud state.
    static func files(_ folder: URL) -> String {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).sorted()
        let shown = names.filter { RemoteFolder.entry($0) != nil }.map { name -> String in
            let url = folder.appendingPathComponent(name)
            let v = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey, .contentModificationDateKey,
                                                      .ubiquitousItemIsDownloadingKey])
            let state = v?.ubiquitousItemDownloadingStatus.map { $0.rawValue.replacingOccurrences(of: "NSURLUbiquitousItemDownloadingStatus", with: "") } ?? "-"
            let age = v?.contentModificationDate.map { "\(Int(Date().timeIntervalSince($0)))s" } ?? "?"
            let key = name.hasPrefix(".") ? "placeholder " + name.dropFirst().prefix(4) : String(name.prefix(4))
            return "\(key) \(state)\(v?.ubiquitousItemIsDownloading == true ? " downloading" : "") modified \(age) ago"
        }
        return "\(names.count) items [\(shown.joined(separator: "; "))]"
    }

    /// Adds the lines, stamped, keeping the last 400.
    static func append(_ lines: [String], in folder: URL) {
        let url = folder.appendingPathComponent(name)
        let stamp = ISO8601DateFormatter.string(from: Date(), timeZone: .current, formatOptions: [.withTime, .withColonSeparatorInTime])
        let old = (try? String(contentsOf: url, encoding: .utf8)) ?? ""
        let all = old.split(separator: "\n").map(String.init) + lines.map { "\(stamp) \(who) \($0)" }
        try? all.suffix(400).joined(separator: "\n").appending("\n").write(to: url, atomically: true, encoding: .utf8)
    }

    /// One line, with the folder opened for it.
    static func note(_ line: String) {
        guard let folder = PhoneShared.folder() else { return }
        let accessing = folder.startAccessingSecurityScopedResource()
        defer { if accessing { folder.stopAccessingSecurityScopedResource() } }
        append([line], in: folder)
    }
}
