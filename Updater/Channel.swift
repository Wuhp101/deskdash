import Foundation
import CryptoKit

enum Problem: Error { case invalid, unavailable, downloading, awaitingService, restart, busy, noService }

struct Release: Codable {
    let build: Int
    let sha256: String
    var filename: String { "deskdash-\(build).dmg" }

    static func parse(_ data: Data) throws -> Self {
        guard data.count < 4096, let value = try? JSONDecoder().decode(Self.self, from: data),
              (1...99_999_999_999_999).contains(value.build), value.sha256.count == 64,
              value.sha256.allSatisfy({ "0123456789abcdef".contains($0) }) else { throw Problem.invalid }
        return value
    }

    func verify(_ data: Data) throws {
        try verify(SHA256.hash(data: data))
    }

    func verify(_ hash: SHA256.Digest) throws {
        let digest = hash.map { String(format: "%02x", $0) }.joined()
        guard digest == sha256 else { throw Problem.invalid }
    }
}

/// The remote index chooses a build number and digest only. Read through pinned
/// descriptors and copy a verified image into a local cache before mounting.
struct ReleaseChannel {
    let directory: URL

    /// launchd may accept kickstart before it reports a PID. Only allow
    /// startup grace before the first observation, never after a crash.
    static func verifyRestart(wait: (TimeInterval) -> Void, pid: () throws -> Int) throws {
        for attempt in 0...5 {
            wait(2)
            let first: Int
            do { first = try pid() }
            catch Problem.unavailable where attempt < 5 { continue }
            wait(10)
            guard try pid() == first else { throw Problem.unavailable }
            return
        }
        throw Problem.unavailable
    }

    /// At login the job can run before the service or while setup is still open.
    /// Only the check before mounting may request a short retry.
    static func preflight(_ ready: () throws -> Void) throws {
        do { try ready() }
        catch Problem.unavailable { throw Problem.awaitingService }
        catch Problem.busy { throw Problem.awaitingService }
    }

    /// No component changes until all candidates have passed staging and
    /// the services are still available. Each exchange keeps its own journal.
    static func apply<T>(_ targets: [T], stage: (T) throws -> URL,
                         ready: (T) throws -> Void, install: (T, URL) throws -> Void) throws {
        let candidates = try targets.map { ($0, try stage($0)) }
        for (target, _) in candidates { try ready(target) }
        for (target, url) in candidates { try install(target, url) }
    }

    /// A changed index can wake launchd before the corresponding image arrives.
    /// Release the check lock during waits and re-evaluate pause, version and index.
    static func retryDelivery(wait: (TimeInterval) -> Void, check: () throws -> Void) throws {
        for delay: TimeInterval in [10, 30, 90] {
            do {
                try check()
                return
            } catch Problem.downloading, Problem.awaitingService {
                wait(delay)
            }
        }
        try check()
    }

    func latest() throws -> Release {
        var data = Data()
        try stream("latest.json", limit: 4095) { data.append($0) }
        return try Release.parse(data)
    }

    func stage(_ release: Release, in cache: URL, verifyPublisher: (URL) throws -> Void) throws -> URL {
        guard try cache.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else { throw Problem.invalid }
        let image = cache.appendingPathComponent("release.dmg")
        let scratch = cache.appendingPathComponent(".download-" + UUID().uuidString + ".dmg")
        let fd = open(scratch.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw Problem.invalid }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var published = false
        defer {
            if !published {
                try? handle.close()
                unlink(scratch.path) // Just this invocation's unverified temporary file.
            }
        }
        var hash = SHA256()
        try stream(release.filename, limit: 512 * 1024 * 1024) { chunk in
            hash.update(data: chunk)
            try handle.write(contentsOf: chunk)
        }
        try handle.close()
        try release.verify(hash.finalize())
        try verifyPublisher(scratch)
        guard rename(scratch.path, image.path) == 0 else { throw Problem.invalid }
        published = true
        return image
    }

    private func stream(_ name: String, limit: Int, consume: (Data) throws -> Void) throws {
        let dir = open(directory.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        guard dir >= 0 else { throw errno == ENOENT ? Problem.downloading : Problem.invalid }
        defer { close(dir) }
        let url = directory.appendingPathComponent(name)
        var info = stat()
        if fstatat(dir, name, &info, AT_SYMLINK_NOFOLLOW) != 0 {
            guard errno == ENOENT else { throw Problem.invalid }
            let placeholder = "." + name + ".icloud"
            if fstatat(dir, placeholder, &info, AT_SYMLINK_NOFOLLOW) == 0 {
                guard info.st_mode & S_IFMT == S_IFREG else { throw Problem.invalid }
                try? FileManager.default.startDownloadingUbiquitousItem(at: directory.appendingPathComponent(placeholder))
            } else {
                try? FileManager.default.startDownloadingUbiquitousItem(at: url)
            }
            throw Problem.downloading
        }
        guard info.st_mode & S_IFMT == S_IFREG else { throw Problem.invalid }
        let status = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey]).ubiquitousItemDownloadingStatus
        if let status, status != .current {
            try? FileManager.default.startDownloadingUbiquitousItem(at: url)
            throw Problem.downloading
        }
        let fd = openat(dir, name, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
        guard fd >= 0 else { throw errno == ENOENT ? Problem.downloading : Problem.invalid }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size > 0, info.st_size <= limit else { throw Problem.invalid }
        var remaining = Int(info.st_size)
        while remaining > 0 {
            let chunk = try autoreleasepool { try handle.read(upToCount: min(remaining, 1024 * 1024)) }
            guard let chunk, !chunk.isEmpty else { throw Problem.downloading }
            try consume(chunk)
            remaining -= chunk.count
        }
        guard try handle.read(upToCount: 1)?.isEmpty != false else { throw Problem.invalid }
    }
}

