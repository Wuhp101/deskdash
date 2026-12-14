import AppKit
import Foundation

private let fm = FileManager.default
private let home = fm.homeDirectoryForCurrentUser.path
private let channel = UpdateReceipt.channel(home: home)
private let support = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/deskdash Updates")
private let domain = "gui/\(getuid())"
private let label = "local.deskdash.updates"
private let agent = support.appendingPathComponent("deskdash Updates.app")
private let job = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents/\(label).plist")
private let register = "/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"

private func make(_ dir: URL) throws {
    try fm.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
}

@discardableResult private func run(_ path: String, _ arguments: [String], allowNoMatch: Bool = false) throws -> String {
    let process = Process(), pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = arguments
    process.standardOutput = pipe
    try process.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    if allowNoMatch && process.terminationReason == .exit && process.terminationStatus == 1 { return "" }
    guard process.terminationStatus == 0 else {
        NSLog("deskdash: %@ exited %d", path, process.terminationStatus)
        throw Problem.invalid
    }
    return String(decoding: data, as: UTF8.self)
}

private func plist(_ url: URL) throws -> [String: Any] {
    guard let value = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil)
        as? [String: Any] else { throw Problem.invalid }
    return value
}

private func info(_ app: URL) throws -> [String: Any] {
    try plist(app.appendingPathComponent("Contents/Info.plist"))
}

private func version(_ app: URL) throws -> Int {
    let values = try info(app)
    guard let number = values["DeskdashRelease"] else { return 0 }
    guard let result = number as? Int, result > 0 else { throw Problem.invalid }
    return result
}

// The trusted, locally installed updater pins its publisher. Never take a team or requirement
// from the downloaded index. Verify the disk image *before* mounting it, and the copy after staging.
private func verify(_ url: URL, identifier: String) throws {
    guard let team = Bundle.main.object(forInfoDictionaryKey: "PublisherTeam") as? String,
          team.range(of: "^[A-Z0-9]{10}$", options: .regularExpression) != nil else { throw Problem.invalid }
    let requirement = "anchor apple generic and identifier \"\(identifier)\" and certificate leaf[subject.OU] = \"\(team)\""
        + " and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
    try run("/usr/bin/codesign", ["--verify", "--strict", "-R", "=" + requirement, url.path])
    if url.pathExtension == "app" {
        try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", url.path])
    }
}

private struct Target {
    let kind: Component
    let live: URL
    var standalone = false
    var service: String { domain + "/" + kind.identifier + (standalone ? ".agent" : "") }
    var transaction: Transaction {
        Transaction(live: live, journal: support.appendingPathComponent(kind.rawValue + ".json"),
                    restart: restart, version: version)
    }

    static func discover() throws -> [Target] {
        let targets = try Component.allCases.compactMap { kind -> Target? in
            let url = fm.homeDirectoryForCurrentUser.appendingPathComponent("Library/LaunchAgents/\(kind.identifier).plist")
            guard fm.fileExists(atPath: url.path) else {
                // A private Widgets app copied into Applications uses its embedded SMAppService.
                guard kind == .widgets,
                      let report = try? run("/bin/launchctl", ["print", domain + "/" + kind.identifier + ".agent"]),
                      let live = Enrollment.standalone(home: home, report: report),
                      try live.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true,
                      try version(live) > 0 else { return nil }
                try verify(live, identifier: kind.identifier)
                return Target(kind: kind, live: live, standalone: true)
            }
            let job = try plist(url)
            guard job["Label"] as? String == kind.identifier, let args = job["ProgramArguments"] as? [String],
                  let live = kind.destination(home: home, arguments: args),
                  try live.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true,
                  try info(live)["CFBundleIdentifier"] as? String == kind.identifier else { throw Problem.invalid }
            return Target(kind: kind, live: live)
        }
        guard !targets.isEmpty else { throw Problem.noService }
        return targets
    }

    func runningPID() throws -> Int {
        guard let report = try? run("/bin/launchctl", ["print", service]),
              let pid = kind.pid(in: report, live: live) else { throw Problem.unavailable }
        return pid
    }

