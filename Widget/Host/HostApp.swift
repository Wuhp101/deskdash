import AppKit
import SwiftUI
import WidgetKit

// deskdash Widgets.app: carries the widget extension (macOS loads widgets from an app), and is where the rotating
// widgets' pages are set: which to show and in which order, with all and none at a click. (A widget's own Edit sheet
// can neither reorder a list by dragging nor hold buttons; whether it turns by itself, how fast, and its market
// symbols stay there.) `deskdash-widgets reload` (what hooks/claude-usage.sh and deskdash widgets run) asks the
// widgets to read their data again now.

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

let chinese = Locale.preferredLanguages.first?.hasPrefix("zh") ?? false

func t(_ en: String, _ zh: String) -> String { chinese ? zh : en }

/// The pages as the window edits them; every change is saved and the widgets redraw at once.
final class PagesModel: ObservableObject {
    @Published var pages = WidgetPages.read()

    func isOn(_ page: String) -> Bool { !pages.off.contains(page) }

    func set(_ page: String, on: Bool) {
        pages.off.removeAll { $0 == page }
        if !on { pages.off.append(page) }
        save()
    }

    func move(from source: IndexSet, to destination: Int) {
        pages.order.move(fromOffsets: source, toOffset: destination)
        save()
    }

    /// One place up (-1) or down (+1): the buttons beside each row, for when dragging is awkward.
    func step(_ page: String, _ by: Int) {
        guard let i = pages.order.firstIndex(of: page), pages.order.indices.contains(i + by) else { return }
        pages.order.swapAt(i, i + by)
        save()
    }

    func all(_ on: Bool) {
        pages.off = on ? [] : WidgetPages.all
        save()
    }

    /// The dashboard's own order again; which pages are ticked stays as it is.
    func resetOrder() {
        pages.order = WidgetPages.all
        save()
    }

    private func save() {
        try? pages.write()
        WidgetCenter.shared.reloadTimelines(ofKind: "deskdash.rotate")
    }
}

struct HostView: View {
    @StateObject private var model = PagesModel()

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(t("Rotating pages", "輪播頁面")).font(.title2.bold())
            Text(t("Tick the pages the rotating widgets show, and drag them into order (or use the arrows). Changes apply at once.",
                   "勾選輪播小工具要播的頁面，拖曳或用右邊的箭頭調整順序。改了立刻生效。"))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button(t("Select All", "全選")) { model.all(true) }
                Button(t("Select None", "全不選")) { model.all(false) }
                Spacer()
                Button(t("Default Order", "恢復預設順序")) { model.resetOrder() }
            }
            List {
                ForEach(model.pages.order, id: \.self) { page in
                    HStack {
                        Image(systemName: "line.3.horizontal").foregroundStyle(.tertiary)
                        Toggle(WidgetPages.name(page, chinese: chinese), isOn: Binding(
                            get: { model.isOn(page) }, set: { model.set(page, on: $0) }))
                        Spacer()
                        Button { model.step(page, -1) } label: { Image(systemName: "chevron.up") }
                            .disabled(page == model.pages.order.first)
                            .help(t("Move up", "上移"))
                            .accessibilityLabel(t("Move \(page) up", "上移\(WidgetPages.name(page, chinese: chinese))"))
                        Button { model.step(page, 1) } label: { Image(systemName: "chevron.down") }
                            .disabled(page == model.pages.order.last)
                            .help(t("Move down", "下移"))
                            .accessibilityLabel(t("Move \(page) down", "下移\(WidgetPages.name(page, chinese: chinese))"))
                    }
                    .buttonStyle(.borderless)
                    .padding(.vertical, 2)
                }
                .onMove { model.move(from: $0, to: $1) }
            }
            .listStyle(.bordered(alternatesRowBackgrounds: true))
            .frame(height: 290)
            if model.pages.shown.isEmpty {
                Text(t("With none ticked, the widgets show the clock.", "全部不選時，小工具會顯示時鐘。"))
                    .font(.footnote).foregroundStyle(.orange)
            }
            Divider()
            Text(t("Whether a widget turns by itself, how long each page stays, and its market symbols: right-click the "
                   + "widget → Edit. To add widgets: right-click the desktop → Edit Widgets, search for “deskdash”.",
                   "自動輪播、每頁停留多久、市場代號：在小工具上按右鍵 →「編輯」。新增小工具：在桌面按右鍵 →「編輯小工具」，搜尋「deskdash」。"))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(22)
        .frame(width: 440)
    }
}
