import AppKit
import SwiftUI
import WidgetKit

// deskdash Widgets.app: only there to carry the widget extension (macOS loads widgets from an app). Opened, it says
// how to add the widget; `deskdash-widgets reload` (what hooks/claude-usage.sh runs) asks the widgets to read their
// data again now rather than at their next timeline refresh.

@main
enum Main {
    static func main() {
        if CommandLine.arguments.dropFirst().first == "reload" {
            WidgetCenter.shared.reloadAllTimelines()
            RunLoop.main.run(until: Date() + 0.5)  // let the request reach the widget service before exiting
            exit(0)
        }
        HostApp.main()
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        WidgetCenter.shared.reloadAllTimelines()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

struct HostApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        WindowGroup("deskdash") {
            HostView()
        }
        .windowResizability(.contentSize)
    }
}

struct HostView: View {
    private var chinese: Bool { Locale.preferredLanguages.first?.hasPrefix("zh") ?? false }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(chinese ? "deskdash 小工具已安裝" : "deskdash widgets are installed")
                .font(.title2.bold())
            Text(chinese
                 ? "在桌面空白處按右鍵 → 編輯小工具，搜尋「deskdash」，把「Claude 額度」拖到桌面上。"
                 : "Right-click the desktop → Edit Widgets, search for “deskdash”, and drag “Claude limits” onto the desktop.")
            Text(chinese
                 ? "數字來自 ~/.local/state/deskdash/limits/claude.json，Claude 桌面版的對話會順便更新它。"
                 : "The numbers come from ~/.local/state/deskdash/limits/claude.json, which Claude sessions keep current.")
                .foregroundStyle(.secondary)
        }
        .padding(24)
        .frame(width: 420, alignment: .leading)
    }
}
