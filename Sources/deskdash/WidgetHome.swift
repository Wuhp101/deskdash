import Foundation

/// Where `deskdash widgets` keeps its settings and log when deskdash Widgets.app started it (the released app's
/// LaunchAgent, `Widget/Feeder-Agent.plist`, registered with SMAppService). That agent cannot name the home folder,
/// its working directory, or a log file, as `scripts/build-widget.sh`'s agent does with `--config`, `WorkingDirectory`
/// and `StandardErrorPath`; so, run from inside the app with no `--config`, the feeder takes the same places itself:
///
///   ~/.config/deskdash/config.json     its settings, made on the first run with no settings in it (all defaults)
///   ~/.config/deskdash/                its working directory, for relative paths in the settings
///   ~/Library/Logs/deskdash-widgets.log  its log, when the app's agent started it
///
/// Anywhere else (a checkout's `.build/release/deskdash widgets`, or any `--config`) nothing changes.
enum WidgetHome {
    /// The released app's LaunchAgent; `scripts/build-widget.sh` installs `local.deskdash.widgets` instead.
    static let agentLabel = "local.deskdash.widgets.agent"
    static let feederBundleID = "local.deskdash.widgets.feeder"

    static var folder: String { WidgetFeed.home + "/.config/deskdash" }

    /// deskdash Widgets.app's own program, which `WidgetExporter` runs as `deskdash-widgets reload` to have the widgets
    /// redraw: the app this feeder runs inside (from Contents/Helpers/deskdash Feeder.app), wherever it was put, such
    /// as /Applications; else where `scripts/build-widget.sh` installs it.
    static var hostApp: URL {
        let inside = Bundle.main.bundleURL.deletingLastPathComponent().deletingLastPathComponent()  // …/Contents
            .appendingPathComponent("MacOS/deskdash-widgets")
        if Bundle.main.bundleIdentifier == feederBundleID, FileManager.default.isExecutableFile(atPath: inside.path) {
            return inside
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Applications/deskdash Widgets.app/Contents/MacOS/deskdash-widgets")
    }

    /// The config path for the feeder: `explicit` when given, else the home folder's when run from the app.
    static func configPath(_ explicit: String?) -> String? {
        guard explicit == nil, Bundle.main.bundleIdentifier == feederBundleID else { return explicit }
        let fm = FileManager.default
        let config = folder + "/config.json"
        try? fm.createDirectory(atPath: folder, withIntermediateDirectories: true)
        if !fm.fileExists(atPath: config) {
            let text = "// deskdash widgets on this Mac. Every key is optional: see config.example.json in deskdash's repository.\n{}\n"
            try? Data(text.utf8).write(to: URL(fileURLWithPath: config), options: .withoutOverwriting)
        }
        fm.changeCurrentDirectoryPath(folder)
        if ProcessInfo.processInfo.environment["XPC_SERVICE_NAME"] == agentLabel {
            let logs = WidgetFeed.home + "/Library/Logs"
            try? fm.createDirectory(atPath: logs, withIntermediateDirectories: true)
            _ = freopen(logs + "/deskdash-widgets.log", "a", stderr)
        }
        return config
    }
}
