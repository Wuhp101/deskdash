import AppIntents
import Foundation

// Manual turns and pauses affect rotation only. Continue refreshing the data.
/// Where the rotation stands: the page it showed at the last turn, and when. Kept in the extension's own defaults,
/// which both the timeline and the intent below run beside.
enum Turn {
    private static let defaults = UserDefaults.standard
    // Each rotating widget keeps its own place, by its size (`key`): one medium and one large turn and pause apart.
    private static func indexKey(_ key: String) -> String { "turn.\(key).index" }
    private static func atKey(_ key: String) -> String { "turn.\(key).at" }
    private static func pausedKey(_ key: String) -> String { "turn.\(key).paused" }

    static func held(_ key: String) -> Bool { defaults.bool(forKey: "turn.\(key).hold") }

    static func setHold(_ hold: Bool, key: String, page: Int) {
        show(key, page)
        defaults.set(hold, forKey: "turn.\(key).hold")
        defaults.set(hold, forKey: pausedKey(key))
    }

    /// The moment the rotation's minutes count from: the last turn, or 1970 before any.
    static func origin(_ key: String) -> TimeInterval { defaults.double(forKey: atKey(key)) }

    /// The page shown at `date`, out of `count`, each page `every` seconds.
    static func index(_ key: String, at date: Date, count: Int, every seconds: TimeInterval = 60) -> Int {
        guard count > 0 else { return 0 }
        let base = defaults.integer(forKey: indexKey(key))
        let steps = Int(max(0, date.timeIntervalSince1970 - origin(key)) / seconds)
        return ((base + steps) % count + count) % count
    }

    /// The page boundaries from `date` on, counted from the last turn, for the timeline's entries.
    static func boundaries(_ key: String, after date: Date, count: Int, every seconds: TimeInterval) -> [Date] {
        let origin = origin(key)
        let since = date.timeIntervalSince1970 - origin
        let first = (since / seconds).rounded(.down) + 1
        return (0..<count).map { Date(timeIntervalSince1970: origin + (first + Double($0)) * seconds) }
    }

    /// The page to show now, out of `count`, for a widget that turns every `seconds` or, with `auto` off, holds. Pausing
    /// holds the page showing at that moment, and turning on again carries on from the page held.
    static func current(_ key: String, count: Int, every seconds: TimeInterval, auto: Bool, at date: Date = Date()) -> Int {
        let paused = defaults.bool(forKey: pausedKey(key))
        if !auto, !paused {
            show(key, index(key, at: date, count: count, every: seconds))
            defaults.set(true, forKey: pausedKey(key))
        } else if auto, paused {
            show(key, index(key, at: date, count: count, every: .infinity))
            defaults.set(false, forKey: pausedKey(key))
        }
        return index(key, at: date, count: count, every: auto ? seconds : .infinity)
    }

    /// A turn by hand: the clicked widget's page `target` from now on, and the rotation carries on from it.
    static func show(_ key: String, _ target: Int) {
        defaults.set(target, forKey: indexKey(key))
        defaults.set(Date().timeIntervalSince1970, forKey: atKey(key))
    }
}

struct TurnPage: AppIntent {
    static let title: LocalizedStringResource = "Turn the DeskDash page"
    static let isDiscoverable = false

    @Parameter(title: "Page")
    var target: Int

    @Parameter(title: "Widget")
    var widget: String

    init() {}

    init(target: Int, widget: String) {
        self.target = target
        self.widget = widget
    }

    func perform() async throws -> some IntentResult {
        Turn.show(widget, target)
        return .result()
    }
}

struct HoldPage: AppIntent {
    static let title: LocalizedStringResource = "Pause rotation"
    static let isDiscoverable = false
    @Parameter(title: "Widget") var widget: String
    @Parameter(title: "Page") var page: Int
    @Parameter(title: "Pause rotation") var hold: Bool

    init() {}
    init(widget: String, page: Int, hold: Bool) {
        self.widget = widget
        self.page = page
        self.hold = hold
    }
    func perform() async throws -> some IntentResult {
        Turn.setHold(hold, key: widget, page: page)
        return .result()
    }
}
