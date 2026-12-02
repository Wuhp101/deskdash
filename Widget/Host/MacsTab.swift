import AppKit
import SwiftUI

// The Macs tab: the shared folder through which this Mac and the owner's other Macs see each other (config `share`,
// Sources/deskdash/Share.swift and RemoteStatus.swift, docs/other-macs.md): the folder, this Mac's name, whether it
// publishes, whether session names go along, and the Macs found there with when each last wrote. It reads the folder
// itself, so what it lists does not wait for the feeder.

/// The folder as last read: the other Macs, this Mac's own file, what is still coming from iCloud, what cannot be read.
final class MacsFinder: ObservableObject {
    @Published var scan = RemoteFolder.Scan()
    @Published var own: RemoteStatus?
    @Published var error: String?
    @Published var read: Date?
    private var folderFor = ""

    var ownID: String? { RemoteFolder.ownID() }

    /// Reads `folder` off the main thread (iCloud may make a read wait while it brings a file down).
    func load(_ folder: String) {
        folderFor = folder
        guard !folder.isEmpty else {
            (scan, own, read) = (RemoteFolder.Scan(), nil, nil)
            return
        }
        DispatchQueue.global(qos: .utility).async {
            let (scan, own) = Self.look(folder, ownID: RemoteFolder.ownID())
            DispatchQueue.main.async {
                guard self.folderFor == folder else { return }
                (self.scan, self.own, self.read) = (scan, own, Date())
            }
        }
    }

    /// The same, at once, for drawing the tab offscreen.
    func loadNow(_ folder: String) {
        folderFor = folder
        (scan, own) = Self.look(folder, ownID: ownID)
        read = Date()
    }

    private static func look(_ folder: String, ownID: String?) -> (RemoteFolder.Scan, RemoteStatus?) {
        let url = URL(fileURLWithPath: RemoteFolder.expand(folder), isDirectory: true)
        let scan = RemoteFolder.scan(url, ownID: ownID)
        let own = ownID.flatMap { id in
            (try? Data(contentsOf: url.appendingPathComponent(RemoteFolder.fileName(id))))
                .flatMap { try? RemoteFolder.coder().decode(RemoteStatus.self, from: $0) }
        }
        return (scan, own)
    }
}

struct MacsTab: View {
    @ObservedObject var model: SettingsModel
    @StateObject private var finder: MacsFinder

    init(model: SettingsModel, finder: MacsFinder = MacsFinder()) {
        self.model = model
        _finder = StateObject(wrappedValue: finder)
    }

    static let iCloudRoot = WidgetFeed.home + "/Library/Mobile Documents/com~apple~CloudDocs"

