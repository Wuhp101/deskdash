import BackgroundTasks
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WidgetKit

// deskdash for iPhone (docs/iphone.md): the Macs at a glance, full screen, for an iPhone standing on the desk as a
// second display; and the widgets (Phone/Widgets), fed from here. No view state in @State (CLAUDE.md): it lives in
// `PhoneModel`, an ObservableObject, as in the Mac app's settings.

@main
struct PhoneApp: App {
    @UIApplicationDelegateAdaptor(PhoneAppDelegate.self) var delegate
    @ObservedObject private var model = PhoneModel.shared

    var body: some Scene {
        WindowGroup {
            RootView(model: model)
                .preferredColorScheme(.dark)
                .onOpenURL { _ in model.showSettings = false }
        }
    }
}

final class PhoneAppDelegate: NSObject, UIApplicationDelegate {
    static let refreshTask = "local.deskdash.phone.refresh"

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.refreshTask, using: nil) { task in
            Self.schedule()
            let work = Task.detached(priority: .utility) {
                if !PhoneShared.demo, PhoneShared.current(readFolder: true) != nil {
                    WidgetCenter.shared.reloadAllTimelines()
                }
                task.setTaskCompleted(success: true)
            }
            task.expirationHandler = { work.cancel() }
        }
        return true
    }

    /// Asks iOS to wake the app now and then to read the folder for the widgets; iOS decides when (often every 15 to
    /// 60 minutes, less on low battery).
    static func schedule() {
        let request = BGAppRefreshTaskRequest(identifier: refreshTask)
        request.earliestBeginDate = Date(timeIntervalSinceNow: 15 * 60)
        try? BGTaskScheduler.shared.submit(request)
    }
}

/// Everything the app shows and keeps.
@MainActor
final class PhoneModel: ObservableObject {
    static let shared = PhoneModel()

    @Published var snapshot: PhoneSnapshot?
    @Published var now = Date()
    @Published var page = 0
    @Published var showSettings = false
    @Published var pickingFolder = false
    @Published var problem: String?
    /// Turn the pages by themselves, every `pageSeconds`.
    @Published var turns: Bool { didSet { PhoneShared.defaults.set(!turns, forKey: "holdPage") } }
    @Published var keepAwake: Bool {
        didSet { PhoneShared.defaults.set(!keepAwake, forKey: "letSleep"); applyAwake() }
    }
    let pageSeconds: TimeInterval = 15

    private var timer: Timer?
    private var reading = false
    private var lastRead = Date.distantPast
    private var lastTurn = Date()
    private var lastWidgetPresence: [String] = []

    init() {
        turns = !PhoneShared.defaults.bool(forKey: "holdPage")
        keepAwake = !PhoneShared.defaults.bool(forKey: "letSleep")
        if ProcessInfo.processInfo.arguments.contains("-demo") {
            PhoneShared.demo = true
            PhoneShared.write(.demo(Date()))
        }
        snapshot = PhoneShared.demo ? .demo(Date()) : PhoneShared.readSnapshot()
    }

    var hasSource: Bool { PhoneShared.demo || PhoneShared.hasFolder }

    // MARK: running

