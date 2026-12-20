import CryptoKit
import Foundation
import IOKit
import SystemConfiguration

// Other Macs, this Mac's side (RemoteStatus.swift has the file and the folder; docs/other-macs.md the setup): with
// `share.folder` set, `SharePublisher` writes this Mac's status there and `ShareReader` reads the others'. Both programs
// publish (`deskdash widgets` and the dock dashboard); only the widgets' feeder reads, for the Macs page.

extension RemoteStatus {
    mutating func includeUsage(_ history: TokenHistory?) {
        tokens = history?.report(at: written)
        usageGap = nil
        guard tokens == nil, let history else { return }
        if history.verified(at: written) { usageGap = .noRecords }
        else if history.scanWarning != nil { usageGap = .incomplete }
        else { usageGap = .unverified }
    }
}

/// This Mac's id in the shared folder, the status file's name: derived once from the hardware's platform UUID (hashed,
/// never the serial number or the UUID itself) and kept in `<state>/machine-id`, so renaming the Mac keeps its file.
enum MachineID {
    static var path: String { RemoteFolder.stateFolder + "/machine-id" }

    /// The kept id; made and kept when there is none yet and `create` is set, else only derived.
    static func current(create: Bool = true) -> String {
        if let id = RemoteFolder.ownID() { return id }
        let id = derive()
        if create {
            try? FileManager.default.createDirectory(atPath: RemoteFolder.stateFolder, withIntermediateDirectories: true)
            try? Data((id + "\n").utf8).write(to: URL(fileURLWithPath: path), options: .atomic)
        }
        return id
    }

    /// 16 hex digits of SHA-256 over the platform UUID; a random one where IOKit gives none.
    static func derive() -> String {
        let seed = platformUUID() ?? UUID().uuidString
        let digest = SHA256.hash(data: Data(("deskdash share " + seed).utf8))
        return digest.prefix(8).map { String(format: "%02x", $0) }.joined()
    }

    private static func platformUUID() -> String? {
        let service = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOPlatformExpertDevice"))
        guard service != 0 else { return nil }
        defer { IOObjectRelease(service) }
        return IORegistryEntryCreateCFProperty(service, "IOPlatformUUID" as CFString, kCFAllocatorDefault, 0)?
            .takeRetainedValue() as? String
    }
}

/// A relay's cadence is independent of the local system sampler. Never queue overlapping iCloud reads.
struct RelaySchedule {
    private var last: Date?
    private var running = false

    mutating func begin(at now: Date) -> Bool {
        guard !running else { return false }
        if let last, now >= last, now.timeIntervalSince(last) < 60 { return false }
        last = now
        running = true
        return true
    }

    mutating func finish() { running = false }
}

struct PublicationSchedule {
    enum Usage: Equatable { case ready, waiting, omit }

    /// Give an active scan a few ticks. A slow drive must not prevent system heartbeats.
    static func usage(at now: Date, started: Date?, enabled: Bool) -> Usage {
        guard enabled, let started else { return .ready }
        return (0..<5).contains(now.timeIntervalSince(started)) ? .waiting : .omit
    }

    static func interval(slow: Bool, config: Config) -> TimeInterval {
        let live = config.share.publish && config.share.activity &&
            config.agents.localTools.prefix(8).contains(where: \.publishesCounts)
        return slow && !live ? 300 : 60
    }

    static func needsRefresh(from old: Config, to current: Config) -> Bool {
        if old.share != current.share || old.limits != current.limits || old.tokens != current.tokens { return true }
        func reporting(_ agents: Config.Agents) -> Config.Agents {
            var copy = agents
            copy.localTools = agents.localTools.prefix(8).filter(\.publishesCounts).map { tool in
                var clean = tool
                clean.alias = ""
                clean.notifyOnZero = nil
                return clean
            }
            return copy
        }
        return reporting(old.agents) != reporting(current.agents)
    }

    private var checked: Date?
    // Honor the earlier deadline when switching to battery or locking the
    // display. Readers still expect the cadence in the last published file.
    private var nextInterval: TimeInterval = 60

    mutating func resume() { checked = nil }

    func due(at now: Date, every: TimeInterval) -> Bool {
        guard let checked, now >= checked else { return true }
        return now.timeIntervalSince(checked) >= min(nextInterval, every)
    }

    mutating func record(at now: Date, every: TimeInterval, retry: Bool) {
        checked = now
        nextInterval = retry ? min(60, every) : every
    }
}

