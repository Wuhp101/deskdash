// Draws the widget's sizes to PNGs without installing it, as deskdash's own `snapshot` does for its pages:
//     swiftc -D SNAPSHOT -parse-as-library Widget/Extension/*.swift Widget/snapshot.swift -o /tmp/widget-snapshot
//     /tmp/widget-snapshot OUTDIR        (sample numbers; add --real to read this Mac's limits file)
import AppKit
import SwiftUI
import WidgetKit

@main
enum Snapshot {
    @MainActor static func main() {
        let args = CommandLine.arguments.dropFirst()
        let out = URL(fileURLWithPath: args.first { !$0.hasPrefix("--") } ?? ".")
        let now = Date()
        let real = args.contains("--real")
        let cases: [(String, PlanLimits?)] = [
            ("demo", .demo(now)),
            ("low", PlanLimits(plan: "pro", session: UsageWindow(used: 93, resetsAt: now + 2000, length: 5 * 3600),
                               week: UsageWindow(used: 81, resetsAt: now + 2 * 86400, length: 7 * 86400), updated: now - 3 * 3600)),
            ("week-only", PlanLimits(plan: "max", session: nil,
                                     week: UsageWindow(used: 37, resetsAt: now + 9.5 * 3600, length: 7 * 86400), updated: now - 60)),
            ("empty", nil),
        ] + (real ? [("real", LimitsFile.read())] : [])
        for (name, limits) in cases {
            for (family, size) in [(WidgetFamily.systemSmall, CGSize(width: 170, height: 170)),
                                   (.systemMedium, CGSize(width: 364, height: 170))] {
                let view = LimitsContent(entry: LimitsEntry(date: now, limits: limits), family: family)
                    .padding(16)
                    .frame(width: size.width, height: size.height)
                    .background(Color.black)
                    .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .padding(10)
                    .background(Color(white: 0.45))
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
                      let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { continue }
                let file = out.appendingPathComponent("widget-\(name)-\(family == .systemSmall ? "small" : "medium").png")
                try? png.write(to: file)
                print(file.path)
            }
        }
    }
}