    func start() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            Task { @MainActor in PhoneModel.shared.tick() }
        }
        applyAwake()
        let shown = snapshot
        Task.detached(priority: .utility) {
            Diagnostics.note("opened, showing \(shown?.demo == true ? "demo" : Diagnostics.describe(shown?.macs ?? [], at: Date()))")
        }
        refresh()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        UIApplication.shared.isIdleTimerDisabled = false
        PhoneAppDelegate.schedule()
    }

    private func applyAwake() { UIApplication.shared.isIdleTimerDisabled = keepAwake && hasSource }

    private func tick() {
        now = Date()
        if turns, !showSettings, now.timeIntervalSince(lastTurn) >= pageSeconds { step(1, user: false) }
        // Every 15 s; every 3 s while files are still coming down from iCloud.
        let every: TimeInterval = (snapshot?.downloading?.isEmpty == false) ? 3 : 15
        if now.timeIntervalSince(lastRead) >= every { refresh() }
    }

    func step(_ by: Int, user: Bool = true) {
        let count = pages.count
        guard count > 0 else { return }
        page = ((page + by) % count + count) % count
        lastTurn = Date()
    }

    /// Reads the folder off the main thread; the widgets are asked to redraw when what they show changed.
    func refresh() {
        lastRead = Date()
        if PhoneShared.demo {
            snapshot = .demo(Date())
            return
        }
        guard PhoneShared.hasFolder, !reading else { return }
        reading = true
        let previous = snapshot
        Task.detached(priority: .userInitiated) {
            let fresh = PhoneShared.read(after: previous)
            if let fresh { PhoneShared.write(fresh) }
            await MainActor.run {
                let model = PhoneModel.shared
                model.reading = false
                if let fresh {
                    Task.detached(priority: .utility) {
                        Diagnostics.note("on screen: \(fresh.shown(at: Date()).filter { !$0.offline(at: Date()) }.count) online of \(fresh.shown(at: Date()).count)")
                    }
                    model.snapshot = fresh
                    model.problem = nil
                    model.reloadWidgets(fresh)
                } else {
                    model.problem = Words.t("The folder could not be read. Choose it again in Settings.")
                }
            }
        }
    }

    /// While the app shows, iOS does not count widget reloads against their daily budget: redraw them when a Mac
    /// comes or goes, or a session starts or stops waiting, and at most once a minute otherwise.
    private var lastWidgetReload = Date.distantPast
    private func reloadWidgets(_ s: PhoneSnapshot) {
        let presence = s.shown(at: now).map { "\($0.id) \($0.offline(at: now)) \($0.agents?.waiting ?? 0)" }
        if presence != lastWidgetPresence || now.timeIntervalSince(lastWidgetReload) > 60 {
            lastWidgetPresence = presence
            lastWidgetReload = now
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    // MARK: the source

    func chose(_ url: URL) {
        do {
            try PhoneShared.remember(folder: url)
            PhoneShared.demo = false
            snapshot = nil
            problem = nil
            applyAwake()
            refresh()
        } catch {
            problem = Words.t("The folder could not be read. Choose it again in Settings.")
        }
    }

    func lookFirst() {
        PhoneShared.demo = true
        snapshot = .demo(Date())
        applyAwake()
        PhoneShared.write(snapshot!)
        WidgetCenter.shared.reloadAllTimelines()
        objectWillChange.send()
    }

    func stopDemo() {
        PhoneShared.demo = false
        snapshot = PhoneShared.readSnapshot()
        objectWillChange.send()
        refresh()
    }

    // MARK: pages

    /// The display's pages: every Mac together, the sessions, the plan limits, then each Mac on its own.
    var pages: [DisplayPage] {
        guard let snapshot else { return [] }
        let macs = snapshot.shown(at: now)
        var out: [DisplayPage] = [.overview]
        if !snapshot.sessions(at: now).isEmpty { out.append(.agents) }
        if !snapshot.meters.isEmpty { out.append(.limits) }
        out += macs.filter { !$0.offline(at: now) && $0.system != nil }.map { .mac($0.id) }
        return out
    }
}

enum DisplayPage: Equatable {
    case overview, agents, limits
    case mac(String)
}

// MARK: views

struct RootView: View {
    @ObservedObject var model: PhoneModel
    @Environment(\.scenePhase) private var phase

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if ProcessInfo.processInfo.arguments.contains("-gallery") {
                WidgetGallery(snapshot: model.snapshot, now: model.now)
            } else if model.hasSource {
                DisplayView(model: model)
            } else {
                WelcomeView(model: model)
            }
        }
        .sheet(isPresented: $model.showSettings) { SettingsView(model: model) }
        // Files' folder picker: the folder chosen stays readable through a security-scoped bookmark.
        .fileImporter(isPresented: $model.pickingFolder, allowedContentTypes: [.folder]) { result in
            if case .success(let url) = result { model.chose(url) }
        }
        .onChange(of: phase) { _, phase in phase == .active ? model.start() : model.stop() }
        .onAppear { model.start() }
        .statusBarHidden(model.hasSource)
        .persistentSystemOverlays(.hidden)
    }
}