    // WidgetKit extensions need not appear in NSRunningApplication. A surviving process
    // can submit timelines from the old build, which chronod rejects after the swap.
    private func retireExtension(previous: URL) throws {
        let result = try run("/usr/bin/pgrep", ["-x", "-u", String(getuid()), "DeskDashWidgets"], allowNoMatch: true)
        func matches(_ pid: pid_t) -> Bool {
            var buffer = [CChar](repeating: 0, count: 4 * Int(MAXPATHLEN))
            guard proc_pidpath(pid, &buffer, UInt32(buffer.count)) > 0 else { return false }
            return kind.ownsExtension(String(cString: buffer), live: live, previous: previous)
        }
        let pids = result.split(separator: "\n").compactMap { pid_t($0) }.filter { $0 > 1 && matches($0) }
        for pid in pids where matches(pid) {
            if kill(pid, SIGTERM) != 0 && errno != ESRCH { throw Problem.restart }
        }
        for _ in 0..<30 {
            if !pids.contains(where: matches) { return }
            usleep(100_000)
        }
        throw Problem.restart
    }

    func restart(previous: URL) throws {
        if kind == .widgets { try retireExtension(previous: previous) }
        try run(register, ["-f", live.path])
        if kind == .widgets {
            try run("/usr/bin/pluginkit", ["-a", live.appendingPathComponent("Contents/PlugIns/DeskDashWidgets.appex").path])
        }
        try run("/bin/launchctl", ["kickstart", "-k", service])
        sleep(2)
        let first = try runningPID()
        sleep(10)
        guard try runningPID() == first else { throw Problem.unavailable }
        if kind == .widgets {
            try run(live.appendingPathComponent("Contents/MacOS/deskdash-widgets").path, ["reload"])
        }
    }

    func install(from volume: URL, build: Int) throws {
        _ = try runningPID() // Leave a job the owner explicitly quit alone.
        let source = volume.appendingPathComponent(kind.name)
        guard try version(source) == build else { throw Problem.invalid }
        try verify(source, identifier: kind.identifier)
        let parent = live.deletingLastPathComponent().appendingPathComponent(".deskdash-history/\(UUID().uuidString)")
        try make(parent)
        let stage = parent.appendingPathComponent(kind.name)
        try run("/usr/bin/ditto", [source.path, stage.path])
        try verify(stage, identifier: kind.identifier)
        try run("/usr/sbin/spctl", ["--assess", "--type", "execute", stage.path])
        guard try info(stage)["CFBundleIdentifier"] as? String == kind.identifier else { throw Problem.invalid }
        if kind == .widgets && !NSRunningApplication.runningApplications(withBundleIdentifier: kind.identifier).isEmpty {
            throw Problem.busy
        }
        try transaction.install(stage, build: build)
    }
}

private func cloudData(_ url: URL, limit: Int) throws -> Data {
    let values = try? url.resourceValues(forKeys: [.ubiquitousItemDownloadingStatusKey, .fileSizeKey, .isRegularFileKey])
    if values?.ubiquitousItemDownloadingStatus == .notDownloaded || values?.isRegularFile != true {
        try? fm.startDownloadingUbiquitousItem(at: url)
        let placeholder = url.deletingLastPathComponent().appendingPathComponent("." + url.lastPathComponent + ".icloud")
        if fm.fileExists(atPath: placeholder.path) { try? fm.startDownloadingUbiquitousItem(at: placeholder) }
        throw Problem.unavailable
    }
    guard let size = values?.fileSize, size <= limit else { throw Problem.invalid }
    return try Data(contentsOf: url)
}

private func report(_ outcome: UpdateReceipt.Outcome, _ build: Int) {
    let receipt = UpdateReceipt(outcome: outcome, build: build, checked: Date())
    guard let data = try? JSONEncoder().encode(receipt) else { return }
    try? data.write(to: support.appendingPathComponent("last.json"), options: .atomic)
    guard let id = try? String(contentsOfFile: home + "/.local/state/deskdash/machine-id", encoding: .utf8),
          let url = UpdateReceipt.file(home: home, id: id.trimmingCharacters(in: .whitespacesAndNewlines)),
          fm.fileExists(atPath: channel.path) else { return }
    try? make(url.deletingLastPathComponent())
    try? data.write(to: url, options: .atomic)
}