extension Config.Share {
    /// Withhold both fields together. Legacy clients otherwise reconstruct
    /// activity counts from a partial list of named sessions.
    func activityReport(_ records: [AgentSession], complete: Bool) -> (RemoteStatus.Agents?, [WidgetFeed.Session]?) {
        guard activity, complete else { return (nil, nil) }
        var counts = RemoteStatus.Agents()
        for s in records { counts.record("\(s.state)") }
        guard sessionNames else { return (counts, nil) }
        return (counts, records.map {
            .init(kind: $0.kind.rawValue, name: $0.name, project: $0.project, state: "\($0.state)", since: $0.since,
                  detail: nil)
        })
    }

    /// Apply the publishing choices to this Mac before removing local source metadata.
    func outgoing(_ input: RemoteStatus) -> RemoteStatus {
        var result = input
        if !systemMetrics {
            result.system = nil
            result.battery = nil
        }
        if !activity { result.agents = nil; result.models = nil }
        if !activity || !sessionNames { result.sessions = nil }
        if !usage { result.tokens = nil; result.usageGap = nil }
        let permitted = input.meters?.all.filter { $0.source == nil ? allowances : customMeters } ?? []
        result.meters = permitted.isEmpty ? nil : MeterList(permitted)
        return result.sanitized()
    }
}

/// Background diagnostics never interpolate file paths, device labels or error descriptions.
/// The explicit local troubleshooting command can still identify the affected status file.
enum ShareDiagnostics {
    static func scan(_ pass: RemoteFolder.Scan) -> String {
        guard pass.listed else { return "share: folder unavailable" }
        return "share: reports=\(pass.macs.count) pending=\(pass.downloading.count) errors=\(pass.problems.count)"
    }

    static func failedWrite(_ error: Error, phone: Bool) -> String {
        let target = phone ? "phone" : "shared"
        return "share: \(target) write failed code=\((error as NSError).code)"
    }
}

/// Writes this Mac's `RemoteStatus` into `share.folder`: atomically, only when something changed (or when the last
/// write is three minutes old, so the others do not take this Mac for offline), and at most once a minute, or once in
/// five minutes while `slow` without shared live model counts (on battery, or nobody looking: the feeder keeps publishing then, since a Mac nobody looks
/// at is the one watched from afar). Off while `share.folder` is "" or `share.publish` is false. It never creates the
/// shared folder: a folder that is not there is logged once, and tried again each time. It also writes into the deskdash
/// iPhone app's own iCloud folder whenever this Mac has it (`RemoteFolder.phoneFolder`), `share.folder` or not, so an
/// iPhone finds the Macs with nothing to choose.
@MainActor
final class SharePublisher {
    private let dash: Dashboard
    private let meterFiles = MeterFiles()
    private var last: RemoteStatus?
    private var writtenAt = Date.distantPast
    private var schedule = PublicationSchedule()
    private var lastFolders = [URL]()
    private var reported: String?
    private let started = Date()
    /// Prefer five minutes on battery or when away unless sharing short-lived model samples.
    var slow = false
    /// A laptop's battery, from WidgetFeeder.
    var battery: WidgetFeed.Battery?
    /// Keep the machine id once made (false for `deskdash share`, which writes nothing).
    var keepsID = true

    init(dash: Dashboard) {
        RemoteFolder.allowEvictedFiles()
        self.dash = dash
    }

    var every: TimeInterval { PublicationSchedule.interval(slow: slow, config: dash.config) }

    func configurationChanged(from old: Config) {
        if old.share != dash.config.share { relayTask?.cancel() }
        if PublicationSchedule.needsRefresh(from: old, to: dash.config) { resume() }
    }
    /// Whether there is somewhere to write: `share.folder`, or the iPhone app's folder (a directory listing: not every second).
    var enabled: Bool { dash.config.share.publish && !targets(phone: RemoteFolder.phoneFolder).isEmpty }

    /// Where to write: `share.folder` (even when it is not there, to say so) and the iPhone app's folder.
    private func targets(phone: URL?) -> [URL] {
        var urls: [URL] = []
        if !dash.config.share.folder.isEmpty {
            urls.append(URL(fileURLWithPath: RemoteFolder.expand(dash.config.share.folder), isDirectory: true))
        }
        if let phone, !urls.contains(where: { $0.standardizedFileURL == phone.standardizedFileURL }) {
            urls.append(phone)
        }
        return urls
    }

    /// Whether a check is due: the caller may refresh what it publishes first.
    func due(_ now: Date = Date()) -> Bool { dash.config.share.publish && schedule.due(at: now, every: every) }

