import AppKit
import VirtualDisplay

/// deskdash: a glanceable, always-on dashboard for the Wokyis dock's 5" 1280x720 screen.
/// One borderless window covers that screen; nothing listens on a port.
@main
enum DeskDash {
    static func main() {
        let options: Options
        do {
            options = try Options.parse(Array(CommandLine.arguments.dropFirst()))
        } catch {
            fputs("deskdash: \(error)\n\n\(Options.usage)\n", stderr)
            exit(2)
        }

        switch options.command {
        case .help:
            print(Options.usage)
        case .ctl(let words):
            Control.send(words)
        case .windows:
            MainActor.assumeIsolated { WindowScan.report() }
        case .displays:
            MainActor.assumeIsolated {
                _ = NSApplication.shared
                DisplayManager.report()
                guard options.tryVirtual else { return }
                print("\nAdding a 1920x1080 virtual display for 3 s, without changing the main display:")
                var display = DDVirtualDisplay(name: "deskdash test", width: 1920, height: 1080, hiDPI: false)
                guard display != nil else { return print("could not add one: this macOS may have changed its private API") }
                RunLoop.main.run(until: Date().addingTimeInterval(3))
                DisplayManager.report()
                display = nil
                RunLoop.main.run(until: Date().addingTimeInterval(2))
                print("\nRemoved it:")
                DisplayManager.report()
            }
        case .music:
            let listener = MainActor.assumeIsolated {
                setvbuf(stdout, nil, _IOLBF, 0)  // a line at a time, even into a pipe
                let loaded = ConfigStore(path: options.configPath).load()
                let listener = NowPlayingService(dash: Dashboard(config: loaded.config ?? Config()))
                listener.report = { print($0) }
                listener.start()
                print("Listening for Music and Spotify on this Mac. Play, pause or skip a track; Control-C stops.")
                return listener
            }
            RunLoop.main.add(Timer(timeInterval: 86_400, repeats: true) { _ in }, forMode: .default)
            withExtendedLifetime(listener) { RunLoop.main.run() }
        case .config:
            MainActor.assumeIsolated {
                let store = ConfigStore(path: options.configPath)
                let loaded = store.load()
                if let error = loaded.error { fputs("\(error)\n", stderr) }
                if options.save, let config = loaded.config { store.save(config) }
                print(ConfigStore.customized(loaded.config ?? Config()).map { String(decoding: $0, as: UTF8.self) } ?? "{}")
            }
        case .tokens:
            MainActor.assumeIsolated {
                setvbuf(stdout, nil, _IOLBF, 0)  // a line at a time, even into a pipe
                let loaded = ConfigStore(path: options.configPath).load()
                if let error = loaded.error { fputs("\(error)\n", stderr) }
                if options.auditDay != nil || options.comparison != nil {
                    guard loaded.error == nil else { exit(1) }
                    if let path = options.configPath,
                       !FileManager.default.fileExists(atPath: (path as NSString).expandingTildeInPath) {
                        fputs("No audit performed. The specified configuration is missing.\n", stderr)
                        exit(1)
                    }
                }
                if options.comparison != nil { Words.use((loaded.config ?? Config()).language) }
                let cfg = (loaded.config ?? Config()).tokens
                _ = Task {
                    if let comparison = options.comparison {
                        do {
                            guard isatty(STDIN_FILENO) == 0 else {
                                throw OptionError(Words.t("Pipe the normalized usage table into standard input."))
                            }
                            let input = try UsageComparison.read(.standardInput)
                            let result = try await comparison.compare(input, config: cfg)
                            print(result.report)
                            exit(result.status)
                        } catch {
                            let message = (error as? OptionError)?.description ?? Words.t("Cannot read comparison input.")
                            fputs("deskdash: \(message)\n", stderr)
                            exit(2)
                        }
                    } else if let day = options.auditDay {
                        print(await TokenScanner.audit(cfg, day: day))
                    } else if options.watch {
                        await TokensService.watch(cfg)
                    } else {
                        print(await TokensService.report(cfg))
                    }
                    exit(0)
                }
            }
            RunLoop.main.add(Timer(timeInterval: 86_400, repeats: true) { _ in }, forMode: .default)
            RunLoop.main.run()
        case .limits:
            MainActor.assumeIsolated {
                let loaded = ConfigStore(path: options.configPath).load()
                if let error = loaded.error { fputs("\(error)\n", stderr) }
                let cfg = (loaded.config ?? Config()).limits
                _ = Task {
                    print(await LimitsService.report(cfg))
                    exit(0)
                }
            }
            RunLoop.main.add(Timer(timeInterval: 86_400, repeats: true) { _ in }, forMode: .default)
            RunLoop.main.run()
        case .meters:
            MainActor.assumeIsolated {
                let loaded = ConfigStore(path: options.configPath).load()
                if let error = loaded.error { fputs("\(error)\n", stderr) }
                let cfg = (loaded.config ?? Config()).limits
                _ = Task {
                    let dir = options.metersDir.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) }
                    print(await MetersReport.report(cfg, directory: dir ?? MeterFiles.standard))
                    exit(0)
                }
            }
            RunLoop.main.add(Timer(timeInterval: 86_400, repeats: true) { _ in }, forMode: .default)
            RunLoop.main.run()
        case .share:
            MainActor.assumeIsolated {
                let loaded = ConfigStore(path: options.configPath).load()
                if let error = loaded.error { fputs("\(error)\n", stderr) }
                L10n.apply((loaded.config ?? Config()).language)
                Words.use((loaded.config ?? Config()).language)
                _ = Task {
                    print(await ShareReport.report(loaded.config ?? Config()))
                    exit(0)
                }
            }
            RunLoop.main.add(Timer(timeInterval: 86_400, repeats: true) { _ in }, forMode: .default)
            RunLoop.main.run()
        case .dyson(let words):
            MainActor.assumeIsolated {
                _ = Task { exit(await DysonSetup.main(words)) }
            }
            // Serve the main queue from the main thread's run loop. dispatchMain() would drain it on a worker
            // thread, where the MainActor-bound network callbacks trap.
            RunLoop.main.add(Timer(timeInterval: 86_400, repeats: true) { _ in }, forMode: .default)
            RunLoop.main.run()
        case .widgets:
            UpdateBootstrap.start()
            let feeder = MainActor.assumeIsolated {
                let app = NSApplication.shared
                app.setActivationPolicy(.prohibited)  // no Dock icon, no menu bar, never in front
                let feeder = WidgetFeeder(options: options)
                feeder.start()
                return feeder
            }
            withExtendedLifetime(feeder) { MainActor.assumeIsolated { NSApplication.shared.run() } }
        case .run, .snapshot:
            if options.command == .run { UpdateBootstrap.start() }
            MainActor.assumeIsolated {
                let app = NSApplication.shared
                let delegate = AppDelegate(options: options)
                AppDelegate.shared = delegate  // NSApplication.delegate is weak
                app.delegate = delegate
                app.setActivationPolicy(.accessory)  // no Dock icon, never takes the menu bar
                app.run()
            }
        }
    }
}

