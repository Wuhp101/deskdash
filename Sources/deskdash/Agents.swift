import Foundation

/// One Claude Code or Codex session as the display shows it.
struct AgentSession: Identifiable, Equatable, Comparable, Sendable {
    enum Kind: String, Sendable {
        case claude, codex, other

        var title: String {
            switch self {
            case .claude: "Claude Code"
            case .codex: "Codex"
            case .other: "An agent"
            }
        }
    }

    enum State: Int, Comparable, Sendable {
        case waiting, failed, interrupted, working, done, replyEnded, cancelled, unknown, idle  // display order: what needs you first

        static func < (a: State, b: State) -> Bool { a.rawValue < b.rawValue }

        var label: String {
            switch self {
            case .waiting: L10n.t("NEEDS YOU")
            case .working: L10n.t("WORKING")
            case .done: L10n.t("DONE")
            case .failed: Words.t("[agent] Failed")
            case .cancelled: Words.t("[agent] Cancelled")
            case .interrupted: Words.t("[agent] Interrupted")
            case .replyEnded: Words.t("[agent] Reply ended")
            case .unknown: Words.t("[agent] Unknown")
            case .idle: L10n.t("IDLE")
            }
        }
    }

    let id: String
    let kind: Kind
    let name: String
    let project: String
    let state: State
    let since: Date  // when it entered `state`
    let detail: String?  // what it waits for ("permission prompt"), or the tool it is running

    // Repeated activity can be newer evidence without starting a new wait or work interval.
    var updatedAt: Date? = nil
    var evidenceTime: Date { updatedAt ?? since }

    /// Waiting: longest wait first. Everything else: most recent change first.
    static func < (a: AgentSession, b: AgentSession) -> Bool {
        if a.state != b.state { return a.state < b.state }
        if a.since == b.since { return a.id < b.id }
        return a.state == .waiting ? a.since < b.since : a.since > b.since
    }

    static func demo(now: Date) -> [AgentSession] {
        [
            AgentSession(id: "demo-1", kind: .claude, name: "Fix the flaky login test", project: "web-app",
                         state: .waiting, since: now - 95, detail: "permission prompt"),
            AgentSession(id: "demo-2", kind: .codex, name: "Move the API to v2", project: "api-server",
                         state: .working, since: now - 840, detail: "Bash"),
            AgentSession(id: "demo-3", kind: .claude, name: "Write the release notes", project: "docs",
                         state: .done, since: now - 240, detail: nil),
        ]
    }
}

/// Remember transitions across a missed poll without keeping missing sessions on screen.
struct SessionTracker {
    private var previous: [String: (state: AgentSession.State, since: Date, evidence: Date, observed: Date)] = [:]
    private var baselined = false

    mutating func observe(_ records: [AgentSession], now: Date, complete: Bool = true) -> (sessions: [AgentSession], waiting: Bool, finished: Bool) {
        previous = previous.filter { $0.value.evidence <= now + 60 && now.timeIntervalSince($0.value.observed) < 86400 }
        let valid = records.filter { $0.evidenceTime <= now + 60 && $0.since <= $0.evidenceTime }
        func conflict(_ record: AgentSession, since: Date) -> AgentSession {
            AgentSession(id: record.id, kind: record.kind, name: "", project: "", state: .unknown,
                         since: max(since, record.since), detail: nil, updatedAt: record.evidenceTime)
        }
        let latest = Dictionary(valid.map { ($0.id, $0) }, uniquingKeysWith: { a, b in
            if a.evidenceTime != b.evidenceTime { return a.evidenceTime > b.evidenceTime ? a : b }
            // A different start time cannot break a tie between contradictory reports.
            guard a.state == b.state else { return conflict(a, since: b.since) }
            return a.since >= b.since ? a : b
        })
        var waiting = false, finished = false
        var sessions = [AgentSession]()
        for var s in latest.values {
            let before = previous[s.id]
            if let before {
                if s.evidenceTime < before.evidence { continue }
                if s.evidenceTime == before.evidence {
                    // The same record can age out without a new event. Otherwise
                    // disagreement remains unknown until a newer observation.
                    if s.state != before.state && !(s.state == .idle && before.state != .unknown && s.since == before.since) {
                        s = conflict(s, since: before.since)
                    }
                }
            }
            sessions.append(s)
            // A later heartbeat can describe a state that started before our
            // previous observation. It cannot establish a new transition.
            if baselined && (before.map { s.evidenceTime > $0.evidence && s.since >= $0.evidence } ?? true) {
                if s.state == .waiting && (before?.state != .waiting || before?.since != s.since) { waiting = true }
                if s.state == .done && before?.state == .working { finished = true }
            }
            previous[s.id] = (s.state, s.since, s.evidenceTime, now)
        }
        // Recovering an unreadable registry is not an agent transition.
        if complete && latest.count == sessions.count && valid.count == records.count { baselined = true }
        return (sessions.sorted(), waiting, finished)
    }
}

