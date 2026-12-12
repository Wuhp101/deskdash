import AudioToolbox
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
    /// What the display is calling the person's eye to, until `alert.until` or a tap: a session that has started to
    /// wait on them, or a plan limit that has become tight, as the Mac's dashboard does (`Dashboard.alert`).
    @Published var alert: Alert?
    /// Whether this iPhone reads the folder right now.
    @Published private(set) var reading = false
    /// The settings shared with the Macs (settings/phone.json in the folder; Sources/deskdash/PhoneSettings.swift).
    @Published private(set) var settings: PhoneSettings

    private var timer: Timer?
    /// What has already called for the person: each waiting session and each tight meter, so each calls once.
    private var called: Set<String>?
    private var lastRead = Date.distantPast
    private var lastTurn = Date()
    private var lastWidgetPresence: [String] = []

    init() {
        settings = PhoneShared.settings
        Words.use(settings.language)
        PhoneSnapshot.judgesAtRead = true
        if ProcessInfo.processInfo.arguments.contains("-demo") {
            PhoneShared.demo = true
            PhoneShared.write(.demo(Date()))
        }
        snapshot = PhoneShared.demo ? .demo(Date()) : PhoneShared.readSnapshot()
    }

    var hasSource: Bool { PhoneShared.demo || PhoneShared.hasFolder }

    /// A change made here: kept, written into the folder for the Macs, and applied.
    func change(_ edit: (inout PhoneSettings) -> Void) {
        apply(PhoneShared.change(edit))
    }

    /// A binding to one setting, for the settings' controls.
    func binding<T>(_ key: WritableKeyPath<PhoneSettings, T>) -> Binding<T> {
        Binding(get: { self.settings[keyPath: key] }, set: { value in self.change { $0[keyPath: key] = value } })
    }

    private func apply(_ s: PhoneSettings) {
        guard s != settings else { return }
        let language = s.language != settings.language
        settings = s
        if language {
            Words.use(s.language)
            WidgetCenter.shared.reloadAllTimelines()
        }
        applyAwake()
        page = min(page, max(0, pages.count - 1))
    }

    /// Whether the display dims now (the night hours).
    var night: Bool { settings.isNight(at: now) }

    // MARK: running

    func start() {
        // Whether the app's own iCloud folder is there (it blocks, so not here): with it, nobody chooses a folder.
        Task.detached(priority: .userInitiated) {
            let had = PhoneShared.usesCloud
            let has = PhoneShared.cloudFolder() != nil
            await MainActor.run {
                let model = PhoneModel.shared
                if has != had { model.objectWillChange.send() }
                if has, !had {
                    PhoneShared.demo = false
                    model.refresh()
                }
            }
        }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            Task { @MainActor in PhoneModel.shared.tick() }
        }
        applyAwake()
        refresh()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        UIApplication.shared.isIdleTimerDisabled = false
        PhoneAppDelegate.schedule()
    }

    private func applyAwake() { UIApplication.shared.isIdleTimerDisabled = settings.keepAwake && hasSource }

    private func tick() {
        now = Date()
        if let alert, now >= alert.until { self.alert = nil }
        if settings.turns, alert == nil, !showSettings, now.timeIntervalSince(lastTurn) >= settings.seconds {
            step(1, user: false)
        }
        // Every 15 s; every 3 s while files are still coming down from iCloud.
        let every: TimeInterval = (snapshot?.downloading?.isEmpty == false) ? 3 : 15
        if now.timeIntervalSince(lastRead) >= every { refresh() }
    }

    func step(_ by: Int, user: Bool = true) {
        if user { alert = nil }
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
                    model.snapshot = fresh
                    model.problem = nil
                    model.apply(PhoneShared.settings)
                    model.reloadWidgets(fresh)
                    model.callForAttention(fresh)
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
        let presence = s.shown(at: now).map { "\($0.id) \(s.offline($0, at: now)) \($0.agents?.waiting ?? 0)" }
        if presence != lastWidgetPresence || now.timeIntervalSince(lastWidgetReload) > 60 {
            lastWidgetPresence = presence
            lastWidgetReload = now
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    // MARK: alerts

    /// A session that has started to wait, or a meter that has become tight, since the last read: the display goes to
    /// its page and holds it, a frame blinks around it for 20 s (on the 1 s tick, as on the Mac), and, with `sound`
    /// on, a short sound plays. What was already so when the app opened calls nothing.
    func callForAttention(_ s: PhoneSnapshot) {
        let now = Date()
        let waiting = s.sessions(at: now).filter { $0.session.state == "waiting" }
            .map { "wait \($0.mac) \($0.session.name) \($0.session.since.timeIntervalSince1970)" }
        let tight = s.meters.filter { $0.reading(at: now).level >= .runningOut }.map { "meter \($0.id)" }
        let current = Set(waiting + tight)
        defer { called = current }
        guard let called else { return }
        let new = current.subtracting(called)
        guard !new.isEmpty else { return }
        let kind: Alert.Kind = new.contains { $0.hasPrefix("wait ") } ? .waiting : .limit
        alert = Alert(kind: kind, until: now.addingTimeInterval(20))
        if let i = pages.firstIndex(of: kind == .waiting ? .agents : .limits) {
            page = i
            lastTurn = now.addingTimeInterval(45)
        }
        if settings.sound { AudioServicesPlaySystemSound(kind == .waiting ? 1007 : 1013) }
    }

    struct Alert: Equatable {
        enum Kind { case waiting, limit }
        var kind: Kind
        var until: Date
        var color: Color { kind == .waiting ? Tint.waiting : Tint.down }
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

    /// The display's pages, in the order the settings give, the ones with nothing to show left out: every Mac
    /// together, the sessions, the plan limits, the tokens, each Mac on its own. Every Mac together when all are off.
    var pages: [DisplayPage] {
        guard let snapshot else { return [] }
        var out: [DisplayPage] = []
        for page in settings.shown {
            switch page {
            case "overview": out.append(.overview)
            case "agents": if !snapshot.sessions(at: now).isEmpty { out.append(.agents) }
            case "limits": if !snapshot.meters.isEmpty { out.append(.limits) }
            case "tokens": if snapshot.tokens(at: now).week > 0 { out.append(.tokens) }
            case "macs":
                out += snapshot.shown(at: now).filter { !snapshot.offline($0, at: now) && $0.system != nil }.map { .mac($0.id) }
            default: break
            }
        }
        return out.isEmpty ? [.overview] : out
    }
}

enum DisplayPage: Equatable {
    case overview, agents, limits, tokens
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
                // At night grey first, then red (below), so every color keeps its brightness in red, as StandBy does.
                DisplayView(model: model).grayscale(model.night ? 1 : 0)
                if model.night {
                    // As StandBy at night: everything red and dim, by multiplying, so nothing moves.
                    Color(red: 1, green: 0.16, blue: 0.1).blendMode(.multiply).ignoresSafeArea().allowsHitTesting(false)
                    Color.black.opacity(0.35).ignoresSafeArea().allowsHitTesting(false)
                }
                if let alert = model.alert, Int(model.now.timeIntervalSince1970) % 2 == 0 {
                    RoundedRectangle(cornerRadius: 44).strokeBorder(alert.color, lineWidth: 8)
                        .ignoresSafeArea().allowsHitTesting(false)
                }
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
                        case .tokens: TokensPage(snapshot: snapshot, now: model.now, wide: wide)
                        case .mac(let id):
                            if let mac = snapshot.macs.first(where: { $0.id == id }) {
                                MacPage(mac: mac, now: snapshot.judged(model.now), wide: wide)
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
            Freshness(model: model, size: 13)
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
                                MacCard(mac: macs[i], now: snapshot.judged(now), big: macs.count <= 2, history: true)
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
                source
                if !PhoneShared.demo, PhoneShared.hasFolder { status }
                display
                Section {
                    NavigationLink(Words.t("Pages")) { PagesSettings(model: model) }
                    NavigationLink(Words.t("Macs")) { MacsSettings(model: model) }
                    Picker(Words.t("Language"), selection: model.binding(\.language)) {
                        Text(Words.t("The iPhone's")).tag("")
                        ForEach(Words.available, id: \.self) { Text(Words.name(of: $0)).tag($0) }
                    }
                } header: {
                    Text(Words.t("What it shows"))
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

    private var source: some View {
        Section {
            LabeledContent(Words.t("Folder"), value: PhoneShared.demo ? Words.t("Sample Macs")
                           : PhoneShared.usesCloud ? Words.t("iCloud (by itself)")
                           : PhoneShared.folderName ?? Words.t("None"))
            if !PhoneShared.usesCloud {
                Button(Words.t("Choose the deskdash folder")) {
                    model.showSettings = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { model.pickingFolder = true }
                }
            }
            if PhoneShared.usesCloud, let name = PhoneShared.folderName {
                LabeledContent(Words.t("Also reads"), value: name)
                Button(Words.t("Stop reading this folder"), role: .destructive) {
                    PhoneShared.forgetFolder()
                    model.snapshot = nil  // its Macs are no longer read: not kept from before either
                    model.refresh()
                }
            }
            if PhoneShared.demo {
                Button(Words.t("Stop showing sample Macs")) { model.stopDemo() }
            }
        } header: {
            Text(Words.t("Where the Macs write"))
        } footer: {
            if PhoneShared.usesCloud {
                Text(Words.t("Nothing to set: the Macs signed in to the same iCloud account find this iPhone's folder and write into it."))
            } else {
                Text(Words.t("In Files: iCloud Drive › deskdash, then Open."))
            }
        }
    }

    /// When the folder was last read and what each Mac's file said, as the investigation of a slow start needed.
    private var status: some View {
        Section {
            if let s = model.snapshot {
                LabeledContent(Words.t("Last read"), value: Self.ago(s.written, now: model.now))
                ForEach(s.macs.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }, id: \.id) { mac in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(mac.name).lineLimit(1).minimumScaleFactor(0.7)
                        Text(s.offline(mac, at: model.now) ? "\(Words.t("Offline")) · \(Self.ago(mac.written, now: model.now))"
                             : Words.t("Wrote %@", Self.ago(mac.written, now: model.now)))
                            .font(.footnote).foregroundStyle(s.offline(mac, at: model.now) ? Tint.secondary : Tint.up)
                    }
                }
                if let n = s.downloading?.count, n > 0 {
                    LabeledContent(Words.t("Coming from iCloud"), value: "\(n)")
                }
                ForEach((s.problems ?? [:]).keys.sorted(), id: \.self) { file in
                    LabeledContent(file, value: s.problems?[file] ?? "")
                }
            } else {
                Text(model.problem ?? Words.t("Reading the folder…"))
            }
        } header: {
            Text(Words.t("Data"))
        } footer: {
            Text(Words.t("For the Macs to show at once: in Files, long-press iCloud Drive › deskdash and choose Keep Downloaded."))
        }
    }

    /// "Just now" for the last 10 s (and for a time a moment ahead of the clock), else "2 min ago".
    static func ago(_ date: Date, now: Date) -> String {
        now.timeIntervalSince(date) < 10 ? Words.t("Just now") : Say.ago(date, now: now)
    }

    private var display: some View {
        Section {
            Toggle(Words.t("Turn pages by themselves"), isOn: model.binding(\.turns))
            if model.settings.turns {
                Picker(Words.t("Each page"), selection: model.binding(\.seconds)) {
                    ForEach([8.0, 10, 15, 20, 30, 60], id: \.self) { Text(Words.t("%d seconds", Int($0))).tag($0) }
                    if ![8.0, 10, 15, 20, 30, 60].contains(model.settings.seconds) {
                        Text(Words.t("%d seconds", Int(model.settings.seconds))).tag(model.settings.seconds)
                    }
                }
            }
            Toggle(Words.t("Keep the screen on"), isOn: model.binding(\.keepAwake))
            Toggle(Words.t("A sound when a session needs you"), isOn: model.binding(\.sound))
            Toggle(Words.t("Dim at night"), isOn: Binding(get: { !model.settings.night.isEmpty },
                                                          set: { on in model.change { $0.night = on ? "22:00-07:00" : "" } }))
            if let (from, to) = PhoneSettings.window(model.settings.night) {
                DatePicker(Words.t("From"), selection: nightEnd(from, start: true), displayedComponents: .hourAndMinute)
                DatePicker(Words.t("Until"), selection: nightEnd(to, start: false), displayedComponents: .hourAndMinute)
            }
        } header: {
            Text(Words.t("Display"))
        } footer: {
            Text(Words.t("For an iPhone standing on the desk, on its charger. A tap on the left or right turns the page. At night the screen turns dim and red, as StandBy does."))
        }
    }

    /// One end of the night hours as a time of day today, for a picker.
    private func nightEnd(_ minutes: Int, start: Bool) -> Binding<Date> {
        Binding(get: { Calendar.current.startOfDay(for: Date()).addingTimeInterval(Double(minutes) * 60) },
                set: { date in
                    let c = Calendar.current.dateComponents([.hour, .minute], from: date)
                    let picked = String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0)
                    model.change { s in
                        guard let (from, to) = PhoneSettings.window(s.night) else { return }
                        let other = String(format: "%02d:%02d", (start ? to : from) / 60, (start ? to : from) % 60)
                        s.night = start ? "\(picked)-\(other)" : "\(other)-\(picked)"
                    }
                })
    }
}

/// Which pages show, and in what order: dragged by their handles, each switched on or off. Shared with the Macs.
struct PagesSettings: View {
    @ObservedObject var model: PhoneModel

    var body: some View {
        List {
            Section {
                ForEach(model.settings.ordered, id: \.self) { page in
                    Toggle(PhoneSettings.name(page), isOn: Binding(
                        get: { !model.settings.off.contains(page) },
                        set: { on in model.change { s in
                            s.off.removeAll { $0 == page }
                            if !on { s.off.append(page) }
                        } }))
                }
                .onMove { from, to in
                    model.change { s in
                        var order = s.ordered
                        order.move(fromOffsets: from, toOffset: to)
                        s.order = order
                    }
                }
            } footer: {
                Text(Words.t("Drag to change the order. A page with nothing to show is skipped. The same settings are in deskdash Widgets on your Macs: Other Macs › iPhone."))
            }
        }
        .environment(\.editMode, .constant(.active))
        .navigationTitle(Words.t("Pages"))
    }
}

/// Which Macs show on this iPhone. Shared with the Macs.
struct MacsSettings: View {
    @ObservedObject var model: PhoneModel

    var body: some View {
        List {
            Section {
                let macs = (model.snapshot?.macs ?? []).sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                ForEach(macs, id: \.id) { mac in
                    Toggle(mac.name, isOn: Binding(
                        get: { !model.settings.hidden.contains(mac.id) },
                        set: { on in model.change { s in
                            s.hidden.removeAll { $0 == mac.id }
                            if !on { s.hidden.append(mac.id) }
                        } }))
                }
                if macs.isEmpty { Text(Words.t("No Mac has written here yet")) }
            } footer: {
                Text(Words.t("A Mac switched off here stays off this iPhone and its widgets, and keeps writing for the others."))
            }
        }
        .navigationTitle(Words.t("Macs"))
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
        let online = s.map { snap in snap.shown(at: model.now).filter { !snap.offline($0, at: model.now) }.count } ?? 0
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                if s?.demo == true {
                    Text(Words.t("SAMPLE")).font(.dash(12, .heavy)).foregroundStyle(.black).lineLimit(1).fixedSize()
                        .padding(.horizontal, 6).padding(.vertical, 2).background(Capsule().fill(Tint.secondary))
                }
                Spacer()
                Freshness(model: model, size: 14)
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
                    case .tokens: TokensPage(snapshot: snapshot, now: model.now, wide: true, compact: true)
                    case .mac(let id):
                        if let mac = snapshot.macs.first(where: { $0.id == id }) {
                            MacCard(mac: mac, now: snapshot.judged(model.now), big: true, history: true).padding(-14)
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
        let offline = snapshot.offline(mac, at: now)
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

/// How fresh the Macs on screen are: when this iPhone last read the folder, or that it is reading it now, once that
/// read is more than 90 s old (`PhoneSnapshot.judged` then holds the Macs as they were).
struct Freshness: View {
    @ObservedObject var model: PhoneModel
    let size: CGFloat

    var body: some View {
        if let s = model.snapshot, s.demo != true {
            let age = model.now.timeIntervalSince(s.written)
            Group {
                if age > 90 {
                    Label(Words.t("Updating…"), systemImage: "arrow.triangle.2.circlepath")
                        .foregroundStyle(Tint.waiting)
                } else {
                    Label(age < 10 ? Words.t("Just now") : Words.t("%ds ago", Int(age)), systemImage: "icloud")
                        .foregroundStyle(Tint.secondary)
                }
            }
            .font(.dash(size, .semibold)).lineLimit(1).fixedSize()
        }
    }
}

/// The tokens every Mac counted: today's, large, split by agent, and each Mac's; the last 7 days beside.
struct TokensPage: View {
    let snapshot: PhoneSnapshot
    let now: Date
    let wide: Bool
    /// The card on its side: today and the agents, no Macs.
    var compact = false

    var body: some View {
        let t = snapshot.tokens(at: now)
        let agents = t.agents(week: t.today == 0)
        VStack(alignment: .leading, spacing: compact ? 12 : 18) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(Words.t("Today")).font(.dash(16, .semibold)).foregroundStyle(Tint.secondary)
                    Text(Say.tokens(t.today)).font(.dash(compact ? 54 : 72, .heavy)).foregroundStyle(Tint.text)
                        .lineLimit(1).minimumScaleFactor(0.5)
                }
                Spacer(minLength: 12)
                VStack(alignment: .trailing, spacing: 0) {
                    Text(Words.t("7 days")).font(.dash(16, .semibold)).foregroundStyle(Tint.secondary)
                    Text(Say.tokens(t.week)).font(.dash(compact ? 30 : 36, .heavy)).foregroundStyle(Tint.secondary)
                        .lineLimit(1).minimumScaleFactor(0.5)
                }
            }
            if !compact { Spacer(minLength: 0) }
            let total = max(1, agents.reduce(0) { $0 + $1.tokens })
            GeometryReader { g in
                HStack(spacing: 3) {
                    ForEach(agents, id: \.agent) { a in
                        Rectangle().fill(Self.tint(a.agent))
                            .frame(width: max(4, (g.size.width - CGFloat(agents.count - 1) * 3) * CGFloat(a.tokens) / CGFloat(total)))
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            .frame(height: compact ? 14 : 22)
            VStack(spacing: compact ? 6 : 14) {
                ForEach(agents, id: \.agent) { a in
                    HStack(spacing: 10) {
                        Circle().fill(Self.tint(a.agent)).frame(width: 14, height: 14)
                        Text(Self.name(a.agent)).font(.dash(compact ? 17 : 24, .heavy)).foregroundStyle(Tint.text)
                        Spacer(minLength: 8)
                        Text(Say.tokens(a.tokens)).font(.dash(compact ? 19 : 28, .heavy)).foregroundStyle(Tint.text)
                        Text(Say.percent(Double(a.tokens) / Double(total))).font(.dash(15, .semibold))
                            .foregroundStyle(Tint.secondary).frame(width: 50, alignment: .trailing)
                    }
                    .lineLimit(1)
                }
            }
            if t.today == 0 {
                Text(Words.t("No tokens yet today: the last 7 days by agent.")).font(.dash(14, .medium))
                    .foregroundStyle(Tint.secondary)
            }
            if !compact, t.macs.count > 1 {
                Spacer(minLength: 0)
                Text(t.today > 0 ? Words.t("Today, by Mac") : Words.t("7 days, by Mac")).font(.dash(16, .semibold))
                    .foregroundStyle(Tint.secondary)
                let most = max(1, t.macs.map { t.today > 0 ? $0.today : $0.week }.max() ?? 1)
                VStack(spacing: 10) {
                    ForEach(Array(t.macs.filter { (t.today > 0 ? $0.today : $0.week) > 0 }.prefix(wide ? 3 : 5).enumerated()),
                            id: \.offset) { _, mac in
                        let n = t.today > 0 ? mac.today : mac.week
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(mac.name).font(.dash(20, .bold)).foregroundStyle(Tint.text).lineLimit(1)
                                    .minimumScaleFactor(0.7)
                                Spacer(minLength: 8)
                                Text(Say.tokens(n)).font(.dash(20, .heavy)).foregroundStyle(Tint.secondary)
                            }
                            GeometryReader { g in
                                Capsule().fill(Tint.faint).overlay(alignment: .leading) {
                                    Capsule().fill(Tint.secondary).frame(width: g.size.width * CGFloat(n) / CGFloat(most))
                                }
                            }
                            .frame(height: 8)
                        }
                    }
                }
            }
            if compact || t.macs.count <= 1 { Spacer(minLength: 0) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    static func tint(_ agent: String) -> Color {
        switch agent {
        case "claude": Color(red: 0.85, green: 0.47, blue: 0.34)
        case "codex": Color(red: 0.36, green: 0.78, blue: 0.70)
        case "gemini": Color(red: 0.30, green: 0.55, blue: 1.0)
        default: Color(red: 0.70, green: 0.52, blue: 1.0)
        }
    }

    static func name(_ agent: String) -> String {
        switch agent {
        case "claude": "Claude"
        case "codex": "ChatGPT"
        case "gemini": "Gemini"
        case "muse": "Muse"
        default: agent.capitalized
        }
    }
}