enum Component: String, CaseIterable, Codable {
    case widgets, dock
    var identifier: String { self == .widgets ? "local.deskdash.widgets" : "local.deskdash" }
    var name: String { self == .widgets ? "deskdash Widgets.app" : "deskdash.app" }
    var executable: String {
        (self == .widgets ? "/Contents/Helpers/deskdash Feeder.app" : "") + "/Contents/MacOS/deskdash"
    }

    // After an atomic exchange the previous executable may resolve under either bundle.
    func ownsExtension(_ path: String, live: URL, previous: URL) -> Bool {
        guard self == .widgets else { return false }
        let suffix = "/Contents/PlugIns/DeskDashWidgets.appex/Contents/MacOS/DeskDashWidgets"
        return path == live.path + suffix || path == previous.path + suffix
    }

    func pid(in report: String, live: URL) -> Int? {
        let fields = report.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        guard fields.contains("program = " + live.path + executable),
              let line = fields.first(where: { $0.hasPrefix("pid = ") }),
              let value = Int(line.dropFirst(6)), value > 0 else { return nil }
        return value
    }

    // Trust the existing local job, never a destination or a service name in the update.
    func destination(home: String, arguments: [String]) -> URL? {
        guard let path = arguments.first, path.hasPrefix("/"), path.hasSuffix("/" + name + executable) else { return nil }
        let root = String(path.dropLast(executable.count))
        if self == .widgets {
            guard root == home + "/Applications/" + name, arguments.dropFirst().first == "widgets" else { return nil }
        }
        return URL(fileURLWithPath: root)
    }
}

struct InstallState: Codable {
    var highest = 0
    var rejected = 0
    var pending: String?

    enum Plan { case install, recover, current, blocked }
    func plan(build: Int, installed: Int) -> Plan {
        if pending != nil { return .recover }
        if build <= rejected { return .blocked }
        if build < max(highest, installed) { return .blocked }
        return installed == build ? .current : .install
    }
}

func exchange(_ left: URL, _ right: URL) throws {
    guard renamex_np(left.path, right.path, UInt32(RENAME_SWAP)) == 0 else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}

// The journal is on local storage, never in the update channel. A power loss after the swap
// leaves the previous bundle at the recorded sibling path. Recovery runs before any cloud read.
struct Transaction {
    let live: URL
    let journal: URL
    let restart: (URL) throws -> Void
    let version: (URL) throws -> Int

    func read() throws -> InstallState {
        guard FileManager.default.fileExists(atPath: journal.path) else { return InstallState() }
        return try JSONDecoder().decode(InstallState.self, from: Data(contentsOf: journal))
    }

    func save(_ state: InstallState) throws {
        try JSONEncoder().encode(state).write(to: journal, options: .atomic)
    }

    func recover() throws {
        var state = try read()
        guard let path = state.pending else { return }
        let previous = URL(fileURLWithPath: path)
        if try version(live) == state.highest {
            try exchange(live, previous)
        }
        try restart(previous)
        state.rejected = state.highest
        state.pending = nil
        try save(state)
    }

    func install(_ staged: URL, build: Int) throws {
        var state = try read()
        guard try state.plan(build: build, installed: version(live)) == .install,
              try version(staged) == build else { throw Problem.invalid }
        state.highest = build
        state.pending = staged.path
        try save(state)
        var phase = "exchange"
        do {
            try exchange(live, staged)
            phase = "restart"
            try restart(staged)
            phase = "journal"
            state.pending = nil
            try save(state)
        } catch {
            NSLog("DeskDash update rollback build=%ld phase=%@", build, phase)
            try recover()
            throw Problem.restart
        }
    }
}

// Legacy helpers have no intent file. In that case keep treating a missing job as a pause.
// Never re-enable it on login, after a rollback, or on another component's restart.
enum Enrollment {
    /// A login service may start just before its PID is visible to launchctl. Recheck the
    /// complete enrollment decision on each attempt, outside the previous lock's lifetime.
    static func retryStartup(wait: (TimeInterval) -> Void, attempt: () throws -> Void) throws {
        let delays: [TimeInterval] = [2, 8, 30]
        var retries = 0
        while true {
            do {
                try attempt()
                return
            } catch let error as Problem {
                guard retries < delays.count, error == .noService || error == .unavailable || error == .busy
                else { throw error }
                wait(delays[retries])
                retries += 1
            }
        }
    }

    enum Intent: String, Codable {
        case installing, enabled, paused

        static func read(in directory: URL) throws -> Self? {
            let url = directory.appendingPathComponent("enrollment.json")
            do { return try JSONDecoder().decode(Self.self, from: Data(contentsOf: url)) }
            catch CocoaError.fileReadNoSuchFile { return nil }
        }

        func write(in directory: URL) throws {
            try JSONEncoder().encode(self).write(to: directory.appendingPathComponent("enrollment.json"), options: .atomic)
        }
    }

    static func needed(embedded: Int, local: Int?, registered: Bool, loaded: Bool, intent: Intent? = nil) -> Bool {
        guard embedded > 0, intent != .paused else { return false }
        // A job file can outlive a failed launchctl bootstrap. Retry that registration
        // using the verified embedded helper, without overriding a pause or a newer helper.
        guard let local else { return true }
        guard embedded >= local else { return false }
        if intent == .installing { return true }
        return registered && (embedded > local || !loaded)
    }

    static func standalone(home: String, report: String) -> URL? {
        let paths = [home + "/Applications", "/Applications"]
        return paths.map { URL(fileURLWithPath: $0).appendingPathComponent(Component.widgets.name) }
            .first { Component.widgets.pid(in: report, live: $0) != nil }
    }
}