/// The first run: what it is, and the two ways in.
struct WelcomeView: View {
    @ObservedObject var model: PhoneModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                Image(systemName: "macbook.and.iphone").font(.system(size: 64)).foregroundStyle(Tint.up)
                    .padding(.top, 40)
                Text(Words.t("Your Macs, on your iPhone")).font(.dash(34, .heavy)).foregroundStyle(Tint.text)
                Text(Words.t("deskdash on each Mac writes its status into iCloud Drive's deskdash folder (deskdash Widgets › Other Macs). This iPhone reads the same folder: nothing else is needed, and nothing leaves your iCloud."))
                    .font(.dash(17, .medium)).foregroundStyle(Tint.secondary)
                Button { model.pickingFolder = true } label: {
                    Label(Words.t("Choose the deskdash folder"), systemImage: "folder.badge.plus")
                        .font(.dash(19)).frame(maxWidth: .infinity).padding(.vertical, 14)
                }
                .buttonStyle(.borderedProminent).tint(Tint.up).foregroundStyle(.black)
                Text(Words.t("In Files: iCloud Drive › deskdash, then Open."))
                    .font(.dash(14, .medium)).foregroundStyle(Tint.secondary)
                Button { model.lookFirst() } label: {
                    Text(Words.t("Look first, with sample Macs")).font(.dash(17)).frame(maxWidth: .infinity).padding(.vertical, 10)
                }
                .buttonStyle(.bordered).tint(Tint.secondary)
                if let problem = model.problem {
                    Text(problem).font(.dash(15, .semibold)).foregroundStyle(Tint.down)
                }
            }
            .padding(28)
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
        }
    }
}

/// The second display: one page at a time, full screen, turning by itself; a tap on either side turns it, and the
/// gear in the corner opens the settings.
struct DisplayView: View {
    @ObservedObject var model: PhoneModel

    var body: some View {
        GeometryReader { g in
            if g.size.width > g.size.height {
                StandByView(model: model)
            } else {
                upright(g)
            }
        }
    }