    var body: some View {
        let folder = model.config.value("share", "folder") as? String ?? ""
        Form {
            Section(t("Shared folder", "共用資料夾")) {
                LabeledContent(t("Folder", "資料夾")) {
                    HStack {
                        Text(folder.isEmpty ? t("None: off", "未設定：關閉") : Self.shown(folder))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.head)
                        Button(t("Choose…", "選擇…")) { chooseFolder() }
                    }
                }
                HStack {
                    Button(t("Use iCloud Drive", "使用 iCloud 雲碟")) { useICloud() }
                        .disabled(!FileManager.default.fileExists(atPath: Self.iCloudRoot))
                    if !folder.isEmpty {
                        Button(t("Stop sharing", "停止共用")) { set("folder", "") }
                    }
                }
                if let error = finder.error { Note(error) }
                if !FileManager.default.fileExists(atPath: Self.iCloudRoot) {
                    Note(t("iCloud Drive is off on this Mac: System Settings → Apple Account → iCloud → iCloud Drive. Or choose "
                           + "a folder another sync shares (Dropbox, Syncthing, a NAS share).",
                           "這台 Mac 沒有開啟 iCloud 雲碟：系統設定 → Apple 帳號 → iCloud → iCloud 雲碟。"
                           + "也可以選其他同步工具共用的資料夾（Dropbox、Syncthing、NAS 分享）。"))
                }
                Note(t("Each Mac writes a small status file into this folder and reads the others'. Choose the same folder on "
                       + "each Mac: one your own sync already shares between them. Nothing goes anywhere else.",
                       "每台 Mac 都在這個資料夾寫一個小小的狀態檔，也讀其他 Mac 的。每台 Mac 都選同一個資料夾，"
                       + "選你自己的同步工具已經在共用的那一個；資料不會送去別的地方。"))
                Note(t("macOS asks once before deskdash may read iCloud Drive (for this app, and for deskdash Feeder, which "
                       + "runs in the background). That question is for the person at this Mac: answer it here.",
                       "macOS 第一次會先問能不能讓 deskdash 讀取 iCloud 雲碟（這個 App 問一次，背景執行的 deskdash Feeder "
                       + "也會問一次）。這要由坐在這台 Mac 前的人回答。"))
            }
            Section(t("This Mac", "這台 Mac")) {
                TextField(t("Name", "名稱"), text: model.binding("share", "name", ""), prompt: Text(Self.computerName))
                Toggle(t("Write this Mac's status into the folder", "把這台 Mac 的狀態寫進資料夾"),
                       isOn: model.binding("share", "publish", true))
                Toggle(t("Include session names", "包含工作名稱"), isOn: model.binding("share", "sessionNames", false))
                Note(t("Off, the other Macs see only how many sessions need you or are working. A session's title and its "
                       + "project's name can say what you are working on, and the file goes wherever the folder syncs.",
                       "關閉時，其他 Mac 只看得到有幾個工作在等你、幾個在進行。工作的標題和專案名稱可能透露你在做什麼，"
                       + "而這個檔案會跟著資料夾同步到各處。"))
            }
            Section(t("Macs found", "找到的 Mac")) {
                found(folder)
            }
        }
        .formStyle(.grouped)
        .onAppear { finder.load(folder) }
        .onChange(of: folder) { _, new in finder.load(new) }
    }

    @ViewBuilder
    private func found(_ folder: String) -> some View {
        let now = Date()
        let scan = finder.scan
        if folder.isEmpty {
            Note(t("Choose a folder first.", "請先選資料夾。"))
        } else if finder.read != nil, !scan.listed {
            Note(t("The folder cannot be read: it is not there, or macOS has not let this app read it yet.",
                   "讀不到這個資料夾：資料夾不存在，或 macOS 還沒允許這個 App 讀取。"))
        } else {
            if let own = finder.own {
                row(own, now: now, label: t("This Mac", "這台 Mac") + " · " + own.name)
            }
            let shown = RemoteFolder.shown(scan.macs, at: now)
            let forgotten = scan.macs.filter { mac in !shown.contains { $0.id == mac.id } }
            ForEach(shown + forgotten, id: \.id) { row($0, now: now, label: $0.name) }
            ForEach(scan.downloading, id: \.self) { file in
                LabeledContent(file) { Text(t("coming from iCloud", "正從 iCloud 下載")).foregroundStyle(.secondary) }
            }
            ForEach(scan.problems.keys.sorted(), id: \.self) { file in
                LabeledContent(file) { Text(scan.problems[file] ?? "").foregroundStyle(.secondary) }
            }
            if finder.own == nil, scan.macs.isEmpty, scan.downloading.isEmpty {
                Note(t("No Mac has written here yet. A Mac writes within a minute of its folder being set.",
                       "還沒有 Mac 寫入。設定好資料夾後，一分鐘內就會寫入。"))
            }
            HStack {
                if !forgotten.isEmpty {
                    Note(t("Not heard from in 30 days: left off the widgets. Delete its file to forget it.",
                           "超過 30 天沒有消息的 Mac 不會顯示在小工具上；刪掉它的檔案就會忘記它。"))
                }
                Spacer()
                Button(t("Look again", "重新整理")) { finder.load(folder) }
            }
        }
    }

    private func row(_ mac: RemoteStatus, now: Date, label: String) -> some View {
        let offline = mac.offline(at: now)
        let ago = Self.ago(mac.written, now)
        return LabeledContent {
            Text(offline ? t("offline, last wrote \(ago)", "離線，最後寫入：\(ago)") : t("online, wrote \(ago)", "在線上，寫入：\(ago)"))
                .foregroundStyle(offline ? .orange : .secondary)
        } label: {
            HStack(spacing: 6) {
                Circle().fill(offline ? Color.gray : Color.green).frame(width: 8, height: 8)
                Text(label)
            }
        }
    }

    // MARK: actions

    private func set(_ key: String, _ value: Any?) {
        model.config.set("share", key, value)
        model.config.save()
        model.objectWillChange.send()
    }

    /// Sets iCloud Drive's deskdash folder, making it now: the first time, macOS asks whether this app may.
    private func useICloud() {
        let path = RemoteFolder.iCloudDrive
        do {
            try FileManager.default.createDirectory(atPath: RemoteFolder.expand(path), withIntermediateDirectories: true)
            finder.error = nil
            set("folder", path)
        } catch {
            finder.error = t("Could not make the folder in iCloud Drive: \(error.localizedDescription)",
                             "無法在 iCloud 雲碟建立資料夾：\(error.localizedDescription)")
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.message = t("A folder your Macs already share", "你的 Mac 之間已經在同步的資料夾")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        finder.error = nil
        let home = WidgetFeed.home
        set("folder", url.path.hasPrefix(home + "/") ? "~" + url.path.dropFirst(home.count) : url.path)
    }

    // MARK: words

    static var computerName: String { Host.current().localizedName ?? "Mac" }

    /// The folder as a person reads it: "iCloud Drive › deskdash", or the path with ~.
    static func shown(_ folder: String) -> String {
        let path = RemoteFolder.expand(folder)
        if path.hasPrefix(iCloudRoot + "/") {
            return t("iCloud Drive", "iCloud 雲碟") + " › " + path.dropFirst(iCloudRoot.count + 1).replacingOccurrences(of: "/", with: " › ")
        }
        return (path as NSString).abbreviatingWithTildeInPath
    }

    static func ago(_ date: Date, _ now: Date) -> String {
        let f = RelativeDateTimeFormatter()
        f.locale = Locale(identifier: chinese ? "zh-Hant-TW" : "en-US")
        f.unitsStyle = .full
        return now.timeIntervalSince(date) < 60 ? t("just now", "剛剛") : f.localizedString(for: date, relativeTo: now)
    }
}
