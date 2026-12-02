import SwiftUI
import WidgetKit

// What a widget says when it has nothing to draw, told apart three ways:
// - no feed at all: the feeder is not running (`NoFeed`), and a click opens the welcome's feeder step;
// - a feed, but nothing for this page yet (`Quiet` and the limits page's "No limits yet"): a line saying what to do,
//   and, where something in deskdash Widgets.app fixes it, a click opens that tab (deskdash-widgets://settings/<tab>);
// - an old feed (`FeedEntry.stale`): the numbers stay, with `StaleNote`'s age in amber, and a click opens the feeder step.
// A whole widget is the link (`widgetURL`): a small widget takes no `Link`, and a click anywhere is easier to hit.

/// The line under an empty page's message: what to do about it.
struct EmptyHint: View {
    let text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.dash(11, .medium))
            .foregroundStyle(Palette.secondary)
            .lineLimit(3)
            .fixedSize(horizontal: false, vertical: true)
    }
}

extension AppRoute {
    /// The welcome's step about the feeder: where a widget with no feed, or an old one, sends a click.
    static let feeder = AppRoute.welcome(step: "feeder")
}
