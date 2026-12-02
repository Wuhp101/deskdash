import Foundation

// deskdash Widgets.app's first run, in the parts that need no window, so the package's tests reach them: whether to
// show the welcome (`FirstRun`), what is on this Mac (`Detection`), the app's links (`AppRoute`, which the widgets'
// empty states use too), and the text the welcome offers for Claude's plan limits (`ClaudeSetup`). Foundation only:
// compiled into the package, the app and the widget extension (scripts/widget-sources.sh).
//
// `DESKDASH_HOME` (read by `WidgetFeed.home`) moves the home folder all of this looks at and writes to, for trying the
// app on a scratch home: the config, the widgets' folder, the detection. The widgets themselves never have it set.

enum FirstRun {
    /// Left beside pages.json once the welcome was finished or skipped.
    static let markName = "welcomed"
    static var mark: URL { WidgetFeed.directory.appendingPathComponent(markName) }

    /// The welcome shows instead of the tabs when nothing has been chosen yet: no config file, or one with nothing in
    /// it but comments (as `scripts/build-widget.sh` makes it), no pages.json (the Pages tab's choices), and the welcome
    /// never finished. A config that has anything else in it, even text that does not parse, was written by someone:
    /// that Mac is set up already, and the welcome would only be in the way.
    static func needed(configText: String?, pagesChosen: Bool, welcomed: Bool) -> Bool {
        if welcomed || pagesChosen { return false }
        return !hasContent(configText)
    }

    /// The config holds something besides comments, white space and an empty object.
    static func hasContent(_ text: String?) -> Bool {
        guard let text else { return false }
        let stripped = text.split(separator: "\n", omittingEmptySubsequences: false)
            .map { line -> Substring in
                // Only a comment that starts a line, so a "//" inside a value (a URL) never hides the value.
                let trimmed = line.drop { $0 == " " || $0 == "\t" }
                return trimmed.hasPrefix("//") ? "" : trimmed
            }
            .joined()
            .filter { !$0.isWhitespace }
        return !(stripped.isEmpty || stripped == "{}")
    }

    /// For this Mac (or the home `DESKDASH_HOME` names).
    static func needed() -> Bool {
        let config = WidgetFeed.home + "/.config/deskdash/config.json"
        let pages = WidgetFeed.directory.appendingPathComponent(WidgetPages.fileName).path
        return needed(configText: try? String(contentsOfFile: config, encoding: .utf8),
                      pagesChosen: FileManager.default.fileExists(atPath: pages),
                      welcomed: FileManager.default.fileExists(atPath: mark.path))
    }

    static func markDone() {
        try? FileManager.default.createDirectory(at: WidgetFeed.directory, withIntermediateDirectories: true)
        try? Data(ISO8601DateFormatter().string(from: Date()).utf8).write(to: mark, options: .atomic)
    }

    /// The home folder was moved with `DESKDASH_HOME`: a trial run, which must not register anything with macOS.
    static var trial: Bool { WidgetFeed.homeOverride != nil }
}

/// What the welcome found on this Mac. It looks only at whether folders and apps exist, and at the one key of Claude
/// Code's settings deskdash already reads (whether the status line is deskdash's); it opens no logs.
struct Detection: Equatable, Sendable {
    /// Claude Code has run here: ~/.claude/projects (its transcripts, which the tokens page counts) or
    /// ~/.claude/sessions (its session registry, which the agents page reads).
    var claudeCode = false
    /// A `claude` command in one of the usual places: Claude Code in a terminal, which can run a status line.
    var claudeCommand = false
    /// The Claude desktop app, whose Claude Code runs no status line.
    var claudeApp = false
    /// Claude Code's status line is deskdash's (hooks/claude-statusline.sh), so its limits reach the widgets already.
    var statusLine = false
    /// Claude Code has a status line of someone else's, which deskdash's would run after itself.
    var otherStatusLine: String?
    /// Codex's homes found: ~/.codex and those beside it named after it (~/.codex-paperclip), as folder names.
    var codex: [String] = []
    var gemini = false
    var muse = false
    var music = false
    var spotify = false
    var battery = false
    /// /usr/bin/jq, which the status line script needs (macOS 15 and later ship it).
    var jq = false

    var claude: Bool { claudeCode || claudeCommand || claudeApp }
    /// Claude Code is (or may be) used in a terminal: the command is there, or Claude Code ran and the app is not.
    var claudeTerminal: Bool { claudeCommand || (claudeCode && !claudeApp) }

    /// Where apps and the `claude` command are looked for. A trial home looks only inside itself, so a scratch home
    /// says the same on every Mac.
    static func places(home: String, trial: Bool) -> (apps: [String], bins: [String]) {
        let ownApps = [home + "/Applications"], ownBins = [home + "/.local/bin", home + "/.claude/local"]
        if trial { return (ownApps, ownBins) }
        return (["/Applications", "/System/Applications"] + ownApps, ownBins + ["/opt/homebrew/bin", "/usr/local/bin"])
    }

