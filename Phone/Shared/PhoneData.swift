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

    /// The time the app judges the Macs offline at: now, but no later than 90 s after this iPhone last read the folder.
    /// Opened on a snapshot read ten minutes ago, the app would otherwise call every Mac offline until its next read,
    /// seconds later. The widgets judge at now: between their reads, time passing is how a Mac that stopped shows.
    func judged(_ now: Date) -> Date { Self.judgesAtRead ? min(now, written.addingTimeInterval(90)) : now }

    /// Set by the app as it starts; never in the widgets.
    nonisolated(unsafe) static var judgesAtRead = false

    /// Whether `mac` is offline, as of this iPhone's last read (`judged`).
    func offline(_ mac: RemoteStatus, at now: Date) -> Bool { mac.offline(at: judged(now)) }

    /// The Macs to show: heard from within a month, online first, then the ones waiting on the person, then by name.
    func shown(at now: Date) -> [RemoteStatus] {
        let hidden = PhoneShared.settings.hidden
        return macs.filter { now.timeIntervalSince($0.written) < RemoteStatus.forgetAfter && !hidden.contains($0.id) }
            .sorted { a, b in
                let (ao, bo) = (offline(a, at: now), offline(b, at: now))
                if ao != bo { return !ao }
                let (aw, bw) = (a.agents?.waiting ?? 0, b.agents?.waiting ?? 0)
                if aw != bw { return aw > bw }
                return a.name.localizedStandardCompare(b.name) == .orderedAscending
            }
    }

    /// Sessions waiting on the person, across the Macs that are online.
    func waiting(at now: Date) -> Int {
        shown(at: now).filter { !offline($0, at: now) }.reduce(0) { $0 + ($1.agents?.waiting ?? 0) }
    }

    /// Every Mac's sessions, with its Mac's name, the ones waiting first, then working, done, idle; newest first.
    func sessions(at now: Date) -> [(mac: String, session: WidgetFeed.Session)] {
        let order = ["waiting": 0, "working": 1, "done": 2, "idle": 3]
        return shown(at: now).filter { !offline($0, at: now) }
            .flatMap { mac in (mac.sessions ?? []).map { (mac: mac.name, session: $0) } }
            .sorted { a, b in
                let (oa, ob) = (order[a.session.state] ?? 4, order[b.session.state] ?? 4)
                return oa != ob ? oa < ob : a.session.since > b.session.since
            }
    }

    /// The plan meters every Mac reports, merged (the newest reading of each wins), as the Macs' own widgets do.
    var meters: [Meter] { RemoteStatus.merge([], macs) }

    /// The tokens every Mac counted: today's from the Macs heard from today, the last 7 days' from every Mac, by agent
    /// and by Mac (the Macs with any, most first).
    func tokens(at now: Date) -> TokenTotals {
        var t = TokenTotals()
        for mac in shown(at: now) {
            guard let tokens = mac.tokens, tokens.today > 0 || tokens.week > 0 else { continue }
            let today = Calendar.current.isDate(mac.written, inSameDayAs: now) ? tokens.today : 0
            t.today += today
            t.week += tokens.week
            if today > 0 { for (agent, n) in tokens.byAgent { t.byAgent[agent, default: 0] += n } }
            for (agent, n) in tokens.weekByAgent { t.weekByAgent[agent, default: 0] += n }
            t.macs.append(.init(name: mac.name, today: today, week: tokens.week))
        }
        t.macs.sort { ($0.today, $0.week) > ($1.today, $1.week) }
        return t
    }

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
            note("chosen folder: the bookmark does not resolve (\(error.localizedDescription))" + (usesCloud ? ", forgotten" : ""))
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
    /// folder was not read. Only folder names, counts and errors: nothing from the files.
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
        var kept = ((try? String(contentsOf: url, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
        kept.append("\(time.string(from: Date())) \(who) " + lines.joined(separator: "; "))
        try? (kept.suffix(300).joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    }

    /// One pass over the folders (`folders`), each Mac's newest file kept, and what was known before for any Mac whose
    /// file is still coming from iCloud or could not be read this time. The settings and the "seen" mark go into the
    /// first folder only. Nil when there is no folder or none can be listed. Call it off the main thread: iCloud may be
    /// asked to bring a file down.
    static func read(after previous: PhoneSnapshot?) -> PhoneSnapshot? {
        let all = folders()
        guard let primary = all.first else { return nil }
        var byID = Dictionary((previous?.demo == true ? [] : previous?.macs ?? []).map { ($0.id, $0) },
                              uniquingKeysWith: { a, _ in a })
        var listed = false, items = 0, macs = Set<String>()
        var downloading: [String] = [], problems: [String: String] = [:]
        for folder in all {
            let accessing = folder.startAccessingSecurityScopedResource()
            defer { if accessing { folder.stopAccessingSecurityScopedResource() } }
            let late = bringDown(folder)
            let scan = RemoteFolder.scan(folder, ownID: nil)
            let name = folder == primary && usesCloud ? "iCloud folder" : "chosen folder \(folder.lastPathComponent)"
            guard scan.listed else {
                var why = ""
                do { _ = try FileManager.default.contentsOfDirectory(atPath: folder.path) } catch { why = " (\(error.localizedDescription))" }
                note("\(name): access \(accessing ? "granted" : "not granted"), not listed\(why)")
                continue
            }
            note("\(name): access \(accessing ? "granted" : "not granted"), \(scan.macs.count) Macs, "
                 + "\(scan.downloading.count + late.count) downloading, \(scan.problems.count) problems")
            listed = true
            if folder == primary { syncSettings(folder) }
            defer { if folder == primary { markSeen(folder, macs: macs.count) } }
            for mac in scan.macs {
                macs.insert(mac.id)
                if let kept = byID[mac.id], kept.written > mac.written { continue }
                byID[mac.id] = mac
            }
            items += (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.count ?? 0
            downloading += scan.downloading + late
            problems.merge(scan.problems) { a, _ in a }
        }
        do {
            let accessing = primary.startAccessingSecurityScopedResource()
            defer { if accessing { primary.stopAccessingSecurityScopedResource() } }
            writeTrace(to: primary)
        }
        guard listed else { return nil }
        return PhoneSnapshot(written: Date(), macs: Array(byID.values), items: items,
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

    private static func keep(_ s: PhoneSettings) {
        if let data = try? PhoneSettings.coder().0.encode(s) { SharedStore.set(data, "settings") }
        settingsLock.lock()
        cached = s
        settingsLock.unlock()
    }

    /// A change made on this iPhone: kept, and written into the folder for the Macs, off the main thread.
    @discardableResult
    static func change(_ edit: (inout PhoneSettings) -> Void) -> PhoneSettings {
        var s = settings
        edit(&s)
        s.changed = Date()
        s.changedBy = "iPhone"
        keep(s)
        DispatchQueue.global(qos: .utility).async {
            guard let folder = folder() else { return }
            let accessing = folder.startAccessingSecurityScopedResource()
            defer { if accessing { folder.stopAccessingSecurityScopedResource() } }
            try? s.write(to: folder)
        }
        return s
    }

    /// The folder's settings replace this iPhone's when they changed later (on a Mac, or on another iPhone); this
    /// iPhone's go into the folder when they changed later (a change made while the folder could not be written).
    private static func syncSettings(_ folder: URL) {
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
        let mine = settings
        if let there, there.changed > mine.changed {
            keep(there)
        } else if mine.changed > (there?.changed ?? .distantPast) {
            try? mine.write(to: folder)
        }
    }

    nonisolated(unsafe) private static var lastSeen = Date.distantPast

    /// Tells the Macs this iPhone reads the folder (settings/phone-seen.json), at most every 5 minutes.
    private static func markSeen(_ folder: URL, macs: Int) {
        guard Date().timeIntervalSince(lastSeen) >= 300 else { return }
        lastSeen = Date()
        let build = Bundle.main.object(forInfoDictionaryKey: "DeskdashCommit") as? String
        try? PhoneSeen(read: lastSeen, macs: macs, build: build).write(to: folder)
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

    /// What to show now: made-up Macs, the folder read now, or the last snapshot.
    /// Also takes up the settings as the app last kept them, and their language (for the widgets, whose process may
    /// outlive a change in the app).
    static func current(readFolder: Bool) -> PhoneSnapshot? {
        reloadSettings()
        Words.use(settings.language)
        if demo { return .demo(Date()) }
        let last = readSnapshot()
        if readFolder, let fresh = read(after: last) {
            write(fresh)
            return fresh
        }
        return last
    }
}

/// The tokens of every Mac together (`PhoneSnapshot.tokens`).
struct TokenTotals: Equatable {
    struct Mac: Equatable {
        var name: String
        var today: Int
        var week: Int
    }

    var today = 0
    var week = 0
    var byAgent: [String: Int] = [:]
    var weekByAgent: [String: Int] = [:]
    var macs: [Mac] = []

    /// The agents to show, Claude and Codex first, then the others by name; only those with any.
    func agents(week: Bool) -> [(agent: String, tokens: Int)] {
        let counts = week ? weekByAgent : byAgent
        return (["claude", "codex"] + counts.keys.sorted().filter { $0 != "claude" && $0 != "codex" })
            .compactMap { a in counts[a].flatMap { $0 > 0 ? (a, $0) : nil } }
    }
}
