import AppIntents
import Foundation

// Turning the rotating widget's pages by hand, as a click on the dock screen does: its left half goes back a page,
// its right half on. (Widgets never get the keyboard, so the arrow keys cannot.) The page then holds for a minute,
// and the rotation carries on from it.

/// Where the rotation stands: the page it showed at the last turn, and when. Kept in the extension's own defaults,
/// which both the timeline and the intent below run beside.
enum Turn {
    private static let defaults = UserDefaults.standard
    private static let indexKey = "turn.index"
    private static let atKey = "turn.at"

    /// The moment the rotation's minutes count from: the last turn, or 1970 before any.
    static var origin: TimeInterval { defaults.double(forKey: atKey) }

    /// The page shown at `date`, out of `count`, each page `every` seconds.
    static func index(at date: Date, count: Int, every seconds: TimeInterval = 60) -> Int {
        guard count > 0 else { return 0 }
        let base = defaults.integer(forKey: indexKey)
        let steps = Int(max(0, date.timeIntervalSince1970 - origin) / seconds)
        return ((base + steps) % count + count) % count
    }

    /// The page boundaries from `date` on, counted from the last turn, for the timeline's entries.
    static func boundaries(after date: Date, count: Int, every seconds: TimeInterval) -> [Date] {
        let since = date.timeIntervalSince1970 - origin
        let first = (since / seconds).rounded(.down) + 1
        return (0..<count).map { Date(timeIntervalSince1970: origin + (first + Double($0)) * seconds) }
    }

    /// A turn by hand: the clicked widget's page `target` from now on, and the rotation carries on from it.
    static func show(_ target: Int) {
        defaults.set(target, forKey: indexKey)
        defaults.set(Date().timeIntervalSince1970, forKey: atKey)
    }
}

struct TurnPage: AppIntent {
    static let title: LocalizedStringResource = "Turn the deskdash page"
    static let isDiscoverable = false

    @Parameter(title: "Page")
    var target: Int

    init() {}

    init(target: Int) {
        self.target = target
    }

    func perform() async throws -> some IntentResult {
        Turn.show(target)
        return .result()
    }
}
