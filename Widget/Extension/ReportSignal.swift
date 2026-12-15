import SwiftUI

extension ReportSignal {
    var tint: Color {
        switch self {
        case .unknown: .secondary
        case .normal: Color(red: 0.32, green: 0.89, blue: 0.75)
        case .elevated: Color(red: 1, green: 0.76, blue: 0.38)
        case .high: Color(red: 1, green: 0.36, blue: 0.32)
        }
    }
}

/// One contour and three distinct traces. The negative space remains legible in a tinted widget.
enum ReportMark {
    case recent, delayed, missing

    init(_ mac: RemoteStatus, at now: Date) {
        self = mac.offline(at: now) ? (mac.reportDelayed(at: now) ? .delayed : .missing) : .recent
    }

    var title: String {
        switch self {
        case .recent: Words.t("Recent report")
        case .delayed: Words.t("Delayed")
        case .missing: Words.t("No update")
        }
    }

    func status(age: String) -> String {
        switch self {
        case .recent: title + " · " + age
        case .delayed: Words.t("Delayed · %@", age)
        case .missing: Words.t("Last report %@", age)
        }
    }

    func icon(_ size: CGFloat) -> some View {
        ReportTrace(state: self)
            .stroke(style: StrokeStyle(lineWidth: max(1.3, size * 0.095), lineCap: .round, lineJoin: .round))
            .frame(width: size, height: size)
            .accessibilityLabel(title)
    }
}

private struct ReportTrace: Shape {
    let state: ReportMark

    func path(in rect: CGRect) -> Path {
        var path = Path()
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + x * rect.width / 24, y: rect.minY + y * rect.height / 24)
        }
        path.move(to: point(2, 8))
        path.addQuadCurve(to: point(8, 2), control: point(2, 2))
        path.addLine(to: point(16, 2))
        path.addQuadCurve(to: point(22, 8), control: point(22, 2))
        path.move(to: point(22, 16))
        path.addQuadCurve(to: point(16, 22), control: point(22, 22))
        path.addLine(to: point(8, 22))
        path.addQuadCurve(to: point(2, 16), control: point(2, 22))
        switch state {
        case .recent:
            path.move(to: point(2, 12))
            for p in [point(7, 12), point(10, 7), point(14, 17), point(17, 12), point(22, 12)] {
                path.addLine(to: p)
            }
        case .delayed:
            path.move(to: point(12, 7))
            path.addLine(to: point(12, 12))
            path.addLine(to: point(16, 15))
        case .missing:
            path.move(to: point(6, 12))
            path.addLine(to: point(18, 12))
        }
        return path
    }
}