    /// Upright: the time on a line, the page under it.
    private func upright(_ g: GeometryProxy) -> some View {
        Group {
            let wide = false
            let pages = model.pages
            let page = pages.isEmpty ? DisplayPage.overview : pages[min(model.page, pages.count - 1)]
            VStack(spacing: 10) {
                header(pages: pages.count, wide: wide)
                Group {
                    if let snapshot = model.snapshot {
                        switch page {
                        case .overview: OverviewPage(snapshot: snapshot, now: model.now, wide: wide)
                        case .agents: AgentsPage(snapshot: snapshot, now: model.now, wide: wide)
                        case .limits: LimitsPage(snapshot: snapshot, now: model.now, wide: wide)
                        case .mac(let id):
                            if let mac = snapshot.macs.first(where: { $0.id == id }) {
                                MacPage(mac: mac, now: model.now, wide: wide)
                            }
                        }
                    } else {
                        VStack(spacing: 12) {
                            ProgressView().tint(Tint.secondary)
                            Text(model.problem ?? Words.t("Reading the folder…")).font(.dash(17, .medium))
                                .foregroundStyle(model.problem == nil ? Tint.secondary : Tint.down)
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(SpatialTapGesture().onEnded { tap in
                    model.step(tap.location.x < g.size.width / 3 ? -1 : 1)
                })
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
    }

    private func header(pages: Int, wide: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(model.now, format: .dateTime.hour().minute()).font(.dash(wide ? 30 : 26, .heavy)).foregroundStyle(Tint.text)
                .lineLimit(1).fixedSize()
            if let s = model.snapshot {
                let waiting = s.waiting(at: model.now)
                if waiting > 0 {
                    Label(Words.t("%d waiting", waiting), systemImage: "hand.raised.fill")
                        .font(.dash(wide ? 18 : 16, .heavy)).foregroundStyle(Tint.waiting).lineLimit(1).fixedSize()
                }
                if s.demo == true {
                    Text(Words.t("SAMPLE")).font(.dash(12, .heavy)).foregroundStyle(.black).lineLimit(1).fixedSize()
                        .padding(.horizontal, 6).padding(.vertical, 2).background(Capsule().fill(Tint.secondary))
                }
            }
            Spacer(minLength: 4)
            if pages > 1, wide {
                HStack(spacing: 5) {
                    ForEach(0..<pages, id: \.self) { i in
                        Circle().fill(i == model.page ? Tint.text : Tint.faint).frame(width: 6, height: 6)
                    }
                }
            }
            Button { model.showSettings = true } label: {
                Image(systemName: "gearshape.fill").font(.system(size: 18)).foregroundStyle(Tint.faint)
            }
            .accessibilityLabel(Words.t("Settings"))
        }
    }
}

// MARK: pages

struct OverviewPage: View {
    let snapshot: PhoneSnapshot
    let now: Date
    let wide: Bool

    var body: some View {
        let macs = snapshot.shown(at: now)
        if macs.isEmpty {
            NoMacs(snapshot: snapshot)
        } else {
            let columns = wide ? min(4, macs.count) : min(2, macs.count)
            let rows = Int(ceil(Double(macs.count) / Double(columns)))
            Grid(horizontalSpacing: 10, verticalSpacing: 10) {
                ForEach(0..<rows, id: \.self) { r in
                    GridRow {
                        ForEach(0..<columns, id: \.self) { c in
                            let i = r * columns + c
                            if i < macs.count {
                                MacCard(mac: macs[i], now: now, big: macs.count <= 2, history: true)
                            } else {
                                Color.clear
                            }
                        }
                    }
                }
            }
        }
    }
}

struct AgentsPage: View {
    let snapshot: PhoneSnapshot
    let now: Date
    let wide: Bool
    var most: Int? = nil

    var body: some View {
        let sessions = snapshot.sessions(at: now)
        let rows = most ?? (wide ? 5 : 9)
        VStack(spacing: 0) {
            ForEach(Array(sessions.prefix(rows).enumerated()), id: \.offset) { i, item in
                if i > 0 { Rectangle().fill(Tint.faint).frame(height: 1) }
                HStack(spacing: 14) {
                    RoundedRectangle(cornerRadius: 3).fill(Tint.state(item.session.state)).frame(width: 6)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.session.name).font(.dash(wide ? 24 : 20, .heavy)).foregroundStyle(Tint.text).lineLimit(1)
                        Text("\(item.mac) · \(item.session.project)").font(.dash(wide ? 15 : 14, .medium))
                            .foregroundStyle(Tint.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(Say.state(item.session.state)).font(.dash(wide ? 20 : 17, .heavy))
                            .foregroundStyle(Tint.state(item.session.state))
                        Text(Say.ago(item.session.since, now: now)).font(.dash(13, .medium)).foregroundStyle(Tint.secondary)
                    }
                }
                .padding(.vertical, 6)
                .frame(maxHeight: .infinity)
            }
            if sessions.count > rows {
                Text(Words.t("+%d more", sessions.count - rows)).font(.dash(14, .semibold)).foregroundStyle(Tint.secondary)
            }
        }
    }
}

struct LimitsPage: View {
    let snapshot: PhoneSnapshot
    let now: Date
    let wide: Bool
    var most: Int? = nil

    var body: some View {
        let meters = snapshot.meters.sorted { $0.reading(at: now).tightness < $1.reading(at: now).tightness }
        let shown = Array(meters.prefix(most ?? (wide ? 6 : 8)))
        let columns = most == nil && wide && shown.count > 3 ? 2 : 1
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 24), count: columns), spacing: wide ? 18 : 22) {
            ForEach(Array(shown.enumerated()), id: \.offset) { _, m in
                MeterBar(meter: m, now: now, size: wide ? 18 : 17)
            }
        }
        .frame(maxHeight: .infinity, alignment: .center)
    }
}