    func resume() {
        schedule.resume()
        last = nil
    }

    private var relaySchedule = RelaySchedule()
    private var relayTask: Task<Void, Never>?

    func relayTick(_ now: Date = Date()) {
        let share = dash.config.share
        guard share.publish, !share.folder.isEmpty, relaySchedule.begin(at: now) else { return }
        let source = URL(fileURLWithPath: RemoteFolder.expand(share.folder), isDirectory: true)
        let own = MachineID.current(create: keepsID)
        let work = Task.detached(priority: .utility) {
            guard !Task.isCancelled, let phone = RemoteFolder.phoneFolder,
                  source.standardizedFileURL != phone.standardizedFileURL else { return }
            RemoteFolder.relay(from: source, to: phone, ownID: own)
        }
        relayTask = work
        Task { [weak self] in
            await work.value
            self?.relayTask = nil
            self?.relaySchedule.finish()
        }
    }

    /// Called once a second.
    func tick(_ now: Date = Date(), scanningSince: Date?) {
        relayTick(now)
        // Not before the first system sample (or half a minute, where there is none): a status without figures is news to nobody.
        guard due(now), dash.stats != nil || now.timeIntervalSince(started) > 30 else { return }
        publish(now, scanningSince: scanningSince)
    }

    func publish(_ now: Date = Date(), scanningSince: Date?) {
        guard dash.config.share.publish else { return }
        RemoteFolder.allowEvictedFiles()
        let usage = PublicationSchedule.usage(at: now, started: scanningSince, enabled: dash.config.share.usage)
        guard usage != .waiting else { return }
        let phone = RemoteFolder.phoneFolder
        let folders = targets(phone: phone)
        schedule.record(at: now, every: every, retry: usage == .omit || folders.isEmpty)
        guard !folders.isEmpty else {
            last = nil
            return
        }
        var status = build(now)
        if usage == .omit { status.tokens = nil; status.usageGap = .scanning }
        if reported == nil, folders == lastFolders, now >= writtenAt, let last, last.sameAs(status), now.timeIntervalSince(writtenAt) < max(every, 180) { return }
        var problem: String?
        var wrote = false
        for folder in folders {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDir), isDir.boolValue else {
                problem = "share: publication folder unavailable"
                continue
            }
            let url = folder.appendingPathComponent(RemoteFolder.fileName(status.id))
            do {
                let direct = folder.standardizedFileURL == phone?.standardizedFileURL
                try RemoteFolder.publishReport(status.encodedReport(delivery: direct ? .direct : nil), to: url)
                wrote = true
            } catch {
                RemoteFolder.prepareForRetry(url)
                problem = ShareDiagnostics.failedWrite(error, phone: folder.standardizedFileURL == phone?.standardizedFileURL)
            }
        }
        if wrote && problem == nil {
            lastFolders = folders
            last = status
            writtenAt = now
        }
        if let problem {
            schedule.record(at: now, every: every, retry: true)
            once(problem)
        } else {
            if reported != nil { log("share: publishing resumed targets=\(folders.count)") }
            reported = nil
        }
    }

    private func once(_ message: String) {
        guard reported != message else { return }
        reported = message
        log(message)
    }

    /// What this Mac tells the others now.
    func build(_ now: Date = Date()) -> RemoteStatus {
        let cfg = dash.config.share
        let system = cfg.systemMetrics ? WidgetExporter.system(dash) : nil
        let (counts, sessions) = cfg.activityReport(dash.sessions, complete: dash.activityComplete)
        let builtIn = dash.limits.flatMap { $0.meters(dash.config.limits) }
        let custom = cfg.customMeters ? meterFiles.read(after: Set(builtIn.map(\.id))) : []
        let models = LocalTool.shared(dash.config.agents.localTools, dash.toolReadings, at: now)
        var status = RemoteStatus(id: MachineID.current(create: keepsID), name: Self.name(cfg), written: now, every: every,
                                  system: system, battery: battery, agents: counts, models: models, sessions: sessions,
                                  meters: builtIn + custom, build: .current)
        if cfg.usage { status.includeUsage(dash.tokens) }
        return cfg.outgoing(status)
    }

    /// `share.name`, else the computer's name as System Settings → General → Sharing gives it.
    static func name(_ cfg: Config.Share) -> String {
        let set = cfg.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !set.isEmpty { return String(set.prefix(60)) }
        return (SCDynamicStoreCopyComputerName(nil, nil) as String?) ?? Host.current().localizedName ?? "Mac"
    }
}

