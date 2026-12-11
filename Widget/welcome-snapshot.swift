// Draws deskdash Widgets.app's welcome (Widget/Host/Welcome.swift), each step, to PNGs, offscreen, against a home folder
// of your choosing, without installing or launching the app (so nothing is registered with macOS, and the app's
// deskdash-widgets:// links stay with the installed copy):
//     sh -c '. scripts/widget-sources.sh; xcrun swiftc -D SNAPSHOT -parse-as-library Widget/Host/*.swift \
//         Widget/Extension/*.swift $WIDGET_SHARED Widget/welcome-snapshot.swift -o /tmp/welcome-snapshot'
//     /tmp/welcome-snapshot OUTDIR HOME [--resources DIR] [--battery] [--no-jq] [--copy] [--tabs] [--words DIR]
//         [--language CODE | -AppleLanguages '(zh-Hant)']
// HOME is a scratch home folder (made-up ~/.claude, ~/.codex, ~/Applications/Claude.app...): it becomes DESKDASH_HOME,
// so the detection, the config and the widgets' folder are all inside it, and the welcome's buttons write only there.
// --resources DIR is where the app's Contents/Resources would be (the picture, hooks/); --copy also presses both Copy
// buttons (into a private pasteboard, not the clipboard) and draws the limits step after. Writes
// OUTDIR/welcome-<en|zh>-<n>-<step>.png, welcome-<lang>-feeder-<state>.png for each state of the feeder, and
// welcome-<lang>-general.png (the General tab, with "Show the welcome again"); --tabs also every tab as
// tab-<lang>-<tab>.png (the settings window at its first size, 920×700), and tab-<lang>-<tab>-all.png in a frame tall
// enough for all of it; Overview's desktop shows a few sample widgets, as there is no desktop to ask. The words come from a
// checkout's Widget/Words in the working directory, or --words DIR; in macOS's language, or --language CODE's.
import AppKit
import SwiftUI

@main
enum WelcomeSnapshot {
    static let size = CGSize(width: 620, height: 560)
    /// The settings window's first size (SettingsWindow.swift).
    static let window = CGSize(width: 920, height: 700)