private func check() throws {
    let fd = open(support.appendingPathComponent("lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
    guard fd >= 0 else { throw Problem.busy }
    defer { close(fd) }
    guard flock(fd, LOCK_EX) == 0 else { throw Problem.busy }
    guard try Enrollment.Intent.read(in: support) != .paused else { return }
    var build = 0
    do {
        let targets = try Target.discover()
        for target in targets { try target.transaction.recover() }
        let release = try Release.parse(cloudData(channel.appendingPathComponent("latest.json"), limit: 4096))
        build = release.build
        var needed: [Target] = []
        for target in targets {
            let state = try target.transaction.read()
            switch try state.plan(build: build, installed: version(target.live)) {
            case .blocked:
                report(state.rejected == build ? .restored : .failed, build)
                return
            case .install:
                // Do not terminate or bring the settings window to the front during an update.
                if target.kind == .widgets && !NSRunningApplication.runningApplications(
                    withBundleIdentifier: target.kind.identifier).isEmpty { throw Problem.busy }
                needed.append(target)
            case .current:
                try verify(target.live, identifier: target.kind.identifier)
                _ = try target.runningPID()
            case .recover: throw Problem.invalid
            }
        }
        if !needed.isEmpty {
            guard build >= (try version(agent)) else { throw Problem.invalid }
            let data = try cloudData(channel.appendingPathComponent(release.filename), limit: 512 * 1024 * 1024)
            try release.verify(data)
            let cache = fm.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent(label)
            try make(cache)
            let image = cache.appendingPathComponent("release.dmg")
            try data.write(to: image, options: .atomic)
            try verify(image, identifier: "local.deskdash.release")
            let volume = cache.appendingPathComponent("mount-" + UUID().uuidString)
            try make(volume)
            try run("/usr/bin/hdiutil", ["attach", image.path, "-readonly", "-nobrowse", "-noautoopen", "-mountpoint", volume.path])
            defer { _ = try? run("/usr/bin/hdiutil", ["detach", volume.path]) }
            for target in needed { try target.install(from: volume, build: build) }
        }
        report(.installed, build)
    } catch Problem.restart {
        report(.restored, build)
    } catch {
        let deferred = error as? Problem == .unavailable || error as? Problem == .busy
        report(deferred ? .waiting : .failed, build)
        throw error
    }
}

private func enable(automatic: Bool = false) throws {
    if automatic {
        let current = try fm.fileExists(atPath: agent.path) ? version(agent) : nil
        let embedded = try version(Bundle.main.bundleURL)
        let registered = fm.fileExists(atPath: job.path)
        let loaded = registered && (try? run("/bin/launchctl", ["print", domain + "/" + label])) != nil
        let intent = try Enrollment.Intent.read(in: support)
        guard Enrollment.needed(embedded: embedded, local: current, registered: registered, loaded: loaded, intent: intent)
            else { return }
        let targets = try Target.discover()
        guard let target = targets.first(where: {
            $0.live.appendingPathComponent("Contents/Helpers/deskdash Updates.app").standardizedFileURL.path
            == Bundle.main.bundleURL.standardizedFileURL.path
        }) else { throw Problem.noService }
        guard try version(target.live) == embedded else { throw Problem.invalid }
        try verify(target.live, identifier: target.kind.identifier)
        _ = try target.runningPID()
    } else {
        _ = try Target.discover()
    }
    try verify(Bundle.main.bundleURL, identifier: label)
    // Write intent only after trust checks. A crash between copying the helper and
    // creating its job is recoverable on the next signed service launch.
    if fm.fileExists(atPath: agent.path) {
        guard try version(Bundle.main.bundleURL) >= version(agent) else { throw Problem.invalid }
    }
    try Enrollment.Intent.installing.write(in: support)
    let local = agent.appendingPathComponent("Contents/MacOS/updates")
    if Bundle.main.bundleURL.standardizedFileURL.path != agent.standardizedFileURL.path {
        let stage = support.appendingPathComponent(UUID().uuidString + ".app")
        try run("/usr/bin/ditto", [Bundle.main.bundlePath, stage.path])
        try verify(stage, identifier: label)
        if fm.fileExists(atPath: agent.path) {
            guard try version(stage) >= version(agent) else { throw Problem.invalid }
            try exchange(agent, stage)
        } else { try fm.moveItem(at: stage, to: agent) }
    }
    try fm.createDirectory(at: job.deletingLastPathComponent(), withIntermediateDirectories: true)
    let config: [String: Any] = ["Label": label, "RunAtLoad": true, "StartInterval": 3600,
        "ProcessType": "Background", "ProgramArguments": [local.path, "--check"],
        "WatchPaths": [channel.appendingPathComponent("latest.json").path], "ThrottleInterval": 60,
        "StandardErrorPath": support.appendingPathComponent("agent.log").path]
    try PropertyListSerialization.data(fromPropertyList: config, format: .xml, options: 0).write(to: job, options: .atomic)
    if (try? run("/bin/launchctl", ["print", domain + "/" + label])) == nil {
        try run("/bin/launchctl", ["bootstrap", domain, job.path])
    } else if !automatic {
        try run("/bin/launchctl", ["kickstart", domain + "/" + label])
    }
    try Enrollment.Intent.enabled.write(in: support)
}

@main enum Updates {
    @MainActor static func main() {
        // Exercise the same trust checks on the publishing Mac before exposing the index.
        if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--validate-release" {
            do {
                let image = URL(fileURLWithPath: CommandLine.arguments[2])
                try verify(image, identifier: "local.deskdash.release")
                try verify(Bundle.main.bundleURL, identifier: label)
                for kind in Component.allCases {
                    let app = Bundle.main.bundleURL.deletingLastPathComponent().appendingPathComponent(kind.name)
                    try verify(app, identifier: kind.identifier)
                    let helper = app.appendingPathComponent("Contents/Helpers/deskdash Updates.app")
                    try verify(helper, identifier: label)
                    guard try version(app) == version(Bundle.main.bundleURL),
                          try version(helper) == version(app) else { throw Problem.invalid }
                }
                return
            } catch { NSLog("Release validation failed: %@", String(describing: error)); exit(1) }
        }
        let enroll = CommandLine.arguments.contains("--enroll")
        let background = enroll || CommandLine.arguments.contains("--check")
        do {
            try make(support)
            if enroll {
                // A restarted service may be the new version under observation. Wait for the
                // running updater to commit or roll back before touching its executable.
                try Enrollment.retryStartup(wait: { Thread.sleep(forTimeInterval: $0) }) {
                    let lock = open(support.appendingPathComponent("lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
                    guard lock >= 0 else { throw Problem.busy }
                    defer { close(lock) }
                    guard flock(lock, LOCK_EX) == 0 else { throw Problem.busy }
                    try enable(automatic: true)
                }
                return
            }
            if background { try check(); return }
            _ = NSApplication.shared
            NSApp.setActivationPolicy(.accessory)
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = Words.t("Automatic deskdash updates")
            alert.informativeText = Words.t("Check iCloud Drive at login and hourly. Replace only installed deskdash apps and share update results using this Mac’s deskdash ID.")
            alert.addButton(withTitle: Words.t("Enable and check now"))
            alert.addButton(withTitle: Words.t("Cancel"))
            if fm.fileExists(atPath: job.path) { alert.addButton(withTitle: Words.t("Pause updates")) }
            switch alert.runModal() {
            case .alertFirstButtonReturn:
                let lock = open(support.appendingPathComponent("lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
                guard lock >= 0 else { throw Problem.busy }
                defer { close(lock) }
                guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw Problem.busy }
                try enable()
                flock(lock, LOCK_UN)
                let done = NSAlert()
                done.messageText = Words.t("Updates enabled. See Other Macs for results.")
                done.runModal()
            case .alertThirdButtonReturn:
                let lock = open(support.appendingPathComponent("lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
                guard lock >= 0 else { throw Problem.busy }
                defer { close(lock) }
                guard flock(lock, LOCK_EX | LOCK_NB) == 0 else { throw Problem.busy }
                try Enrollment.Intent.paused.write(in: support)
                if (try? run("/bin/launchctl", ["print", domain + "/" + label])) != nil {
                    try run("/bin/launchctl", ["bootout", domain + "/" + label])
                }
                try fm.moveItem(at: job, to: support.appendingPathComponent(UUID().uuidString + ".plist"))
                report(.paused, 0)
            default: break
            }
        } catch {
            NSLog("deskdash updates: %@", String(describing: error))
            if background { exit(1) }
            let alert = NSAlert()
            alert.messageText = Words.t("Could not change update settings.")
            alert.informativeText = error as? Problem == .noService
                ? Words.t("No deskdash login service found.") : String(describing: error)
            alert.runModal()
        }
    }
}
