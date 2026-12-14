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

    /// Waiting: longest wait first. Everything else: most recent change first.
    static func < (a: AgentSession, b: AgentSession) -> Bool {
        if a.state != b.state { return a.state < b.state }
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
    private var previous: [String: (state: AgentSession.State, since: Date, observed: Date)] = [:]
    private var baselined = false

    mutating func observe(_ records: [AgentSession], now: Date) -> (sessions: [AgentSession], waiting: Bool, finished: Bool) {
        previous = previous.filter { now.timeIntervalSince($0.value.observed) < 86400 }
        let latest = Dictionary(records.map { ($0.id, $0) }, uniquingKeysWith: { a, b in
            a.since > b.since ? a : b
        })
        var waiting = false, finished = false
        var sessions = [AgentSession]()
        for s in latest.values {
            let before = previous[s.id]
            if let before, s.since < before.since, before.since <= now { continue }
            sessions.append(s)
            if baselined {
                if s.state == .waiting && (before?.state != .waiting || before?.since != s.since) { waiting = true }
                if s.state == .done && before?.state == .working { finished = true }
            }
            previous[s.id] = (s.state, s.since, now)
        }
        baselined = true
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

    init(dash: Dashboard) {
        self.dash = dash
    }

    func start() {
        task = Task {
            while !Task.isCancelled {
                scan()
                try? await Task.sleep(for: .seconds(2))
            }
        }
    }

    func scan(alerts: Bool = true) {
        let cfg = dash.config.agents
        let now = Date()
        var found: [AgentSession] = []
        if cfg.claude { found += Self.claudeSessions(cfg, now: now) }
        found += Self.hookSessions(cfg, now: now)
        let events = tracker.observe(found, now: now)
        found = events.sessions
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

    private static func claudeSessions(_ cfg: Config.Agents, now: Date) -> [AgentSession] {
        let dir = URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".claude/sessions")
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return [] }
        var out: [AgentSession] = []
        // Only <pid>.json. The <pid>.<hash>.key files beside them hold messaging tokens: never open those.
        for file in names where file.hasSuffix(".json") {
            let stem = file.dropLast(5)
            guard !stem.isEmpty, stem.allSatisfy(\.isASCII), stem.allSatisfy(\.isNumber),
                  let data = try? Data(contentsOf: dir.appendingPathComponent(file)),
                  let r = try? JSONDecoder().decode(ClaudeRecord.self, from: data)
            else { continue }
            let started = r.startedAt.map(Date.init(ms:))
            guard Proc.isAlive(r.pid, startedBy: started) else { continue }
            let since = Date(ms: r.statusUpdatedAt ?? r.updatedAt ?? r.startedAt ?? now.ms)
            let project = projectName(r.cwd)
            // A session's turn can end while what it started goes on: a background command or watch, which runs as a
            // shell under it. The registry then says idle; it is still working.
            let background = r.status == "idle" && Proc.hasChildShell(r.pid)
            guard let state = background ? .working : state(r.status, since: since, started: started, now: now, cfg: cfg)
            else { continue }
            out.append(AgentSession(
                id: "claude-\(r.sessionId ?? String(r.pid))", kind: .claude,
                name: nonEmpty(r.name) ?? project, project: project, state: state, since: since,
                detail: state == .waiting ? nonEmpty(r.waitingFor) : background ? L10n.t("in the background") : nil))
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

    private static func hookSessions(_ cfg: Config.Agents, now: Date) -> [AgentSession] {
        let dir = URL(fileURLWithPath: (cfg.stateDir as NSString).expandingTildeInPath)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: dir.path) else { return [] }
        var out: [AgentSession] = []
        for file in names where file.hasSuffix(".json") {
            let url = dir.appendingPathComponent(file)
            guard let data = try? Data(contentsOf: url),
                  let r = try? JSONDecoder().decode(HookRecord.self, from: data)
            else { continue }
            let updated = Date(ms: r.updatedAt ?? 0)
            // Sessions that ended without a SessionEnd hook (crash, kill): drop their files.
            let alive = if let pid = r.pid, pid > 0 {
                Proc.isAlive(pid, startedBy: r.startedAt.map(Date.init(ms:)))
            } else {
                now.timeIntervalSince(updated) < cfg.maxIdleHours * 3600
            }
            guard alive else {
                try? FileManager.default.removeItem(at: url)
                continue
            }
            let since = Date(ms: r.statusUpdatedAt ?? r.updatedAt ?? now.ms)
            let started = r.startedAt.map(Date.init(ms:))
            let project = projectName(r.cwd)
            guard let state = state(r.status, event: r.event, since: since, started: started, now: now, cfg: cfg) else { continue }
            let kind = AgentSession.Kind(rawValue: r.agent ?? "") ?? .other
            out.append(AgentSession(
                id: "\(r.agent ?? kind.rawValue)-\(r.sessionId ?? file)", kind: kind,
                name: nonEmpty(r.name) ?? project, project: project, state: state, since: since,
                detail: state == .waiting ? nonEmpty(r.waitingFor) : state == .working ? nonEmpty(r.detail) : nil))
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
        return age < cfg.doneMinutes * 60 ? outcome : .idle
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

    /// Whether `pid` has a shell (zsh, bash, sh) running under it: an agent's command still going after its turn.
    /// Only shells count, so the helpers an agent keeps running all session (MCP servers) do not.
    static func hasChildShell(_ pid: Int32) -> Bool {
        var children = [pid_t](repeating: 0, count: 64)
        let count = Int(proc_listchildpids(pid, &children, Int32(MemoryLayout<pid_t>.stride * children.count)))
        guard count > 0 else { return false }
        for child in children.prefix(count) where child > 0 {
            var name = [CChar](repeating: 0, count: 64)
            guard proc_name(child, &name, UInt32(name.count)) > 0 else { continue }
            if ["zsh", "bash", "sh"].contains(String(cString: name)) { return true }
        }
        return false
    }
}

extension Date {
    init(ms: Double) { self.init(timeIntervalSince1970: ms / 1000) }
    var ms: Double { timeIntervalSince1970 * 1000 }
}
