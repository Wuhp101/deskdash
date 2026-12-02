import AppKit
import ServiceManagement
import SwiftUI

// Starting the feeder (`deskdash widgets`, Contents/Helpers/deskdash Feeder.app) at login, from the app itself: a
// downloaded app has no install script. The app carries the LaunchAgent (Contents/Library/LaunchAgents/
// local.deskdash.widgets.agent.plist, from Widget/Feeder-Agent.plist) and registers it with SMAppService on its first
// run; macOS then lists it in System Settings → General → Login Items, where it can also be turned off.
//
// Two ways to start the feeder, one at a time. `scripts/build-widget.sh` (contributors) installs its own agent,
// local.deskdash.widgets, in ~/Library/LaunchAgents. Their labels differ, so launchd never confuses the two; and
// whenever that script's agent is there, the script wins: the app unregisters its own and shows that the script runs
// the feeder. `scripts/build-widget.sh --remove` takes the script's agent out; the next start of the app registers its
// own again, unless it was switched off here.

@MainActor
final class FeederService: ObservableObject {
    static let shared = FeederService()

    nonisolated static let plistName = "local.deskdash.widgets.agent.plist"
    /// The agent `scripts/build-widget.sh` installs.
    nonisolated static let scriptAgent = URL(fileURLWithPath: WidgetFeed.home + "/Library/LaunchAgents/local.deskdash.widgets.plist")
    /// Set once the feeder was switched off here, so a later start of the app does not switch it back on.
    static let offKey = "feederOff"
    /// Set while this app has its agent registered, so `yieldToScript` (run with every `reload`, which the feeder
    /// asks for every minute or so) asks SMAppService nothing on a Mac where it never registered one.
    nonisolated static let registeredKey = "feederRegistered"

    enum State: Equatable { case on, needsApproval, off, script, missing }

    @Published private(set) var state = State.off
    @Published private(set) var problem: String?

    private var service: SMAppService { SMAppService.agent(plistName: Self.plistName) }

    nonisolated static var scriptInstalled: Bool { FileManager.default.fileExists(atPath: scriptAgent.path) }

    /// When the app starts: on the first run (and every run after, unless switched off here), the feeder is
    /// registered to run now and at every login.
    func start() {
        if FirstRun.trial { return refresh() }  // a scratch home (DESKDASH_HOME): register nothing with macOS
        if Self.scriptInstalled {
            Self.yieldToScript()
        } else if !UserDefaults.standard.bool(forKey: Self.offKey), service.status == .notRegistered {
            register()
        }
        refresh()
    }

    /// For `deskdash-widgets reload`, which `scripts/build-widget.sh` runs after it installs: its agent wins.
    nonisolated static func yieldToScript() {
        guard UserDefaults.standard.bool(forKey: registeredKey), scriptInstalled else { return }
        let service = SMAppService.agent(plistName: plistName)
        if service.status != .notRegistered && service.status != .notFound { try? service.unregister() }
        UserDefaults.standard.removeObject(forKey: registeredKey)
    }

    func set(on: Bool) {
        if FirstRun.trial { problem = "DESKDASH_HOME is set: a trial run registers nothing."; return }
        UserDefaults.standard.set(!on, forKey: Self.offKey)
        if on {
            register()
        } else {
            do {
                try service.unregister()
                UserDefaults.standard.removeObject(forKey: Self.registeredKey)
            } catch {
                problem = error.localizedDescription
            }
        }
        refresh()
    }

    private func register() {
        do {
            try service.register()
            UserDefaults.standard.set(true, forKey: Self.registeredKey)
            problem = nil
        } catch let error as NSError where error.code == kSMErrorLaunchDeniedByUser {
            UserDefaults.standard.set(true, forKey: Self.registeredKey)  // registered, but off in Login Items
            problem = nil  // refresh() shows that it needs approval
        } catch {
            problem = error.localizedDescription
        }
    }

    func refresh() {
        if Self.scriptInstalled { state = .script; return }
        switch service.status {
        case .enabled: state = .on
        case .requiresApproval: state = .needsApproval
        case .notFound: state = .missing
        default: state = .off
        }
    }

    /// When the feeder last wrote the widgets' data: what shows that it is running, not only allowed to.
    var lastFeed: Date? {
        let file = WidgetFeed.directory.appendingPathComponent(WidgetFeed.fileName).path
        return (try? FileManager.default.attributesOfItem(atPath: file))?[.modificationDate] as? Date
    }
}

/// The General tab's section: whether the feeder starts at login, and whether it is running.
struct FeederSection: View {
    @ObservedObject private var feeder = FeederService.shared

    var body: some View {
        Section(t("Background feeder")) {
            switch feeder.state {
            case .script:
                LabeledContent(t("Started by"), value: "scripts/build-widget.sh")
                Note(t("This Mac runs the feeder from its LaunchAgent local.deskdash.widgets, installed from the source "
                       + "code. `scripts/build-widget.sh --remove` takes it out; the app then starts the feeder itself."))
            case .missing:
                Note(t("This copy of the app carries no LaunchAgent for the feeder; build it with scripts/release-widget.sh."))
            default:
                Toggle(t("Gather data for the widgets, at login too"),
                       isOn: Binding(get: { feeder.state == .on || feeder.state == .needsApproval },
                                     set: { feeder.set(on: $0) }))
                LabeledContent(t("Now"), value: status)
                if feeder.state == .needsApproval {
                    HStack {
                        Note(t("macOS asks you to allow it: System Settings → General → Login Items, turn on deskdash Widgets."))
                        Button(t("Open Login Items")) { SMAppService.openSystemSettingsLoginItems() }
                    }
                }
                Note(t("Without it, the widgets have nothing to show but the clock."))
            }
            if let problem = feeder.problem { Note(problem) }
        }
        .onAppear { feeder.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in feeder.refresh() }
    }

    private var status: String {
        switch feeder.state {
        case .on:
            guard let last = feeder.lastFeed, Date().timeIntervalSince(last) < 600 else {
                return t("On, not running yet")
            }
            let ago = RelativeDateTimeFormatter().localizedString(for: last, relativeTo: Date())
            return t("Running: data written %@", ago)
        case .needsApproval: return t("Needs your approval in Login Items")
        default: return t("Off")
        }
    }
}