    static func scan(home: String, apps: [String], bins: [String], battery: Bool, jq: Bool) -> Detection {
        let fm = FileManager.default
        func folder(_ path: String) -> Bool {
            var dir: ObjCBool = false
            return fm.fileExists(atPath: path, isDirectory: &dir) && dir.boolValue
        }
        func app(_ name: String) -> Bool { apps.contains { folder($0 + "/" + name + ".app") } }
        var d = Detection()
        d.claudeCode = folder(home + "/.claude/projects") || folder(home + "/.claude/sessions")
        d.claudeCommand = bins.contains { fm.isExecutableFile(atPath: $0 + "/claude") }
        d.claudeApp = app("Claude")
        if let data = fm.contents(atPath: home + "/.claude/settings.json"), let command = ClaudeSetup.statusLineCommand(data) {
            if ClaudeSetup.isDeskdash(command) { d.statusLine = true } else { d.otherStatusLine = command }
        }
        // As CodexHomes does: ~/.codex, and every ~/.codex-<name> with a sessions/ folder.
        if folder(home + "/.codex") { d.codex.append(".codex") }
        let names = (try? fm.contentsOfDirectory(atPath: home)) ?? []
        d.codex += names.filter { $0.hasPrefix(".codex-") && folder(home + "/" + $0 + "/sessions") }.sorted()
        d.gemini = folder(home + "/.gemini")
        d.muse = folder(home + "/.local/share/muse")
        d.music = app("Music")
        d.spotify = app("Spotify")
        d.battery = battery
        d.jq = jq
        return d
    }
}

/// The app's links: deskdash-widgets://settings[/<tab>] and deskdash-widgets://welcome[/<step>], from the widgets'
/// gear and empty states. An unknown tab or step opens the window as it is (or the welcome's first step).
enum AppRoute: Equatable, Sendable {
    case settings(tab: String?)
    case welcome(step: String?)

    static let scheme = "deskdash-widgets"
    /// The welcome's steps, in order.
    static let steps = ["found", "limits", "place", "widgets", "feeder"]

    static func parse(_ url: URL) -> AppRoute? {
        guard url.scheme?.lowercased() == scheme else { return nil }
        let part = url.pathComponents.first { $0 != "/" }?.lowercased()
        switch url.host?.lowercased() {
        case "settings": return .settings(tab: part)
        case "welcome": return .welcome(step: part.flatMap { steps.contains($0) ? $0 : nil })
        default: return nil
        }
    }

    var url: URL {
        switch self {
        case .settings(let tab): URL(string: "\(Self.scheme)://settings" + (tab.map { "/" + $0 } ?? ""))!
        case .welcome(let step): URL(string: "\(Self.scheme)://welcome" + (step.map { "/" + $0 } ?? ""))!
        }
    }
}

/// What the welcome offers for Claude's plan limits. The app never edits Claude's own files (~/.claude/settings.json,
/// ~/.claude/CLAUDE.md): it puts deskdash's scripts in deskdash's own folder and shows the lines to add.
enum ClaudeSetup {
    /// Where the welcome puts the scripts the app carries (Contents/Resources/hooks): deskdash's own folder, which
    /// stays where it is when the app is moved, unlike the app's.
    static var hooks: URL { URL(fileURLWithPath: WidgetFeed.home + "/.local/state/deskdash/hooks", isDirectory: true) }
    static var limits: URL { URL(fileURLWithPath: WidgetFeed.home + "/.local/state/deskdash/limits", isDirectory: true) }
    static let statusLineScript = "claude-statusline.sh"
    static let usageScript = "claude-usage.sh"

    /// Claude Code's status line command, from its settings.json; nil without one (or a file that does not parse).
    static func statusLineCommand(_ settings: Data) -> String? {
        guard let root = try? JSONSerialization.jsonObject(with: settings) as? [String: Any],
              let line = root["statusLine"] as? [String: Any], let command = line["command"] as? String,
              !command.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return command
    }

    static func isDeskdash(_ command: String) -> Bool { command.contains(statusLineScript) }

    /// The lines for ~/.claude/settings.json, inside its outer braces.
    static func statusLineJSON(script: String) -> String {
        let escaped = script.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "\"statusLine\": { \"type\": \"command\", \"command\": \"\(escaped)\", \"padding\": 0 }"
    }

    /// The text for ~/.claude/CLAUDE.md, for Claude Code in the desktop app: Claude itself reads the app's usage card
    /// and hands it to the script, at most every 15 minutes, while someone works (which is when the numbers move).
    static func claudeMD(script: String) -> String {
        """
        # deskdash: keep the desktop widgets' Claude limits current

        In a Claude desktop session, before ending a turn in which you made tool calls, refresh deskdash's Claude plan \
        limits if `~/.local/state/deskdash/limits/claude.json` is missing or older than 15 minutes:

        1. Call `mcp__ccd_session_mgmt__get_usage` (load it with ToolSearch if it is deferred).
        2. Pipe its JSON, as returned, into `\(script)` with a quoted heredoc.

        Skip it silently if the tool or the script is not there, and do not mention it unless it fails.
        """
    }

    /// What scripts/install-claude-statusline.sh keeps of a status line someone already had: its command, run after
    /// deskdash's (hooks/claude-statusline.sh runs <limits>/statusline-next when it is there).
    static func next(_ command: String) -> String {
        "#!/bin/sh\n# The status line Claude Code ran before deskdash's.\nexec \(command)\n"
    }
}