struct Options: Sendable {
    enum Command: Equatable, Sendable { case run, snapshot, widgets, ctl([String]), windows, displays, music, tokens, limits, meters, share, dyson([String]), config, help }

    var command = Command.run
    var configPath: String?
    var windowed = false
    var demo = false
    var noAgents = false
    var save = false
    var watch = false
    var auditDay: Int?
    var comparison: UsageComparison?
    var tryVirtual = false
    var outDir = "snapshots"
    /// `meters --dir`: a meters folder other than ~/.local/state/deskdash/meters/, to try files out.
    var metersDir: String?
    var only: [String] = []

    static let usage = """
    Build with scripts/build.sh: it makes deskdash.app, which scripts/install-service.sh runs at login.
    usage:
      deskdash [--config FILE] [--windowed] [--demo]
          Run the dashboard full screen on the display named in config (the login service runs this).
          --windowed shows it in a normal window on the largest screen instead; --demo adds sample agents.
      deskdash snapshot [--config FILE] [--out DIR] [--demo] [--no-agents] [PAGE...]
          Render pages (clock, music, photos, climate, markets, agents, limits, tokens, alert) to PNG files at 1280x720 and exit. --demo draws
          sample sessions, purifier, weather, load, track and tokens instead of this Mac's own; --no-agents draws no
          sessions at all.
          The PAGE `settings` renders each Settings tab (settings-TAB.png, and settings-TAB-end.png for a tall tab
          scrolled down).
      deskdash ctl next | prev | pause | resume | reload | demo | page NAME | capture FILE
                 | hide [MINUTES] | show | quit | telegram [CHANNEL] | settings [TAB] | settings-close
                 | capture-settings FILE | chime waiting | done | limit | albums | sleep | quiet
          Control the running dashboard. quit also stops the LaunchAgent that runs it, until the next login. chime
          plays that alert's sound once, even with sounds off, to hear it. albums logs the Photos app's album names. sleep and quiet switch those now, as the menu does, until the
          schedule next changes.
      deskdash widgets [--config FILE]
          Feed the desktop widgets (scripts/build-widget.sh) on a Mac without the dock screen, such as a laptop: no
          window, menu bar icon or sounds, and nothing that touches a display. scripts/install-service.sh --widgets
          runs it at login.
      deskdash config [--config FILE] [--save]
          Print the settings that differ from the defaults. --save rewrites the file the way Settings does.
      deskdash windows
          List each display and the other apps' windows on it: what makes the dashboard stay behind them.
      deskdash displays [--try-virtual]
          List the displays, which is main, and where each sits. --try-virtual adds a virtual display for 3 s, without
          changing the main display, to check that this macOS supports display.virtualMain.
      deskdash music [--config FILE]
          Print what Music and Spotify on this Mac announce, as they announce it, and each cover found.
      deskdash tokens [--config FILE] [--watch | --audit-day YYYY-MM-DD]
          Print the tokens Claude Code and Codex used on this Mac, each day, as the tokens page counts them. --watch
          prints today's count instead, each time it changes (checked every 10 s, as the page does while it shows);
          Control-C stops. --audit-day compares retained counts with readable logs for one local day.
      deskdash tokens [--config FILE] --compare-usage SOURCE ZONE < usage.csv
          Compare normalized daily counts with the configured tool's readable logs in the supplied time zone.
          Input columns: day,new_input,cache_read,output,total. No credentials or account details.
      deskdash limits [--config FILE]
          Print the 5-hour and weekly limits of Claude Code's and Codex's plans as the limits page reads them: how
          much is left, when each resets, and when it runs out at the pace so far.
      deskdash meters [--config FILE] [--dir DIR]
          Print every meter the limits widget would show (Claude's and Codex's windows, then each file in
          ~/.local/state/deskdash/meters/, or in DIR), and what is wrong with any file there (docs/meters.md).
      deskdash share [--config FILE]
          Print the status this Mac would publish into share.folder for the other Macs, and what the folder holds:
          each other Mac, online or when last heard from, and any file that cannot be read (docs/other-macs.md).
          Writes nothing. DESKDASH_STATE=DIR moves deskdash's state folder (the machine id, the widgets' feed).
      deskdash dyson setup | test [--host HOST]
          Connect the Dyson purifier in Terminal, as Settings → Purifier does (run it yourself: it asks for a
          password), or read its sensors once.
    """

