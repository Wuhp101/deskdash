import SwiftUI

struct WatchOverview: View {
    let snapshot: WatchSnapshot

    var body: some View {
        TimelineView(.everyMinute) { context in
            let counts = snapshot.counts(at: context.date)
            ScrollView {
                VStack(alignment: .leading, spacing: 6) {
                    if counts.total == 0 { Text(Words.t("No visible reports")) }
                    if counts.recent > 0 { row(Words.t("Recent report"), counts.recent, .mint) }
                    if counts.delayed > 0 { row(Words.t("Delayed"), counts.delayed, .orange) }
                    if counts.old > 0 { row(Words.t("No recent report"), counts.old, .secondary) }
                    if counts.skew > 0 { row(Words.t("Clock mismatch"), counts.skew, .yellow) }
                }
                .fontDesign(.rounded)
                .padding(.horizontal, 4)
            }
        }
    }

    private func row(_ title: String, _ count: Int, _ tint: Color) -> some View {
        HStack {
            Text(title).font(.headline).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 2)
            Text(count, format: .number).font(.title3.bold()).foregroundStyle(tint).monospacedDigit()
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(tint.opacity(0.13), in: RoundedRectangle(cornerRadius: 12))
        .accessibilityElement(children: .combine)
    }
}

#if WATCH_DEMO && targetEnvironment(simulator)
@main
struct WatchExample: App {
    private let sample: WatchSnapshot = {
        let now = Date()
        let visible = [10.0, 360, 3600].enumerated().map { index, age in
            RemoteStatus(id: String(index), name: "", written: now - age)
        }
        return WatchSnapshot(visible: visible, at: now)
    }()

    var body: some Scene {
        WindowGroup {
            NavigationStack {
                WatchOverview(snapshot: sample).navigationTitle(Words.t("Sample Macs"))
            }
        }
    }
}
#endif