/// One Mac, large: CPU and memory with their last 10 minutes, temperature, battery, disk, sessions.
struct MacPage: View {
    let mac: RemoteStatus
    let now: Date
    let wide: Bool

    var body: some View {
        if let system = mac.system {
            let layout = wide ? AnyLayout(HStackLayout(spacing: 18)) : AnyLayout(VStackLayout(spacing: 14))
            VStack(alignment: .leading, spacing: 10) {
                MacTitle(mac: mac, now: now, size: wide ? 26 : 24)
                layout {
                    gauge("CPU", system.cpu ?? 0, history: system.cpuHistory)
                    gauge(Words.t("Memory"), system.memory, history: system.memoryHistory,
                          caption: "\(Say.bytes(system.memoryUsed)) / \(Say.bytes(system.memoryTotal))")
                    facts(system)
                }
            }
        }
    }

    private func gauge(_ title: String, _ share: Double, history: [Double?], caption: String? = nil) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.dash(16, .semibold)).foregroundStyle(Tint.secondary)
            Text(Say.percent(share)).font(.dash(wide ? 64 : 56, .heavy)).foregroundStyle(Tint.load(share))
                .minimumScaleFactor(0.5).lineLimit(1)
            Spark(values: history, color: Tint.load(share)).frame(maxHeight: .infinity)
            if let caption { Text(caption).font(.dash(13, .medium)).foregroundStyle(Tint.secondary) }
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 16).fill(Tint.panel))
    }

    private func facts(_ system: WidgetFeed.System) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let t = system.temperature {
                fact("thermometer.medium", "\(Int(t.rounded()))°C", t >= 85 ? Tint.down : t >= 70 ? Tint.waiting : Tint.text)
            }
            if let b = mac.battery {
                fact(b.onPower ? "battery.100.bolt" : "battery.50", Say.percent(b.level),
                     b.level < 0.2 && !b.onPower ? Tint.down : Tint.text)
            }
            if let disk = system.volumes.first(where: \.isInternal) {
                let used = disk.total > 0 ? 1 - disk.free / disk.total : 0
                fact("internaldrive", Words.t("%@ free", Say.bytes(disk.free)), Tint.load(used))
            }
            if let a = mac.agents {
                fact("gearshape.2.fill", Words.t("%d working", a.working), a.working > 0 ? Tint.working : Tint.secondary)
                if a.waiting > 0 { fact("hand.raised.fill", Words.t("%d waiting", a.waiting), Tint.waiting) }
            }
            if let tokens = mac.tokens, tokens.today > 0 {
                fact("number", Words.t("%@ tokens today", Say.tokens(tokens.today)), Tint.text)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 16).fill(Tint.panel))
    }

    private func fact(_ symbol: String, _ text: String, _ color: Color) -> some View {
        Label(text, systemImage: symbol).font(.dash(wide ? 20 : 18, .bold)).foregroundStyle(color).lineLimit(1)
            .minimumScaleFactor(0.7)
    }
}

// MARK: settings

struct SettingsView: View {
    @ObservedObject var model: PhoneModel

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    LabeledContent(Words.t("Folder"), value: PhoneShared.demo ? Words.t("Sample Macs")
                                   : PhoneShared.folderName ?? Words.t("None"))
                    Button(Words.t("Choose the deskdash folder")) {
                        model.showSettings = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { model.pickingFolder = true }
                    }
                    if PhoneShared.demo {
                        Button(Words.t("Stop showing sample Macs")) { model.stopDemo() }
                    }
                } header: {
                    Text(Words.t("Where the Macs write"))
                } footer: {
                    Text(Words.t("In Files: iCloud Drive › deskdash, then Open."))
                }
                Section {
                    Toggle(Words.t("Turn pages by themselves"), isOn: $model.turns)
                    Toggle(Words.t("Keep the screen on"), isOn: $model.keepAwake)
                } header: {
                    Text(Words.t("Display"))
                } footer: {
                    Text(Words.t("For an iPhone standing on the desk, on its charger. A tap on the left or right turns the page."))
                }
                Section {
                    Text(Words.t("Long-press the Home Screen or Lock Screen, tap Edit, then add the deskdash widgets. On a charger, turned on its side, StandBy shows them large."))
                } header: {
                    Text(Words.t("Widgets"))
                }
            }
            .navigationTitle(Words.t("Settings"))
            .toolbar { Button(Words.t("Done")) { model.showSettings = false } }
        }
        .preferredColorScheme(.dark)
    }
}