/// Polls where agents record their state:
///  - Claude Code keeps ~/.claude/sessions/<pid>.json for every live session (desktop app, terminal, --bg),
///    with status busy | idle | waiting and what it is waiting for. Read-only; no hooks needed.
///  - hooks/agent-status.sh writes <stateDir>/<agent>-<session>.json from Codex's (or Claude's) lifecycle hooks.
@MainActor
final class AgentsService {
    private let dash: Dashboard
    private var task: Task<Void, Never>?
    private var tracker = SessionTracker()
    private var registries = Registries()
    typealias ToolProbe = @Sendable (LocalTool, LocalTool.Reading?) async -> LocalTool.Reading
    private let probe: ToolProbe
    private(set) var probing: Task<Void, Never>?
    private var tools: [LocalTool] = []
    private var toolAlerts = LocalToolAlerts()
    private var lastSources: Config.Agents?

    init(dash: Dashboard, probe: @escaping ToolProbe = { await $0.probe(previous: $1) }) {
        self.dash = dash
        self.probe = probe
    }

    func start() {
        task = Task {
            while !Task.isCancelled {
                scan()
                monitorTools()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    func reconfigure(from previous: Config.Agents) {
        let current = dash.config.agents
        if previous.claude != current.claude || previous.codex != current.codex ||
           previous.otherHooks != current.otherHooks || previous.stateDir != current.stateDir {
            scan(alerts: false)
        }
        toolAlerts.configure(current.localTools)
        monitorTools()
    }

    /// A short sleep can fit inside the normal polling and freshness windows.
    /// Never carry an in-flight response or a zero-crossing baseline across wake.
    func resumeTools() {
        toolAlerts = LocalToolAlerts()
        monitorTools(restart: true)
    }

    private func monitorTools(restart: Bool = false) {
        let sources = dash.config.agents.localTools.prefix(8).filter(\.enabled).map(\.probeConfiguration)
        guard restart || sources != tools else { return }
        // An unrelated source edit must not erase the freshness baseline of an
        // unchanged endpoint. Revocation, port changes and wake still reset it.
        let previousSources = tools
        tools = sources
        probing?.cancel()
        probing = nil
        dash.toolReadings = restart ? [] : dash.toolReadings.filter { reading in
            previousSources.contains(where: reading.matches) && sources.contains(where: reading.matches)
        }
        guard !sources.isEmpty else { return }
        probing = Task { [weak self, dash, probe] in
            while !Task.isCancelled {
                let previous = dash.toolReadings
                let readings = await withTaskGroup(of: LocalTool.Reading.self) { group in
                    for source in sources {
                        let old = previous.first { $0.matches(source) }
                        group.addTask { await probe(source, old) }
                    }
                    var results = [LocalTool.Reading]()
                    for await result in group { results.append(result) }
                    return results
                }
                guard !Task.isCancelled else { return }
                dash.toolReadings = readings
                let now = Date()
                if let events = self?.toolAlerts.observe(readings, sources: dash.config.agents.localTools,
                                                         at: now, quiet: dash.quiet(at: now)) {
                    for field in LocalTool.Count.allCases where events.contains(field) {
                        Notifier.post(.localZero(field), sound: "")
                    }
                }
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    func scan(alerts: Bool = true) {
        let cfg = dash.config.agents
        let now = Date()
        if let old = lastSources, old.claude != cfg.claude || old.codex != cfg.codex ||
            old.otherHooks != cfg.otherHooks || old.stateDir != cfg.stateDir {
            tracker = SessionTracker()
            registries = Registries()
        }
        lastSources = cfg
        let scan = registries.read(cfg, home: WidgetFeed.home, now: now)
        let events = tracker.observe(scan.sessions, now: now, complete: scan.complete)
        let found = events.sessions
        let complete = scan.complete && Set(scan.sessions.map(\.id)).count == found.count
        if dash.activityComplete != complete { dash.activityComplete = complete }
        let becameWaiting = events.waiting
        let finished = events.finished
        if found != dash.sessions { dash.sessions = found }
        guard alerts else { return }
        if becameWaiting {
            dash.alert(.waiting)
        } else if finished {
            dash.alert(.done)
        }
    }

    /// A never-installed optional source can be absent. Once observed, its
    /// disappearance must not turn a partial scan into a confirmed zero.
    struct Registries {
        private var observed = Set<String>()

        @MainActor mutating func read(_ cfg: Config.Agents, home: String, now: Date) -> (sessions: [AgentSession], complete: Bool) {
            var sessions = [AgentSession]()
            var readable = false
            var failed = false
            func inspect(_ path: String, claude: Bool) {
                let fd = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
                guard fd >= 0 else {
                    let missing = errno == ENOENT
                    let custom = !claude && cfg.stateDir != Config.Agents().stateDir
                    if !missing || custom || observed.contains(path) { failed = true }
                    return
                }
                guard let directory = fdopendir(fd) else { close(fd); failed = true; return }
                defer { closedir(directory) }
                observed.insert(path)
                readable = true
                var names = [String]()
                while true {
                    errno = 0
                    guard let entry = readdir(directory) else {
                        if errno != 0 { failed = true }
                        break
                    }
                    let name = withUnsafeBytes(of: &entry.pointee.d_name) {
                        String(bytes: $0.prefix { $0 != 0 }, encoding: .utf8)
                    }
                    guard let name else { failed = true; continue }
                    if name.hasSuffix(".json") { names.append(name) }
                }
                if claude {
                    sessions += AgentsService.claudeSessions(cfg, now: now, fd: dirfd(directory), names: names, failed: &failed)
                } else {
                    sessions += AgentsService.hookSessions(cfg, now: now, fd: dirfd(directory), names: names, failed: &failed)
                }
            }
            if cfg.claude { inspect(home + "/.claude/sessions", claude: true) }
            if !cfg.stateDir.isEmpty, cfg.claude || cfg.codex || cfg.otherHooks {
                let path = cfg.stateDir.hasPrefix("~/") ? home + cfg.stateDir.dropFirst() : cfg.stateDir
                inspect(path, claude: false)
            }
            return (sessions, readable && !failed)
        }
    }

    // MARK: Claude Code's session registry

    private struct ClaudeRecord: Decodable {
        let pid: Int32
        let sessionId: String?
        let cwd: String?
        let name: String?
        let status: String?
        let waitingFor: String?
        let startedAt: Double?
        let updatedAt: Double?
        let statusUpdatedAt: Double?
    }

    private static func claudeSessions(_ cfg: Config.Agents, now: Date, fd: Int32, names: [String],
                                       failed: inout Bool) -> [AgentSession] {
        var out: [AgentSession] = []
        // Only <pid>.json. The <pid>.<hash>.key files beside them hold messaging tokens: never open those.
        for file in names where file.hasSuffix(".json") {
            let stem = file.dropLast(5)
            guard !stem.isEmpty, stem.allSatisfy(\.isASCII), stem.allSatisfy(\.isNumber) else { continue }
            guard let data = recordData(file, in: fd),
                  let r = try? JSONDecoder().decode(ClaudeRecord.self, from: data)
            else { failed = true; continue }
            let started = r.startedAt.map(Date.init(ms:))
            guard Int32(stem) == r.pid, r.pid > 0 else { failed = true; continue }
            guard Proc.isAlive(r.pid, startedBy: started) else { continue }
            guard let stamp = r.statusUpdatedAt ?? r.updatedAt ?? r.startedAt else { failed = true; continue }
            let since = Date(ms: stamp)
            let project = projectName(r.cwd)
            // A child shell may be a persistent helper. It does not prove active generation.
            guard let state = state(r.status, since: since, started: started, now: now, cfg: cfg) else { continue }
            out.append(AgentSession(
                id: "claude-\(r.sessionId ?? String(r.pid))", kind: .claude,
                name: nonEmpty(r.name) ?? project, project: project, state: state, since: since,
                detail: state == .waiting ? nonEmpty(r.waitingFor) : nil,
                updatedAt: max(since, Date(ms: r.updatedAt ?? stamp))))
        }
        return out
    }

    // MARK: files written by hooks/agent-status.sh

    private struct HookRecord: Decodable {
        let event: String?
        let agent: String?
        let sessionId: String?
        let pid: Int32?
        let cwd: String?
        let name: String?
        let status: String?
        let waitingFor: String?
        let detail: String?
        let startedAt: Double?
        let updatedAt: Double?
        let statusUpdatedAt: Double?
    }

    /// Read only bounded regular files. A link named like a session must not open an unrelated file.
    private static func recordData(_ name: String, in directory: Int32) -> Data? {
        let fd = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        let limit = 256 * 1024
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size <= limit,
              let data = try? file.read(upToCount: limit + 1), data.count <= limit, data.count == info.st_size else { return nil }
        return data
    }

    private static func hookSessions(_ cfg: Config.Agents, now: Date, fd: Int32, names: [String],
                                    failed: inout Bool) -> [AgentSession] {
        var out: [AgentSession] = []
        for file in names.sorted() where file.hasSuffix(".json") {
            guard let data = recordData(file, in: fd),
                  let r = try? JSONDecoder().decode(HookRecord.self, from: data),
                  let raw = nonEmpty(r.agent)?.lowercased() else { failed = true; continue }
            let kind = AgentSession.Kind(rawValue: raw) ?? .other
            switch kind {
            case .claude where !cfg.claude, .codex where !cfg.codex, .other where !cfg.otherHooks: continue
            default: break
            }
            guard let sid = nonEmpty(r.sessionId), let stamp = r.updatedAt else { failed = true; continue }
            let updated = Date(ms: stamp)
            let since = Date(ms: r.statusUpdatedAt ?? stamp)
            let started = r.startedAt.map(Date.init(ms:))
            let age = now.timeIntervalSince(updated)
            guard age >= -60, since <= updated, started.map({ since >= $0 - 1 }) ?? true else { failed = true; continue }
            let hasPID = (r.pid ?? 0) > 0
            if let pid = r.pid, hasPID {
                guard Proc.isAlive(pid, startedBy: started ?? updated) else { continue }
            } else if age >= cfg.maxIdleHours * 3600 { continue }
            let project = projectName(r.cwd)
            guard var state = state(r.status, event: r.event, since: since, started: started, now: now, cfg: cfg) else { continue }
            // Without a live process, an old busy/waiting event cannot establish ongoing activity.
            if !hasPID && age > 15 * 60 && (state == .working || state == .waiting) { state = .unknown }
            out.append(AgentSession(
                id: "\(raw)-\(sid)", kind: kind,
                name: nonEmpty(r.name) ?? project, project: project, state: state, since: since,
                detail: state == .waiting ? nonEmpty(r.waitingFor) : state == .working ? nonEmpty(r.detail) : nil,
                updatedAt: updated))
        }
        return out
    }

    // MARK: helpers

    /// Maps a recorded status to what the display shows; nil hides a long-idle session.
    nonisolated static func state(_ status: String?, event: String? = nil, since: Date, started: Date?, now: Date,
                                  cfg: Config.Agents) -> AgentSession.State? {
        let age = now.timeIntervalSince(since)
        guard age >= -60, started.map({ since >= $0 - 1 }) ?? true else { return .unknown }
        // Older hooks wrote idle for all three events. A turn ending says nothing about task success.
        let outcome: AgentSession.State
        switch event {
        case "StopFailure": outcome = .failed
        case "Interrupt": outcome = .interrupted
        case "Stop": outcome = .replyEnded
        default:
            switch status {
            case "waiting": return .waiting
            case "busy", "working": return .working
            case "done", "completed": outcome = .done
            case "failed": outcome = .failed
            case "cancelled", "canceled": outcome = .cancelled
            case "interrupted": outcome = .interrupted
            case "replyEnded": outcome = .replyEnded
            case "idle": outcome = .idle
            default: outcome = .unknown
            }
        }
        guard age < cfg.maxIdleHours * 3600 else { return nil }
        return outcome == .unknown || age < cfg.doneMinutes * 60 ? outcome : .idle
    }

    private static func projectName(_ cwd: String?) -> String {
        guard let cwd = nonEmpty(cwd) else { return "" }
        if cwd.contains("/scratch-workspaces/") { return "scratch" }
        if cwd == NSHomeDirectory() { return "~" }
        return URL(fileURLWithPath: cwd).lastPathComponent
    }

    private static func nonEmpty(_ s: String?) -> String? {
        guard let s = s?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty else { return nil }
        return s
    }
}

enum Proc {
    /// True when `pid` is running and started no later than `startedBy` (plus slack). The second check
    /// rejects a recycled pid that now belongs to a newer process.
    static func isAlive(_ pid: Int32, startedBy: Date?) -> Bool {
        guard pid > 0 else { return false }
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard sysctl(&mib, u_int(mib.count), &info, &size, nil, 0) == 0, size > 0 else { return false }
        guard let startedBy else { return true }
        let tv = info.kp_proc.p_un.__p_starttime
        let processStart = Date(timeIntervalSince1970: TimeInterval(tv.tv_sec) + TimeInterval(tv.tv_usec) / 1_000_000)
        return processStart <= startedBy.addingTimeInterval(5)
    }
}

extension Date {
    init(ms: Double) { self.init(timeIntervalSince1970: ms / 1000) }
    var ms: Double { timeIntervalSince1970 * 1000 }
}