/// Reads the other Macs' statuses from `share.folder` once a minute, off the main thread (iCloud may make a read wait
/// while it brings a file down), and hands them on: `macs`, every one read, this Mac's own left out. A file it cannot
/// read is logged once per problem; a placeholder is asked for and read on a later pass.
@MainActor
final class ShareReader {
    private let dash: Dashboard
    private(set) var macs: [RemoteStatus] = []
    private var reading = false
    private var retry = ReportRetry()
    private var folderFor = ""
    private var lastDiagnostic: String?
    private var unlistedSince: Date?
    /// Called on the main actor after each pass.
    var changed: (([RemoteStatus]) -> Void)?

    private let ownID: (Bool) -> String

    init(dash: Dashboard, ownID: @escaping (Bool) -> String = MachineID.current) {
        RemoteFolder.allowEvictedFiles()
        self.dash = dash
        self.ownID = ownID
    }

    /// Normal reads are one minute apart. Retry incomplete reads sooner.
    func tick(_ now: Date = Date()) {
        guard !reading, retry.due(at: now, normal: 60) || folderFor != dash.config.share.folder else { return }
        refresh()
    }

    /// Reads now. `then` runs on the main actor once this pass is over (at once when there is nothing to read, and
    /// not at all when a pass is already under way): the feeder, back from a pause, redraws with what it found.
    func refresh(then: (() -> Void)? = nil) {
        guard !reading else { return }
        let setting = dash.config.share.folder
        let folder = RemoteFolder.shared(setting)  // the iPhone app's folder while the setting is ""
        if folderFor != setting {
            folderFor = setting
            lastDiagnostic = nil
            unlistedSince = nil
            if !macs.isEmpty { macs = []; changed?(macs) }
        }
        guard !folder.isEmpty else {
            accept(RemoteFolder.Scan())
            then?()
            return
        }
        reading = true
        let url = URL(fileURLWithPath: RemoteFolder.expand(folder), isDirectory: true)
        let own = ownID(dash.config.share.publish)
        Task {
            let scan = await Task.detached(priority: .utility) { RemoteFolder.scan(url, ownID: own) }.value
            reading = false
            guard dash.config.share.folder == setting else {
                refresh(then: then)
                return
            }
            accept(scan)
            then?()
        }
    }

    private func accept(_ scan: RemoteFolder.Scan) {
        let now = Date()
        retry.record(pending: !scan.listed || !scan.downloading.isEmpty || !scan.problems.isEmpty, at: now)
        unlistedSince = scan.listed ? nil : min(unlistedSince ?? now, now)
        let diagnostic = ShareDiagnostics.scan(scan)
        if lastDiagnostic != diagnostic {
            log(diagnostic)
            lastDiagnostic = diagnostic
        }
        let next = Self.merge(macs, scan, unlistedFor: unlistedSince.map { now.timeIntervalSince($0) } ?? 0, now: now)
        if next != macs {
            macs = next
            changed?(macs)
        }
    }

    /// How long a folder that cannot be listed keeps the Macs last read from it.
    nonisolated static let keepUnlisted: TimeInterval = 600

    /// The Macs to show after a pass. A Mac whose file could not be read on this pass, or is only on its way down
    /// from iCloud (a Mac just woken finds the others' files replaced), keeps what it last said: one bad pass must
    /// not take it off the widgets. So does every Mac while the folder cannot be listed, for `keepUnlisted`. A Mac
    /// kept this way turns to offline by itself, by its age, if the passes keep failing.
    nonisolated static func merge(_ previous: [RemoteStatus], _ scan: RemoteFolder.Scan, unlistedFor: TimeInterval = 0, now: Date = Date())
        -> [RemoteStatus] {
        let previous = previous.filter { $0.plausible(at: now) }
        guard scan.listed else { return unlistedFor < keepUnlisted ? previous : [] }
        return scan.reconciled(with: previous, at: now)
    }
}