// MARK: on its side

/// On its side, as StandBy: a large clock on the left, and on the right one card at a time, turning by itself: every Mac
/// in a list, the sessions, the plan limits, then each Mac with its rings. A tap on the clock goes back, on the card on.
struct StandByView: View {
    @ObservedObject var model: PhoneModel

    var body: some View {
        GeometryReader { g in
            let gap: CGFloat = 12
            HStack(spacing: gap) {
                clock(height: g.size.height)
                    .frame(width: (g.size.width - gap) * 0.44)
                    .contentShape(Rectangle())
                    .onTapGesture { model.step(-1) }
                card
                    .contentShape(Rectangle())
                    .onTapGesture { model.step(1) }
            }
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 6)
    }

    private func clock(height: CGFloat) -> some View {
        let s = model.snapshot
        let waiting = s?.waiting(at: model.now) ?? 0
        let online = s.map { snap in snap.shown(at: model.now).filter { !$0.offline(at: model.now) }.count } ?? 0
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                if s?.demo == true {
                    Text(Words.t("SAMPLE")).font(.dash(12, .heavy)).foregroundStyle(.black).lineLimit(1).fixedSize()
                        .padding(.horizontal, 6).padding(.vertical, 2).background(Capsule().fill(Tint.secondary))
                }
                Spacer()
                Button { model.showSettings = true } label: {
                    Image(systemName: "gearshape.fill").font(.system(size: 18)).foregroundStyle(Tint.faint)
                }
                .accessibilityLabel(Words.t("Settings"))
            }
            Spacer(minLength: 0)
            Text(model.now, format: .dateTime.hour(.defaultDigits(amPM: .omitted)).minute())
                .font(.system(size: height * 0.42, weight: .heavy, design: .rounded)).monospacedDigit()
                .foregroundStyle(Tint.text).lineLimit(1).minimumScaleFactor(0.4)
            Text(model.now, format: .dateTime.weekday(.wide).month().day())
                .font(.dash(22, .bold)).foregroundStyle(Tint.secondary).lineLimit(1).minimumScaleFactor(0.6)
                .environment(\.locale, Words.locale)
            Spacer(minLength: 0)
            if s != nil {
                if waiting > 0 {
                    Label(Words.t("%d waiting", waiting), systemImage: "hand.raised.fill")
                        .font(.dash(26, .heavy)).foregroundStyle(Tint.waiting)
                } else {
                    Label(Words.t("%d online", online), systemImage: "desktopcomputer")
                        .font(.dash(22, .bold)).foregroundStyle(online > 0 ? Tint.up : Tint.secondary)
                }
            }
        }
        .lineLimit(1)
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    private var card: some View {
        let pages = model.pages
        let page = pages.isEmpty ? DisplayPage.overview : pages[min(model.page, pages.count - 1)]
        return VStack(spacing: 8) {
            Group {
                if let snapshot = model.snapshot {
                    switch page {
                    case .overview: MacList(snapshot: snapshot, now: model.now)
                    case .agents: AgentsPage(snapshot: snapshot, now: model.now, wide: true, most: 4)
                    case .limits: LimitsPage(snapshot: snapshot, now: model.now, wide: true, most: 4)
                    case .mac(let id):
                        if let mac = snapshot.macs.first(where: { $0.id == id }) {
                            MacCard(mac: mac, now: model.now, big: true, history: true).padding(-14)
                        }
                    }
                } else {
                    VStack(spacing: 12) {
                        ProgressView().tint(Tint.secondary)
                        Text(model.problem ?? Words.t("Reading the folder…")).font(.dash(17, .medium))
                            .foregroundStyle(model.problem == nil ? Tint.secondary : Tint.down)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if pages.count > 1 {
                HStack(spacing: 6) {
                    ForEach(0..<pages.count, id: \.self) { i in
                        Circle().fill(i == model.page ? Tint.text : Tint.faint).frame(width: 6, height: 6)
                    }
                }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 28).fill(Tint.panel))
    }
}

/// Every Mac on a line, for the card on its side: name, then CPU and memory, or offline and since when.
struct MacList: View {
    let snapshot: PhoneSnapshot
    let now: Date

    var body: some View {
        let macs = Array(snapshot.shown(at: now).prefix(5))
        if macs.isEmpty {
            NoMacs(snapshot: snapshot)
        } else {
            list(macs)
        }
    }

    private func list(_ macs: [RemoteStatus]) -> some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Text("CPU").frame(width: 84, alignment: .trailing)
                Text(Words.t("Memory")).frame(width: 84, alignment: .trailing)
            }
            .font(.dash(13, .semibold)).foregroundStyle(Tint.secondary)
            ForEach(Array(macs.enumerated()), id: \.offset) { i, mac in
                if i > 0 { Rectangle().fill(Tint.faint).frame(height: 1) }
                row(mac).frame(maxHeight: .infinity)
            }
        }
    }

    private func row(_ mac: RemoteStatus) -> some View {
        let offline = mac.offline(at: now)
        return HStack(spacing: 8) {
            Circle().fill(offline ? Tint.idle : (mac.agents?.waiting ?? 0) > 0 ? Tint.waiting : Tint.up)
                .frame(width: 10, height: 10)
            Text(mac.name).font(.dash(20, .heavy)).foregroundStyle(offline ? Tint.secondary : Tint.text)
                .lineLimit(1).minimumScaleFactor(0.7)
            if let w = mac.agents?.waiting, w > 0, !offline { WaitingBadge(count: w) }
            Spacer(minLength: 6)
            if offline {
                Text("\(Words.t("Offline")) · \(Say.ago(mac.written, now: now))").font(.dash(15, .medium))
                    .foregroundStyle(Tint.secondary).lineLimit(1).fixedSize()
            } else if let system = mac.system {
                figure(system.cpu ?? 0)
                figure(system.memory)
            }
        }
    }

    private func figure(_ share: Double) -> some View {
        Text(Say.percent(share)).font(.dash(30, .heavy)).foregroundStyle(Tint.load(share))
            .lineLimit(1).fixedSize().frame(width: 84, alignment: .trailing)
    }
}

