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
                .onOpenURL { model.openWidget($0) }
        }
    }
}

final class PhoneAppDelegate: NSObject, UIApplicationDelegate {
    static let refreshTask = "local.deskdash.phone.refresh"

    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        let reader = PhoneShared.reader
        WatchBridge.shared.refresh()
        BGTaskScheduler.shared.register(forTaskWithIdentifier: Self.refreshTask, using: nil) { task in
            Self.schedule()
            let work = Task.detached(priority: .utility) {
                let fresh = PhoneShared.backgroundRefresh(reader: reader)
                if fresh {
                    WidgetCenter.shared.reloadAllTimelines()
                    await WatchBridge.shared.refresh()
                }
                task.setTaskCompleted(success: fresh && !Task.isCancelled)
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
    @Published var customPortrait = UserDefaults.standard.integer(forKey: "board.portrait") {
        didSet { UserDefaults.standard.set(customPortrait, forKey: "board.portrait") }
    }
    @Published var customLandscape = UserDefaults.standard.integer(forKey: "board.landscape") {
        didSet { UserDefaults.standard.set(customLandscape, forKey: "board.landscape") }
    }
    @Published var inspected: DisplayPage?
    @Published var paused = false
    private var history: [DisplayPage] = []
    private var origin: DisplayPage?

    func openWidget(_ url: URL) {
        guard let route = PhoneRoute(url: url) else { return }
        // Each widget tap starts a new inspection. Back returns directly to the dashboard.
        history.removeAll()
        inspected = nil
        review = nil
        switch route {
        case .agents: inspect(.agents)
        case .overview: inspect(.overview)
        case .device(let id): inspect(.mac(id))
        }
    }

    func inspect(_ target: DisplayPage) {
        if inspected == nil, pages.indices.contains(page) { origin = pages[page] }
        if let inspected, inspected != target { history.append(inspected) }
        showSettings = false
        alert = nil
        inspected = target
    }

    func back() {
        if let previous = history.popLast() { inspected = previous; return }
        if let origin { page = pages.firstIndex(of: origin) ?? 0 }
        origin = nil
        inspected = nil
        deferTurn()
    }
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
    private var attention = PhoneAttentionTracker()
    @Published var review: PhoneAttention?
    private var retry = ReportRetry()
    private var lastTurn = Date()
    private var lastWidgetPresence: [WidgetReportPresence] = []

    init() {
        settings = PhoneShared.settings
        Words.use(settings.language)
        if ProcessInfo.processInfo.arguments.contains("-demo") {
            PhoneShared.demo = true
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
        let visibility = s.hidden != settings.hidden
        let language = s.language != settings.language
        settings = s
        if language { Words.use(s.language) }
        if visibility { attention.updateVisibility(s) }
        if let snapshot { pruneAttention(snapshot, at: Date()) }
        if visibility { WatchBridge.shared.refresh() }
        if visibility || language { WidgetCenter.shared.reloadAllTimelines() }
        applyAwake()
        page = min(page, max(0, pages.count - 1))
    }

    /// Whether the display dims now (the night hours).
    var night: Bool { settings.isNight(at: now) }

    // MARK: running

    func start() {
        WatchBridge.shared.refresh()
        // refresh() discovers the container off the main thread, including after a temporary outage.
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
        if !PhoneShared.demo { PhoneAppDelegate.schedule() }
    }

    private func applyAwake() { UIApplication.shared.isIdleTimerDisabled = settings.keepAwake && hasSource }

    private func tick() {
        now = Date()
        if let snapshot { pruneAttention(snapshot, at: now) }
        if settings.turns, !paused, inspected == nil, review == nil, alert == nil, !showSettings, now.timeIntervalSince(lastTurn) >= settings.seconds {
            step(1, user: false)
        }
        if retry.due(at: now, normal: hasSource ? 15 : 60) { refresh() }
    }

    func deferTurn() { lastTurn = Date() }

    func step(_ by: Int, user: Bool = true) {
        if user { alert = nil }
        let count = pages.count
        guard count > 0 else { return }
        page = ((page + by) % count + count) % count
        lastTurn = Date()
    }

    /// Reads the folder off the main thread; the widgets are asked to redraw when what they show changed.
    func refresh() {
        guard !reading else { return }
        if PhoneShared.demo {
            retry.record(pending: false, at: Date())
            snapshot = .demo(Date())
            return
        }
        let hadFolder = PhoneShared.hasFolder
        reading = true
        let active = PhoneShared.scope
        let previous = snapshot
        let reader = PhoneShared.reader
        Task.detached(priority: .userInitiated) {
            let fresh = PhoneShared.read(after: previous, reader: reader).flatMap(PhoneShared.save)
            await MainActor.run {
                let model = PhoneModel.shared
                model.reading = false
                guard PhoneShared.scope == active else { model.sourceChanged(); return }
                model.applyAwake()
                let pending = fresh.map { $0.downloading?.isEmpty == false || $0.problems?.isEmpty == false }
                model.retry.record(pending: pending ?? (hadFolder || PhoneShared.hasFolder || previous != nil), at: Date())
                if let fresh {
                    model.snapshot = fresh
                    model.problem = nil
                    model.apply(PhoneShared.settings)
                    model.reloadWidgets(fresh)
                    WatchBridge.shared.refresh()
                    model.callForAttention(fresh)
                } else if hadFolder || PhoneShared.hasFolder || previous != nil {
                    model.problem = Words.t("Cannot read reports right now. Retrying automatically.")
                }
            }
        }
    }

    /// While the app shows, iOS does not count widget reloads against their daily budget: redraw them when a Mac
    /// comes or goes, or a session starts or stops waiting, and at most once a minute otherwise.
    private var lastWidgetReload = Date.distantPast
    private func reloadWidgets(_ s: PhoneSnapshot) {
        let presence = s.shown(at: now).map { WidgetReportPresence($0, at: now, exactWaiting: true) }
        if presence != lastWidgetPresence || now < lastWidgetReload || now.timeIntervalSince(lastWidgetReload) > 60 {
            lastWidgetPresence = presence
            lastWidgetReload = now
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    // MARK: alerts

    /// Expiry and withdrawal apply even while paused or viewing Settings.
    /// Pruning must never generate a fresh transition or extend a banner.
    private func pruneAttention(_ snapshot: PhoneSnapshot, at time: Date) {
        guard alert != nil || review != nil else { return }
        let visible = snapshot.shown(at: time)
        let meters = snapshot.meters(at: time)
        if let review {
            let valid = review.current(visible, meters: meters, settings: settings, at: time)
            if valid != review { self.review = valid }
        }
        if let alert {
            let routes = alert.routes.current(visible, meters: meters, settings: settings, at: time)
            if time >= alert.until || routes.isEmpty { self.alert = nil }
            else if routes != alert.routes { self.alert = Alert(routes: routes, until: alert.until) }
        }
    }

    /// A session that has started to wait, or a meter that has become tight, since the last read: the display goes to
    /// its page and holds it, a frame blinks around it for 20 s (on the 1 s tick, as on the Mac), and, with `sound`
    /// on, a short sound plays. What was already so when the app opened calls nothing.
    func callForAttention(_ s: PhoneSnapshot) {
        let now = Date()
        let visible = s.shown(at: now)
        let meters = s.meters(at: now)
        let fresh = attention.observe(visible, meters: meters, settings: settings, at: now)
        guard inspected == nil, !paused, !showSettings, UIApplication.shared.applicationState == .active else {
            pruneAttention(s, at: now)
            return
        }
        if let review {
            var current = review.current(visible, meters: meters, settings: settings, at: now)
            current.include(fresh)
            self.review = current
            return
        }
        var routes = PhoneAttention()
        if let existing = alert, now < existing.until {
            routes = existing.routes.current(visible, meters: meters, settings: settings, at: now)
        }
        routes.include(fresh)
        guard !routes.isEmpty else { alert = nil; return }
        let until = fresh.isEmpty ? alert?.until ?? now : now + 20
        let next = Alert(routes: routes, until: until)
        alert = next
        let kind = next.kind
        guard !fresh.isEmpty else { return }
        let destination: DisplayPage = kind == .waiting ? .agents : kind == .limit ? .limits : .board
        if let i = pages.firstIndex(of: destination) {
            page = i
            lastTurn = now.addingTimeInterval(45)
        }
        if settings.sound && !settings.isNight(at: now) { AudioServicesPlaySystemSound(kind == .waiting ? 1007 : 1013) }
    }

    struct Alert: Equatable {
        enum Kind { case waiting, limit, board }
        var kind: Kind { !routes.waiting.isEmpty ? .waiting : !routes.meters.isEmpty ? .limit : .board }
        var routes: PhoneAttention
        var until: Date
        var color: Color { kind == .waiting ? Tint.waiting : Tint.down }
    }

    // MARK: the source

    func chose(_ url: URL) {
        do {
            try PhoneShared.remember(folder: url)
            sourceChanged()
        } catch {
            problem = Words.t("The folder could not be read. Choose it again in Settings.")
        }
    }

    func sourceChanged() {
        retry = ReportRetry()
        WatchBridge.shared.refresh()
        history = []
        origin = nil
        inspected = nil
        page = 0
        alert = nil
        problem = nil
        attention = PhoneAttentionTracker()
        review = nil
        snapshot = PhoneShared.demo ? .demo(Date()) : PhoneShared.readSnapshot()
        applyAwake()
        WidgetCenter.shared.reloadAllTimelines()
        refresh()
    }

    func lookFirst() {
        PhoneShared.demo = true
        sourceChanged()
    }

    func stopDemo() {
        PhoneShared.demo = false
        sourceChanged()
    }

    // MARK: pages

    /// The display's pages, in the order the settings give, the ones with nothing to show left out: every Mac
    /// together, the sessions, the plan limits, the tokens, each Mac on its own. Every Mac together when all are off.
    var pages: [DisplayPage] {
        guard let snapshot else { return [] }
        var out: [DisplayPage] = settings.boardEnabled && !settings.boardCards.isEmpty ? [.board] : []
        for page in settings.shown {
            switch page {
            case "overview": out.append(.overview)
            case "agents": if !snapshot.work(at: now).isEmpty { out.append(.agents) }
            case "limits": if !snapshot.meters(at: now).isEmpty { out.append(.limits) }
            case "tokens": if snapshot.tokens(at: now).week > 0 { out.append(.tokens) }
            case "macs":
                out += snapshot.shown(at: now).filter { !snapshot.offline($0, at: now) && $0.system != nil }.map { .mac($0.id) }
            default: break
            }
        }
        return out.isEmpty ? [.overview] : out
    }
}

enum DisplayPage: Hashable {
    case board, overview, agents, limits, tokens
    case mac(String)
}

// MARK: views

struct RootView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var model: PhoneModel
    @Environment(\.scenePhase) private var phase

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if ProcessInfo.processInfo.arguments.contains("-gallery") {
                WidgetGallery(snapshot: model.snapshot, now: model.now)
            } else if model.hasSource {
                // At night grey first, then red (below), so every color keeps its brightness in red, as StandBy does.
                DisplayView(model: model)
                    .safeAreaInset(edge: .bottom, spacing: 0) {
                        if let alert = model.alert {
                            HStack {
                                Button {
                                    model.review = alert.routes
                                    model.alert = nil
                                } label: {
                                    Label(Words.t("Review alerts"), systemImage: "bell.fill")
                                        .frame(maxWidth: .infinity, minHeight: 44)
                                }
                                Button { model.alert = nil; model.deferTurn() } label: {
                                    Image(systemName: "xmark").frame(width: 44, height: 44)
                                }.accessibilityLabel(Words.t("Dismiss alert"))
                            }
                            .font(.headline).foregroundStyle(alert.color).background(.black)
                            .padding(.horizontal, 12)
                        }
                    }
                    .grayscale(model.night ? 1 : 0)
                if model.night {
                    // As StandBy at night: everything red and dim, by multiplying, so nothing moves.
                    Color(red: 1, green: 0.16, blue: 0.1).blendMode(.multiply).ignoresSafeArea().allowsHitTesting(false)
                    Color.black.opacity(0.35).ignoresSafeArea().allowsHitTesting(false)
                }
                if let alert = model.alert, reduceMotion || Int(model.now.timeIntervalSince1970) % 2 == 0 {
                    RoundedRectangle(cornerRadius: 44).strokeBorder(alert.color.opacity(reduceMotion ? 0.55 : 1), lineWidth: reduceMotion ? 4 : 8)
                        .ignoresSafeArea().allowsHitTesting(false)
                }
            } else {
                WelcomeView(model: model)
            }
        }
        .fontDesign(.rounded)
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
        GeometryReader { bounds in
            let wide = bounds.size.width > bounds.size.height
            let layout = wide ? AnyLayout(HStackLayout(spacing: 32)) : AnyLayout(VStackLayout(spacing: 26))
            ScrollView {
                layout {
                    VStack(alignment: .leading, spacing: wide ? 12 : 20) {
                        Image(systemName: PhoneShared.reader == .pad ? "ipad" : "macbook.and.iphone").font(.system(size: wide ? 44 : 64)).foregroundStyle(Ink.mint)
                        Text(PhoneShared.reader == .pad ? Words.t("Your Macs, on your iPad") : Words.t("Your Macs, on your iPhone")).font(.dash(wide ? 27 : 32, .heavy)).foregroundStyle(Tint.text)
                            .lineLimit(1).minimumScaleFactor(0.65)
                        Text(Words.t("Open DeskDash on each Mac using the same iCloud account. This app checks iCloud automatically. You can also choose a shared folder."))
                            .font(.dash(wide ? 15 : 17, .medium)).foregroundStyle(Ink.muted)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    VStack(spacing: 16) {
                        Button { model.pickingFolder = true } label: {
                            Label(Words.t("Choose the deskdash folder"), systemImage: "folder.badge.plus")
                                .font(.dash(wide ? 17 : 19)).frame(maxWidth: .infinity).padding(.vertical, 14)
                        }
                        .buttonStyle(.borderedProminent).tint(Ink.mint).foregroundStyle(.black)
                        Text(Words.t("Only choose a folder you trust. Shared settings are also written there."))
                            .font(.dash(14, .medium)).foregroundStyle(Tint.secondary)
                        Button { model.lookFirst() } label: {
                            Text(Words.t("Look first, with sample Macs")).font(.dash(17)).frame(maxWidth: .infinity).padding(.vertical, 10)
                        }
                        .buttonStyle(.bordered).tint(Ink.muted)
                        if let problem = model.problem {
                            Text(problem).font(.dash(15, .semibold)).foregroundStyle(Tint.down)
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                .padding(24)
                .frame(maxWidth: wide ? 860 : 560, minHeight: bounds.size.height)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }
}

/// The second display: one page at a time, full screen, turning by itself. The
/// gear opens settings.
struct DisplayView: View {
    @ObservedObject var model: PhoneModel

    var body: some View {
        GeometryReader { g in
            if let target = model.inspected {
                switch target {
                case .mac(let id):
                    DeviceReport(mac: model.snapshot?.shown(at: model.now).first { $0.id == id },
                                 now: model.now, back: model.back)
                default:
                    VStack(alignment: .leading, spacing: 12) {
                        Button(action: model.back) { Label(Words.t("Return"), systemImage: "chevron.left").font(.headline).frame(minHeight: 44) }
                        if let snapshot = model.snapshot {
                            if target == .agents {
                                Text(Words.t("Agents")).font(.dash(26, .heavy))
                                if snapshot.work(at: model.now).isEmpty {
                                    Text(Words.t("No session details available")).foregroundStyle(Ink.muted)
                                    PortraitMacs(snapshot: snapshot, now: model.now, open: model.inspect)
                                } else { PortraitWork(snapshot: snapshot, now: model.now) }
                            } else {
                                Text(Words.t("Your Macs")).font(.dash(26, .heavy))
                                PortraitMacs(snapshot: snapshot, now: model.now, open: model.inspect)
                            }
                        } else { ProgressView() }
                    }.padding().frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                }
            } else if let review = model.review {
                ReminderReview(model: model, routes: review)
            } else if g.size.width > g.size.height && g.size.height < 540 {
                StandByView(model: model)
            } else {
                upright(g)
            }
        }
    }

    /// Upright: the time on a line, the page under it.
    private func upright(_ g: GeometryProxy) -> some View {
        Group {
            let pages = model.pages
            let page = pages.isEmpty ? DisplayPage.overview : pages[min(model.page, pages.count - 1)]
            VStack(spacing: 10) {
                PortraitHeading(model: model, page: page, narrow: g.size.width < 410)
                    // Leave space for the scrolling content even on short screens.
                    .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
                Group {
                    if let snapshot = model.snapshot {
                        switch page {
                        case .board: PhoneBoardPage(model: model, snapshot: snapshot, wide: g.size.width > g.size.height)
                        case .overview:
                            let showWork = pages.contains(.agents) && g.size.width >= 720
                            if showWork && g.size.width >= 960 && g.size.width > g.size.height {
                                HStack(alignment: .top, spacing: 22) {
                                    PortraitMacs(snapshot: snapshot, now: model.now, open: model.inspect)
                                    PortraitWork(snapshot: snapshot, now: model.now)
                                }
                            } else {
                                PortraitMacs(snapshot: snapshot, now: model.now, open: model.inspect, includeWork: showWork)
                            }
                        case .agents: PortraitWork(snapshot: snapshot, now: model.now)
                        case .limits: PortraitLimits(snapshot: snapshot, now: model.now)
                        case .tokens:
                            ScrollView {
                                TokensPage(snapshot: snapshot, now: model.now).padding(18).plate(Ink.mint)
                            }
                            .scrollBounceBehavior(.basedOnSize)
                        case .mac(let id):
                            if let mac = snapshot.shown(at: model.now).first(where: { $0.id == id }) {
                                MacPage(mac: mac, now: model.now)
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
                .id(page)
                .contentShape(Rectangle())
                .simultaneousGesture(DragGesture(minimumDistance: 8).onChanged { _ in model.deferTurn() })

                if pages.count > 1 {
                    PortraitPager(model: model, count: pages.count)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background {
                LinearGradient(colors: [Color(red: 0.07, green: 0.12, blue: 0.18),
                                        Color(red: 0.025, green: 0.04, blue: 0.066), .black],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                    .ignoresSafeArea()
            }
        }
    }
}

// MARK: pages

extension PhoneSnapshot {
    func activityNotice(at now: Date) -> String? {
        switch ReportSummary(shown(at: now), at: now).activityCoverage {
        case .unavailable: return Words.t("Activity unavailable")
        case .partial: return Words.t("Partial activity")
        case .complete: return nil
        }
    }
}

struct AgentsPage: View {
    let snapshot: PhoneSnapshot
    let now: Date
    let short: Bool

    var body: some View {
        let sessions = snapshot.work(at: now)
        let notice = snapshot.activityNotice(at: now)
        let rows = (short ? 3 : 4) - (notice == nil ? 0 : 1)
        VStack(spacing: 0) {
            if let notice {
                Text(notice).font(.dash(14, .semibold)).foregroundStyle(Tint.secondary)
            }
            ForEach(Array(sessions.prefix(rows).enumerated()), id: \.offset) { i, item in
                if i > 0 { Rectangle().fill(Tint.faint).frame(height: 1) }
                HStack(spacing: 14) {
                    Circle().fill(Ink.tone(item.state)).frame(width: 9, height: 9)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.detail?.name ?? item.mac).font(.dash(short ? 18 : 21, .heavy)).foregroundStyle(Tint.text)
                            .lineLimit(2).minimumScaleFactor(0.83)
                        Text(item.subtitle(now: now)).font(.dash(short ? 13 : 15, .medium))
                            .foregroundStyle(Tint.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    VStack(alignment: .trailing, spacing: 2) {
                        Text(Say.state(item.state)).font(.dash(short ? 16 : 18, .heavy))
                            .foregroundStyle(Ink.tone(item.state))
                        Text(item.trailing(now: now)).font(.dash(13, .medium)).foregroundStyle(Tint.secondary)
                    }
                }
                .padding(.vertical, 3)
                .frame(maxHeight: .infinity)
            }
            if sessions.count > rows {
                Text(Words.t("+%d more", ReportedWork.total(Array(sessions.dropFirst(rows))))).font(.dash(14, .semibold)).foregroundStyle(Tint.secondary)
            }
        }
    }
}

struct LimitsPage: View {
    let snapshot: PhoneSnapshot
    let now: Date
    let short: Bool

    var body: some View {
        // A group of someone's own meters leads with its first one (what it is doing now); its other rows are the
        // portrait page's (MeterGroupCard).
        let split = MeterGroup.split(snapshot.meters(at: now))
        let meters = split.groups.map { $0.meters[0] }
            + split.rest.sorted { $0.reading(at: now).tightness < $1.reading(at: now).tightness }
        let rows = short ? 3 : 4
        VStack(spacing: short ? 12 : 16) {
            ForEach(Array(meters.prefix(rows).enumerated()), id: \.offset) { _, m in
                MeterBar(meter: m, now: now, size: short ? 16 : 18)
            }
            if meters.count > rows {
                Text(Words.t("+%d more", meters.count - rows)).font(.dash(14, .semibold)).foregroundStyle(Ink.muted)
            }
        }
        .frame(maxHeight: .infinity, alignment: .center)
    }
}

/// One Mac, large: CPU and memory with their last 10 minutes, temperature, battery, disk, sessions.
struct MacPage: View {
    let mac: RemoteStatus
    let now: Date
    var body: some View {
        if let system = mac.system {
            ScrollView {
                VStack(spacing: 14) {
                    gauge(Words.t("CPU"), system.cpu, history: system.cpuHistory, tone: ReportSignal.load(system.cpu).tint)
                    gauge(Words.t("Memory"), system.reportedMemory, history: system.memoryHistory, tone: system.memorySignal.tint,
                          caption: "\(Say.bytes(system.memoryUsed)) / \(Say.bytes(system.memoryTotal))")
                    facts(system)
                }
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private func gauge(_ title: String, _ share: Double?, history: [Double?], tone: Color, caption: String? = nil) -> some View {
        let color = tone
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).font(.dash(18))
                Spacer()
                if let caption { Text(caption).font(.dash(14, .medium)).foregroundStyle(Ink.muted) }
            }
            Text(share.map(Say.percent) ?? "—").font(.dash(42, .heavy)).foregroundStyle(color)
            if history.compactMap({ $0 }).count > 1 {
                PortraitTrend(values: history, color: color).frame(height: 56)
            }
        }
        .foregroundStyle(Tint.text).padding(18).plate(tone)
    }

    private func facts(_ system: WidgetFeed.System) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if let t = system.temperature {
                fact("thermometer.medium", "\(Int(t.rounded()))°C", t >= 90 ? Tint.down : t >= 70 ? Tint.waiting : Tint.text)
            }
            if let b = mac.battery {
                fact(b.onPower ? "battery.100.bolt" : "battery.50", Say.percent(b.level),
                     b.level < 0.2 && !b.onPower ? Tint.down : Tint.text)
            }
            if let disk = system.volumes.first(where: \.isInternal) {
                let used = disk.total > 0 ? 1 - disk.free / disk.total : 0
                fact("internaldrive", Words.t("%@ free", Say.bytes(disk.free)), Tint.load(used))
            }
            if let a = mac.reportedActivity {
                fact("gearshape.2.fill", Words.t("%d working", a.working), a.working > 0 ? Tint.working : Tint.secondary)
                if a.waiting > 0 { fact("hand.raised.fill", Words.t("%d waiting", a.waiting), Tint.waiting) }
            }
            if let tokens = mac.currentTokens(at: now), tokens.today > 0 {
                fact("number", Words.t("%@ tokens today", Say.tokens(tokens.today)), Tint.text)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(18).plate(Ink.sky)
    }

    private func fact(_ symbol: String, _ text: String, _ color: Color) -> some View {
        Label(text, systemImage: symbol).font(.dash(17, .bold)).foregroundStyle(color).lineLimit(1)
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
                    NavigationLink(Words.t("My board")) { PhoneBoardEditor(model: model) }
                    NavigationLink(Words.t("Pages")) { PagesSettings(model: model) }
                    NavigationLink(Words.t("Macs")) { MacsSettings(model: model) }
                    Picker(Words.t("Language"), selection: model.binding(\.language)) {
                        Text(PhoneShared.reader == .pad ? Words.t("Use iPad language") : Words.t("The iPhone's")).tag("")
                        ForEach(Words.available, id: \.self) { Text(Words.name(of: $0)).tag($0) }
                    }
                } header: {
                    Text(Words.t("What it shows"))
                }
                Section {
                    Text(Words.t("Long-press the Home Screen or Lock Screen, tap Edit, then add the DeskDash widgets. On a charger, turned on its side, StandBy shows them large."))
                } header: {
                    Text(Words.t("Widgets"))
                }
            }
            .navigationTitle(Words.t("Settings"))
            .toolbar { Button(Words.t("Done")) { model.showSettings = false } }
        }
        .fontDesign(.rounded)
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
                    model.sourceChanged()
                }
            }
            if PhoneShared.demo {
                Button(Words.t("Stop showing sample Macs")) { model.stopDemo() }
            }
        } header: {
            Text(Words.t("Where the Macs write"))
        } footer: {
            if PhoneShared.usesCloud {
                Text(PhoneShared.reader == .pad ? Words.t("Macs using the same iCloud account can send reports here automatically.") : Words.t("Nothing to set: the Macs signed in to the same iCloud account find this iPhone's folder and write into it."))
            } else {
                Text(Words.t("Only choose a folder you trust. Shared settings are also written there."))
            }
        }
    }

    /// When the folder was last read and what each Mac's file said, as the investigation of a slow start needed.
    private var status: some View {
        Section {
            if let s = model.snapshot {
                if let problem = model.problem { Text(problem).foregroundStyle(Tint.down) }
                LabeledContent(Words.t("Last read"), value: Self.ago(s.written, now: model.now))
                ForEach(s.macs.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }, id: \.id) { mac in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(mac.name).lineLimit(1).minimumScaleFactor(0.7)
                        Text(s.offline(mac, at: model.now) ? "\(Say.stale(mac, at: model.now)) · \(Self.ago(mac.written, now: model.now))"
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
            Toggle(Words.t("Waiting alerts"), isOn: model.binding(\.waitingAlerts))
            Toggle(Words.t("Plan limit alerts"), isOn: model.binding(\.planAlerts))
            Toggle(Words.t("Alert sounds outside night hours"), isOn: model.binding(\.sound))
            Toggle(Words.t("Dim at night"), isOn: Binding(get: { !model.settings.night.isEmpty },
                                                          set: { on in model.change { $0.night = on ? "22:00-07:00" : "" } }))
            if let (from, to) = PhoneSettings.window(model.settings.night) {
                DatePicker(Words.t("From"), selection: nightEnd(from, start: true), displayedComponents: .hourAndMinute)
                DatePicker(Words.t("Until"), selection: nightEnd(to, start: false), displayedComponents: .hourAndMinute)
            }
        } header: {
            Text(Words.t("Display"))
        } footer: {
            Text(PhoneShared.reader == .pad ? Words.t("Turn the page by tapping either side. At night the screen dims and turns red.") : Words.t("For an iPhone standing on the desk, on its charger. A tap on the left or right turns the page. At night the screen turns dim and red, as StandBy does."))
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
                Text(Words.t("Drag to change the order. A page with nothing to show is skipped. The same settings are in DeskDash on your Macs: Other Macs › iPhone."))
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
                Text(Words.t("Hiding a Mac also hides it on other devices using these shared settings. The Mac keeps reporting."))
            }
        }
        .navigationTitle(Words.t("Macs"))
    }
}

// MARK: on its side

/// On its side, as StandBy: a large clock on the left, and on the right one card at a time, turning by itself: every Mac
/// in a list, the sessions, the plan limits, then each Mac with its rings. Both orientations use the same page controls.
struct StandByView: View {
    @ObservedObject var model: PhoneModel

    var body: some View {
        GeometryReader { g in
            let gap: CGFloat = 12
            let board = model.pages.indices.contains(model.page) && model.pages[model.page] == .board
            HStack(spacing: gap) {
                clock(height: g.size.height, board: board)
                    .frame(width: (g.size.width - gap) * (board ? 0.31 : 0.44))
                    .contentShape(Rectangle())

                card(short: g.size.height < 355)
                    .contentShape(Rectangle())

            }
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 6)
    }

    private func clock(height: CGFloat, board: Bool) -> some View {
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
                    Image(systemName: "gearshape").font(.system(size: 19)).foregroundStyle(Ink.muted)
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .accessibilityLabel(Words.t("Settings"))
            }
            Spacer(minLength: 0)
            Text(model.now, format: .dateTime.hour(.defaultDigits(amPM: .omitted)).minute())
                .font(.dash(height * 0.42, .heavy)).monospacedDigit()
                .foregroundStyle(Tint.text).lineLimit(1).minimumScaleFactor(0.4)
            Text(model.now, format: .dateTime.weekday(.wide).month().day())
                .font(.dash(22, .bold)).foregroundStyle(Tint.secondary).lineLimit(1).minimumScaleFactor(0.6)
                .environment(\.locale, Words.locale)
            Spacer(minLength: 0)
            if s != nil {
                if waiting > 0 {
                    Button { model.inspect(.agents) } label: {
                        Label(board ? Words.t("All Macs · %d waiting", waiting) : Words.t("%d waiting", waiting), systemImage: "hand.raised.fill")
                            .font(.dash(board ? 18 : 26, .heavy)).foregroundStyle(Tint.waiting)
                            .lineLimit(1).minimumScaleFactor(0.7)
                    }.buttonStyle(.plain)
                } else {
                    Label(Words.t("%d recent reports", online), systemImage: "desktopcomputer")
                        .font(.dash(22, .bold)).foregroundStyle(online > 0 ? Tint.up : Tint.secondary)
                }
            }
        }
        .lineLimit(1)
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    private func card(short: Bool) -> some View {
        let pages = model.pages
        let page = pages.isEmpty ? DisplayPage.overview : pages[min(model.page, pages.count - 1)]
        return VStack(spacing: 8) {
            Group {
                if let snapshot = model.snapshot {
                    switch page {
                    case .board: PhoneBoardPage(model: model, snapshot: snapshot, wide: true)
                    case .overview: MacList(open: model.inspect, snapshot: snapshot, now: model.now)
                    case .agents: AgentsPage(snapshot: snapshot, now: model.now, short: short)
                    case .limits: LimitsPage(snapshot: snapshot, now: model.now, short: short)
                    case .tokens:
                        VStack(alignment: .leading, spacing: 10) {
                            Text(Words.t("Tokens")).font(.dash(20)).foregroundStyle(Ink.mint)
                            TokensPage(snapshot: snapshot, now: model.now, compact: true)
                        }
                    case .mac(let id):
                        if let mac = snapshot.shown(at: model.now).first(where: { $0.id == id }) {
                            MacCard(mac: mac, now: model.now, big: true, history: !short).padding(-14)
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
            if pages.count > 1 { PortraitPager(model: model, count: pages.count) }
        }
        .padding(page == .board ? 10 : 18)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RoundedRectangle(cornerRadius: 28).fill(Tint.panel))
    }
}

/// Every Mac on a line, for the card on its side: name, then CPU and memory, or offline and since when.
struct MacList: View {
    let open: (DisplayPage) -> Void
    let snapshot: PhoneSnapshot
    let now: Date

    var body: some View {
        let all = snapshot.shown(at: now)
        let macs = Array(all.prefix(5))
        if macs.isEmpty {
            NoMacs(snapshot: snapshot)
        } else {
            VStack(spacing: 4) {
                list(macs)
                let extra = all.count - macs.count
                if extra > 0 {
                    Text(Words.t("+%d more", extra)).font(.dash(14, .semibold)).foregroundStyle(Ink.muted)
                }
            }
        }
    }

    private func list(_ macs: [RemoteStatus]) -> some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Text(Words.t("CPU")).frame(width: 62, alignment: .trailing)
                Text(Words.t("Memory")).frame(width: 62, alignment: .trailing)
            }
            .font(.dash(13, .semibold)).foregroundStyle(Tint.secondary)
            ForEach(Array(macs.enumerated()), id: \.offset) { i, mac in
                if i > 0 { Rectangle().fill(Tint.faint).frame(height: 1) }
                Button { open(.mac(mac.id)) } label: {
                    row(mac).frame(maxHeight: .infinity).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
        }
    }

    private func row(_ mac: RemoteStatus) -> some View {
        let offline = snapshot.offline(mac, at: now)
        return HStack(spacing: 5) {
            ReportMark(mac, at: now).icon(17)
                .foregroundStyle(offline ? Tint.idle : Tint.up)
            VStack(alignment: .leading, spacing: 1) {
                Text(mac.name).font(.dash(18, .heavy)).foregroundStyle(offline ? Tint.secondary : Tint.text)
                    .lineLimit(1).minimumScaleFactor(0.7)
                if !offline {
                    Text(SettingsView.ago(mac.written, now: now)).font(.dash(11)).foregroundStyle(Ink.muted)
                }
            }
            if let w = mac.reportedActivity?.waiting, w > 0, !offline { WaitingBadge(count: w) }
            Spacer(minLength: 6)
            if offline {
                Text("\(Say.stale(mac, at: now)) · \(Say.ago(mac.written, now: now))").font(.dash(15, .medium))
                    .foregroundStyle(Tint.secondary).lineLimit(1).fixedSize()
            } else if let system = mac.system {
                figure(system.cpu, ReportSignal.load(system.cpu).tint)
                figure(system.reportedMemory, system.memorySignal.tint)
            }
        }
    }

    private func figure(_ share: Double?, _ color: Color) -> some View {
        Text(share.map(Say.percent) ?? "—").font(.dash(25, .heavy)).foregroundStyle(color)
            .lineLimit(1).minimumScaleFactor(0.75).frame(width: 62, alignment: .trailing)
    }
}

/// Why no Mac shows: the files still coming down from iCloud, a file that could not be read, an empty folder, or a
/// folder with no Mac's file in it.
struct NoMacs: View {
    let snapshot: PhoneSnapshot

    var body: some View {
        VStack(spacing: 10) {
            if snapshot.allHidden {
                Text(Words.t("All Macs hidden")).font(.dash(20, .bold)).foregroundStyle(Tint.text)
                Text(Words.t("Choose which Macs to show in Settings › Macs."))
                    .font(.dash(15, .medium)).foregroundStyle(Tint.secondary)
            } else if let downloading = snapshot.downloading, !downloading.isEmpty {
                ProgressView().tint(Tint.secondary).scaleEffect(1.4).padding(.bottom, 6)
                Text(Words.t("Bringing %d files down from iCloud…", downloading.count)).font(.dash(20)).foregroundStyle(Tint.text)
            } else if !snapshot.macs.isEmpty {
                Text(Words.t("No recent report")).font(.dash(20, .bold)).foregroundStyle(Tint.text)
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
                    Text(Words.t("On each Mac: DeskDash › Other Macs › Use iCloud Drive."))
                }
                .font(.dash(15, .medium)).foregroundStyle(Tint.secondary)
            }
        }
        .multilineTextAlignment(.center)
        .padding(.horizontal, 12)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A successful folder scan may still return hours-old files. Only a Mac can advance its report time.
struct Freshness: View {
    @ObservedObject var model: PhoneModel
    let size: CGFloat
    var enlarged = false

    var body: some View {
        if let s = model.snapshot, s.demo != true {
            let macs = s.shown(at: model.now)
            let stale = !macs.contains { !$0.offline(at: model.now) }
            let delayed = model.now.timeIntervalSince(s.written) > 90
            Group {
                if model.problem != nil || s.problems?.isEmpty == false {
                    Label(Words.t("Read failed"), systemImage: "exclamationmark.icloud")
                } else if s.downloading?.isEmpty == false {
                    Label(Words.t("Syncing"), systemImage: "icloud.and.arrow.down")
                } else if s.allHidden {
                    Text(Words.t("All Macs hidden"))
                } else if let latest = macs.map(\.written).max() {
                    Label(Words.t("Last report %@", SettingsView.ago(latest, now: model.now)),
                          systemImage: stale || delayed ? "icloud.slash" : "icloud")
                } else {
                    Label(Words.t("No reports"), systemImage: "icloud.slash")
                }
            }
            .foregroundStyle(model.problem != nil || s.problems?.isEmpty == false ? Tint.down : (stale || delayed) && !s.allHidden ? Tint.waiting : Tint.secondary)
            .font(enlarged ? .system(.footnote, design: .rounded, weight: .semibold) : .dash(size, .semibold))
            .lineLimit(enlarged ? 2 : 1).minimumScaleFactor(0.72)
        }
    }
}

/// The tokens every Mac counted: today's, large, split by agent, and each Mac's; the last 7 days beside.
struct TokensPage: View {
    let snapshot: PhoneSnapshot
    let now: Date
    /// The card on its side: today and the agents, no Macs.
    var compact = false

    var body: some View {
        let t = snapshot.tokens(at: now)
        let agents = t.agents(week: t.today == 0)
        let rows = compact ? (t.today == 0 ? 2 : 3) : agents.count
        VStack(alignment: .leading, spacing: compact ? 9 : 18) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(Words.t("Today")).font(.dash(16, .semibold)).foregroundStyle(Tint.secondary)
                    Text(t.today > 0 ? Say.tokens(t.today) : "—").font(.dash(compact ? 48 : 52, .heavy)).foregroundStyle(Tint.text)
                        .lineLimit(1).minimumScaleFactor(0.5)
                }
                Spacer(minLength: 12)
                VStack(alignment: .trailing, spacing: 0) {
                    Text(Words.t("7 days")).font(.dash(16, .semibold)).foregroundStyle(Tint.secondary)
                    Text(Say.tokens(t.week)).font(.dash(compact ? 30 : 36, .heavy)).foregroundStyle(Tint.secondary)
                        .lineLimit(1).minimumScaleFactor(0.5)
                }
            }

            if t.excluded > 0 || t.legacy > 0 {
                Text(t.legacy == 0 ? Words.t("%d Macs excluded from totals", t.excluded)
                     : Words.t("%d excluded · %d unverified periods", t.excluded, t.legacy))
                    .font(.dash(13, .semibold)).foregroundStyle(Tint.waiting)
                    .lineLimit(1).minimumScaleFactor(0.75)
            }
            let total = max(1, t.today == 0 ? t.week : t.today)
            GeometryReader { g in
                HStack(spacing: 3) {
                    ForEach(agents, id: \.agent) { a in
                        Rectangle().fill(Self.tint(a.agent))
                            .frame(width: max(0, g.size.width - CGFloat(agents.count - 1) * 3) * CGFloat(a.tokens) / CGFloat(total))
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 6))
            }
            .frame(height: compact ? 14 : 22)
            VStack(spacing: compact ? 6 : 14) {
                ForEach(agents.prefix(rows), id: \.agent) { a in
                    HStack(spacing: 10) {
                        Circle().fill(Self.tint(a.agent)).frame(width: 14, height: 14)
                        Text(Self.name(a.agent)).font(.dash(compact ? 17 : 19, .heavy)).foregroundStyle(Tint.text)
                        Spacer(minLength: 8)
                        Text(Say.tokens(a.tokens)).font(.dash(compact ? 19 : 21, .heavy)).foregroundStyle(Tint.text)
                        Text(Say.percent(Double(a.tokens) / Double(total))).font(.dash(15, .semibold))
                            .foregroundStyle(Tint.secondary).frame(width: 50, alignment: .trailing)
                    }
                    .lineLimit(1)
                }
            }
            if agents.count > rows {
                Text(Words.t("+%d more", agents.count - rows)).font(.dash(14, .semibold)).foregroundStyle(Ink.muted)
            }
            if t.today == 0 {
                Text(Words.t("No usage recorded today. Showing 7 days by tool.")).font(.dash(14, .medium))
                    .foregroundStyle(Tint.secondary)
            }
            if !compact, t.macs.count > 1 {
                Text(t.today > 0 ? Words.t("Today, by Mac") : Words.t("7 days, by Mac")).font(.dash(16, .semibold))
                    .foregroundStyle(Tint.secondary)
                let most = max(1, t.macs.map { t.today > 0 ? $0.today : $0.week }.max() ?? 1)
                VStack(spacing: 10) {
                    ForEach(Array(t.macs.filter { (t.today > 0 ? $0.today : $0.week) > 0 }.enumerated()),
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

        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    static func tint(_ agent: String) -> Color {
        switch agent {
        case "": Ink.muted
        case "claude": Color(red: 0.85, green: 0.47, blue: 0.34)
        case "codex": Color(red: 0.36, green: 0.78, blue: 0.70)
        case "gemini": Color(red: 0.30, green: 0.55, blue: 1.0)
        default: Color(red: 0.70, green: 0.52, blue: 1.0)
        }
    }

    static func name(_ agent: String) -> String {
        switch agent {
        case "": Words.t("Unclassified")
        case "claude": "Claude"
        case "codex": "Codex"
        case "gemini": "Gemini"
        case "muse": "Muse"
        default: agent.capitalized
        }
    }
}