/// `deskdash share`: what this Mac would publish, and what the folder holds, for checking without the app.
enum ShareReport {
    @MainActor
    static func report(_ config: Config) async -> String {
        let cfg = config.share
        let dash = Dashboard(config: config)
        let stats = SystemStatsService(dash: dash)
        await stats.prime()
        if !config.tokens.claude.isEmpty || !config.tokens.codex.isEmpty {
            fputs("counting today's tokens (the first count reads every log once; it can take a minute)…\n", stderr)
        }
        AgentsService(dash: dash).scan(alerts: false)
        await TokensService(dash: dash).scanOnce(config.tokens)
        await LimitsService(dash: dash).readOnce(config.limits)
        let publisher = SharePublisher(dash: dash)
        publisher.keepsID = false
        publisher.battery = WidgetFeeder.battery(lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled)
        publisher.slow = publisher.battery.map { !$0.onPower } ?? false
        let status = publisher.build()

        var lines: [String] = []
        let kept = RemoteFolder.ownID() != nil
        lines.append("machine id: \(status.id)" + (kept ? " (\(MachineID.path))" : " (derived; kept in \(MachineID.path) on the first publish)"))
        if cfg.folder.isEmpty {
            if RemoteFolder.phoneFolder != nil {
                lines.append(cfg.publish ? "Publishing to the automatic iCloud folder." : "Publishing is off.")
            } else {
                lines.append("No shared folder is available.")
            }
        } else {
            let folder = URL(fileURLWithPath: RemoteFolder.expand(cfg.folder), isDirectory: true)
            lines.append("folder: \(folder.path)")
            lines.append(cfg.publish ? "publishes, every \(Int(publisher.every)) s while something changes, to "
                + folder.appendingPathComponent(RemoteFolder.fileName(status.id)).path : "share.publish is false: reads only")
        }
        lines.append("")
        lines.append("What this Mac would publish" + (cfg.sessionNames ? "" : " (session counts only: share.sessionNames is false)") + ":")
        let encoder = RemoteStatus.coder().0
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        if let data = try? encoder.encode(status) {
            lines.append(String(decoding: data, as: UTF8.self))
            lines.append("(\(data.count) bytes)")
        }
        guard !cfg.folder.isEmpty else { return lines.joined(separator: "\n") }

        let folder = URL(fileURLWithPath: RemoteFolder.expand(cfg.folder), isDirectory: true)
        let scan = await Task.detached { RemoteFolder.scan(folder, ownID: status.id) }.value
        lines.append("")
        guard scan.listed else {
            lines.append("Cannot list \(folder.path): not there, or macOS has not let this program read it yet.")
            return lines.joined(separator: "\n")
        }
        let now = Date()
        let shown = Set(RemoteFolder.shown(scan.macs, at: now).map(\.id))
        lines.append("Other Macs in the folder: \(scan.macs.count)")
        for mac in RemoteFolder.shown(scan.macs, at: now) + scan.macs.filter({ !shown.contains($0.id) }) {
            let age = now.timeIntervalSince(mac.written)
            var parts = [mac.offline(at: now) ? "offline, last wrote \(Fmt.ago(age))" : "online, wrote \(Fmt.ago(age))"]
            if let s = mac.system {
                parts.append("CPU " + (s.cpu.map { "\(Int(($0 * 100).rounded()))%" } ?? "–"))
                if let t = s.temperature { parts.append("\(Int(t.rounded()))°C") }
                parts.append("memory \(Int((s.memory * 100).rounded()))%")
            }
            if let a = mac.reportedActivity { parts.append("agents: \(a.waiting) need you, \(a.working) working") }
            if let t = mac.currentTokens(at: now) { parts.append("tokens today \(Fmt.tokens(t.today))") }
            if let m = mac.meters?.all, !m.isEmpty { parts.append("\(m.count) meter\(m.count == 1 ? "" : "s")") }
            if !shown.contains(mac.id) { parts.append("left out of the widgets (over 30 days)") }
            lines.append("  \(mac.name) [\(mac.id)]: " + parts.joined(separator: ", "))
        }
        for file in scan.downloading { lines.append("  \(file): only in iCloud so far; asked for it, read on a later pass") }
        for (file, problem) in scan.problems.sorted(by: { $0.key < $1.key }) { lines.append("  \(file): \(problem)") }
        let merged = RemoteStatus.merge(status.meters?.all ?? [], scan.macs)
        let taken = zip(status.meters?.all ?? [], merged).filter { $0 != $1 }.map(\.1.id)
        if !taken.isEmpty { lines.append("Meters a newer report from another Mac would update here: " + taken.joined(separator: ", ")) }
        return lines.joined(separator: "\n")
    }
}

private extension Fmt {
    static func ago(_ seconds: TimeInterval) -> String {
        let s = max(0, Int(seconds))
        if s < 90 { return "\(s) s ago" }
        if s < 5400 { return "\(s / 60) min ago" }
        if s < 2 * 86400 { return "\(s / 3600) h ago" }
        return "\(s / 86400) days ago"
    }
}