    static func parse(_ args: [String]) throws -> Options {
        var o = Options()
        var rest = args[...]
        switch rest.first {
        case "snapshot":
            o.command = .snapshot
            rest = rest.dropFirst()
        case "ctl":
            let words = Array(rest.dropFirst())
            guard !words.isEmpty else { throw OptionError("ctl needs a command") }
            o.command = .ctl(words)
            return o
        case "windows":
            o.command = .windows
            return o
        case "widgets":
            o.command = .widgets
            rest = rest.dropFirst()
        case "displays":
            o.command = .displays
            o.tryVirtual = args.dropFirst().contains("--try-virtual")
            return o
        case "music":
            o.command = .music
            rest = rest.dropFirst()
        case "tokens":
            o.command = .tokens
            rest = rest.dropFirst()
        case "limits":
            o.command = .limits
            rest = rest.dropFirst()
        case "meters":
            o.command = .meters
            rest = rest.dropFirst()
        case "share":
            o.command = .share
            rest = rest.dropFirst()
        case "dyson":
            o.command = .dyson(Array(rest.dropFirst()))
            return o
        case "config":
            o.command = .config
            rest = rest.dropFirst()
        case "help", "-h", "--help":
            o.command = .help
            return o
        default:
            break
        }
        while let arg = rest.popFirst() {
            switch arg {
            case "--config":
                guard let v = rest.popFirst() else { throw OptionError("--config needs a file") }
                o.configPath = v
            case "--out":
                guard let v = rest.popFirst() else { throw OptionError("--out needs a directory") }
                o.outDir = v
            case "--windowed": o.windowed = true
            case "--demo": o.demo = true
            case "--no-agents" where o.command == .snapshot: o.noAgents = true
            case "--save" where o.command == .config: o.save = true
            case "--compare-usage" where o.command == .tokens && !o.watch && o.auditDay == nil && o.comparison == nil:
                guard let source = rest.popFirst(), let zone = rest.popFirst() else {
                    throw OptionError(Words.t("--compare-usage needs a source and a time zone"))
                }
                o.comparison = try UsageComparison(source: source, zone: zone)
            case "--watch" where o.command == .tokens && o.auditDay == nil && o.comparison == nil: o.watch = true
            case "--audit-day" where o.command == .tokens && !o.watch && o.auditDay == nil && o.comparison == nil:
                guard let key = rest.popFirst(), let day = LocalDay.day(key: key) else {
                    throw OptionError("--audit-day needs a valid YYYY-MM-DD date")
                }
                o.auditDay = day
            case "--dir" where o.command == .meters:
                guard let v = rest.popFirst() else { throw OptionError("--dir needs a directory") }
                o.metersDir = v
            default:
                guard o.command == .snapshot, !arg.hasPrefix("-") else { throw OptionError("unknown argument '\(arg)'") }
                o.only.append(arg)
            }
        }
        return o
    }
}

struct OptionError: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

/// `deskdash ctl ...` talks to the running dashboard through a distributed notification: no socket, no port.
enum Control {
    static let notification = Notification.Name("local.deskdash.ctl")

    static func send(_ words: [String]) {
        var words = words
        // The dashboard runs in its own working directory, so hand it an absolute path.
        if ["capture", "capture-settings"].contains(words.first), words.count > 1 {
            words[1] = URL(fileURLWithPath: words[1]).standardizedFileURL.path
        }
        DistributedNotificationCenter.default().postNotificationName(
            notification, object: words.joined(separator: " "), userInfo: nil, deliverImmediately: true)
    }
}

func log(_ message: String) {
    FileHandle.standardError.write(Data("\(Date.now.ISO8601Format()) \(message)\n".utf8))
}
