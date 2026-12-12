import Foundation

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

/// The app group the app and its widgets share: the folder's bookmark, the last snapshot, the settings.
enum PhoneShared {
    /// From the Info.plist (`DeskdashAppGroup`), which a device build sets to the group of its own IDs
    /// (scripts/build-phone.sh --device).
    static let group = Bundle.main.object(forInfoDictionaryKey: "DeskdashAppGroup") as? String ?? "group.local.deskdash.phone"
    static let snapshotFile = "snapshot.json"

    static var defaults: UserDefaults { UserDefaults(suiteName: group) ?? .standard }

    static var container: URL {
        FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    }

    // MARK: the snapshot

    static func readSnapshot() -> PhoneSnapshot? {
        let (_, decoder) = RemoteStatus.coder()
        guard let data = try? Data(contentsOf: container.appendingPathComponent(snapshotFile)) else { return nil }
        return try? decoder.decode(PhoneSnapshot.self, from: data)
    }

    static func write(_ snapshot: PhoneSnapshot) {
        let (encoder, _) = RemoteStatus.coder()
        try? FileManager.default.createDirectory(at: container, withIntermediateDirectories: true)
        guard let data = try? encoder.encode(snapshot) else { return }
        try? data.write(to: container.appendingPathComponent(snapshotFile), options: .atomic)
    }

    // MARK: the folder

    /// The chosen folder's name, for the settings.
    static var folderName: String? { defaults.string(forKey: "folderName") }

    static func remember(folder url: URL) throws {
        let accessing = url.startAccessingSecurityScopedResource()
        defer { if accessing { url.stopAccessingSecurityScopedResource() } }
        let bookmark = try url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil)
        defaults.set(bookmark, forKey: "folder")
        defaults.set(url.lastPathComponent, forKey: "folderName")
        defaults.removeObject(forKey: "demo")
    }

    static func forgetFolder() {
        defaults.removeObject(forKey: "folder")
        defaults.removeObject(forKey: "folderName")
    }

    static var hasFolder: Bool { defaults.data(forKey: "folder") != nil }

    /// Showing made-up Macs (the welcome's "Look first" button), until a folder is chosen.
    static var demo: Bool {
        get { defaults.bool(forKey: "demo") }
        set { defaults.set(newValue, forKey: "demo") }
    }

    static func folder() -> URL? {
        guard let bookmark = defaults.data(forKey: "folder") else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: bookmark, options: [], relativeTo: nil, bookmarkDataIsStale: &stale)
        else { return nil }
        if stale, let fresh = try? url.bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) {
            defaults.set(fresh, forKey: "folder")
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
        let scan = RemoteFolder.scan(folder, ownID: nil)
        guard scan.listed else { return nil }
        var byID = Dictionary((previous?.demo == true ? [] : previous?.macs ?? []).map { ($0.id, $0) },
                              uniquingKeysWith: { a, _ in a })
        for mac in scan.macs {
            if let kept = byID[mac.id], kept.written > mac.written { continue }
            byID[mac.id] = mac
        }
        return PhoneSnapshot(written: Date(), macs: Array(byID.values))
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
