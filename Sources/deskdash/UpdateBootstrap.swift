import Foundation

// Only private releases contain this signed helper. Don't enroll from a snapshot, a CLI invocation,
// a development checkout, or a copy opened by Finder on the distribution image.
enum UpdateBootstrap {
    static func helper(in bundle: URL, service: String, release: Int) -> URL? {
        guard release > 0 else { return nil }
        let app: URL
        switch service {
        case "local.deskdash":
            guard bundle.lastPathComponent == "deskdash.app" else { return nil }
            app = bundle
        case "local.deskdash.widgets", "local.deskdash.widgets.agent":
            guard bundle.path.hasSuffix("/deskdash Widgets.app/Contents/Helpers/deskdash Feeder.app") else { return nil }
            app = bundle.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        default: return nil
        }
        return app.appendingPathComponent("Contents/Helpers/deskdash Updates.app/Contents/MacOS/updates")
    }

    static func start() {
        guard getppid() == 1, let service = ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"],
              let number = Bundle.main.object(forInfoDictionaryKey: "DeskdashRelease") as? Int,
              let executable = helper(in: Bundle.main.bundleURL, service: service, release: number),
              FileManager.default.isExecutableFile(atPath: executable.path) else { return }
        let task = Process()
        task.executableURL = executable
        task.arguments = ["--enroll"]
        do { try task.run() }
        catch { NSLog("deskdash update helper could not start: %@", error.localizedDescription) }
    }
}