    @MainActor static func main() {
        var args = Array(CommandLine.arguments.dropFirst())
        while let i = args.firstIndex(where: { $0.hasPrefix("-Apple") }), i + 1 < args.count { args.removeSubrange(i...(i + 1)) }
        var resources: String?
        if let i = args.firstIndex(of: "--resources"), i + 1 < args.count {
            resources = args[i + 1]
            args.removeSubrange(i...(i + 1))
        }
        if let i = args.firstIndex(of: "--words"), i + 1 < args.count {
            Words.folder = URL(fileURLWithPath: args[i + 1], isDirectory: true)
            args.removeSubrange(i...(i + 1))
        }
        Words.use("")
        if let i = args.firstIndex(of: "--language"), i + 1 < args.count {
            Words.use(args[i + 1])
            args.removeSubrange(i...(i + 1))
        }
        let paths = args.filter { !$0.hasPrefix("--") }
        guard paths.count == 2 else {
            print("usage: welcome-snapshot OUTDIR HOME [--resources DIR] [--battery] [--no-jq] [--copy] [--tabs] [--words DIR] [--language CODE]")
            exit(2)
        }
        let out = URL(fileURLWithPath: paths[0]), home = (paths[1] as NSString).standardizingPath
        setenv("DESKDASH_HOME", home, 1)
        WelcomeModel.resources = resources.map { URL(fileURLWithPath: $0, isDirectory: true) }
        WelcomeModel.pasteboard = NSPasteboard(name: NSPasteboard.Name("local.deskdash.welcome-snapshot"))
        _ = NSApplication.shared
        NSApp.setActivationPolicy(.prohibited)

        let places = Detection.places(home: home, trial: FirstRun.trial)
        let found = Detection.scan(home: home, apps: places.apps, bins: places.bins, battery: args.contains("--battery"),
                                   jq: !args.contains("--no-jq"))
        print("home \(home): welcome needed: \(FirstRun.needed())")
        print("found: \(found)")
        let lang = Words.language == "zh-Hant" ? "zh" : Words.language
        let model = SettingsModel()
        let welcome = WelcomeModel(showing: true, found: found)
        for (i, step) in AppRoute.steps.enumerated() {
            welcome.step = i
            render(WelcomeView(model: model, welcome: welcome), out.appendingPathComponent("welcome-\(lang)-\(i + 1)-\(step).png"))
        }
        // The limits step scrolls when every tool is there: all of it, in a taller frame.
        welcome.step = 1
        render(LimitsStep(model: model, welcome: welcome).padding(22), out.appendingPathComponent("welcome-\(lang)-2-limits-all.png"), height: 900)
        if args.contains("--copy") {
            welcome.step = 1
            if found.claudeTerminal && !found.statusLine {
                welcome.copy("statusline", ClaudeSetup.statusLineJSON(script: ClaudeSetup.hooks.appendingPathComponent(ClaudeSetup.statusLineScript).path),
                             script: ClaudeSetup.statusLineScript)
                render(WelcomeView(model: model, welcome: welcome), out.appendingPathComponent("welcome-\(lang)-2-limits-copied-statusline.png"))
            }
            if found.claudeApp {
                welcome.copy("claudemd", ClaudeSetup.claudeMD(script: ClaudeSetup.hooks.appendingPathComponent(ClaudeSetup.usageScript).path),
                             script: ClaudeSetup.usageScript)
                render(WelcomeView(model: model, welcome: welcome), out.appendingPathComponent("welcome-\(lang)-2-limits-copied-claudemd.png"))
            }
            print("pasteboard: \(WelcomeModel.pasteboard.string(forType: .string) ?? "(empty)")")
        }
        let states: [(String, FeederService.State, Date?)] = [
            ("running", .on, Date() - 90), ("starting", .on, nil), ("approval", .needsApproval, nil), ("off", .off, nil),
            ("script", .script, nil), ("missing", .missing, nil),
        ]
        for (name, state, last) in states {
            let view = FeederStatus(state: state, lastFeed: last, problem: nil, turnOn: {}, check: {})
                .padding(22).frame(width: size.width, alignment: .topLeading)
            render(view, out.appendingPathComponent("welcome-\(lang)-feeder-\(name).png"), height: 300)
        }
        model.tab = "general"
        render(SettingsView(model: model), out.appendingPathComponent("welcome-\(lang)-general.png"), size: window)
        if args.contains("--tabs") {
            OverviewModel.sample = [
                PlacedWidget(page: "clock", family: .systemSmall), PlacedWidget(page: "limits", family: .systemSmall),
                PlacedWidget(page: "agents", family: .systemMedium), PlacedWidget(page: "system", family: .systemMedium),
                PlacedWidget(page: "board", family: .systemSmall),
            ]
            for tab in SettingsView.tabs.map(\.id) {
                model.tab = tab
                render(SettingsView(model: model), out.appendingPathComponent("tab-\(lang)-\(tab).png"), size: window)
                render(SettingsView(model: model), out.appendingPathComponent("tab-\(lang)-\(tab)-all.png"),
                       size: CGSize(width: window.width, height: 1400))
            }
        }
    }

    /// Drawn as a window would draw it (AppKit's controls included), in a window that is never shown.
    @MainActor static func render<V: View>(_ view: V, _ file: URL, height: CGFloat? = nil, size: CGSize = size) {
        let frame = NSRect(x: 0, y: 0, width: size.width, height: height ?? size.height)
        let host = NSHostingView(rootView: view.frame(width: frame.width, height: frame.height, alignment: .topLeading)
            .background(Color(nsColor: .windowBackgroundColor)))  // a window's own colour, not transparent PNG pixels
        let window = NSWindow(contentRect: frame, styleMask: [.titled], backing: .buffered, defer: false)
        // Light, whatever this Mac's appearance: in Dark Mode the window drew light backgrounds with dark mode's white
        // text on them, and every title looked blank.
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        host.frame = frame
        host.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date() + 0.4)
        host.layoutSubtreeIfNeeded()  // again: a sidebar's list and a page's list settle on a second pass
        RunLoop.main.run(until: Date() + 0.4)
        guard let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { return }
        host.cacheDisplay(in: host.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: file)
        print(file.path)
    }
}