/// Why no Mac shows: the files still coming down from iCloud, a file that could not be read, an empty folder, or a
/// folder with no Mac's file in it.
struct NoMacs: View {
    let snapshot: PhoneSnapshot

    var body: some View {
        VStack(spacing: 10) {
            if let downloading = snapshot.downloading, !downloading.isEmpty {
                ProgressView().tint(Tint.secondary).scaleEffect(1.4).padding(.bottom, 6)
                Text(Words.t("Bringing %d files down from iCloud…", downloading.count)).font(.dash(20)).foregroundStyle(Tint.text)
            } else {
                Image(systemName: "desktopcomputer").font(.system(size: 48)).foregroundStyle(Tint.faint)
                Text(Words.t("No Mac has written here yet")).font(.dash(20)).foregroundStyle(Tint.text)
                Group {
                    if let problem = snapshot.problems?.sorted(by: { $0.key < $1.key }).first {
                        Text(Words.t("%@ could not be read: %@", problem.key, problem.value))
                    } else if snapshot.items == 0 {
                        Text(Words.t("This folder is empty. Is it the deskdash folder in iCloud Drive?"))
                    } else if let items = snapshot.items {
                        Text(Words.t("%d items here, none of them a Mac's status file.", items))
                    }
                    Text(Words.t("On each Mac: deskdash Widgets › Other Macs › Use iCloud Drive."))
                }
                .font(.dash(15, .medium)).foregroundStyle(Tint.secondary)
            }
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
