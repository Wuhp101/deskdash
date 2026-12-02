// Draws every widget page in every size to PNGs without installing anything, as deskdash's own `snapshot` does for
// its pages:
//     swiftc -D SNAPSHOT -parse-as-library Widget/Extension/*.swift Sources/deskdash/WidgetFeed.swift \
//         Sources/deskdash/Meter.swift Sources/deskdash/RemoteStatus.swift Widget/snapshot.swift -o /tmp/widget-snapshot
//     /tmp/widget-snapshot OUTDIR [--real] [--meters FILE] [--no-track] [--macs N] [--offline] [--english] [PAGE...]
// Sample numbers by default; --real reads this Mac's feed (~/.local/state/deskdash/widgets). --meters FILE puts the
// meters in FILE (a meter file as docs/meters.md describes, one object or an array) in place of the feed's, to see
// how the limits page lays out other sets; --no-track leaves out the track, for the clock page's glance at the agents
// and meters in its place; --macs N draws the Macs page with N of the sample Macs (0 to 4; 2 by default), and
// --offline as if none had been heard from for a while; --english draws the sample in English. Each page comes out as OUTDIR/widget-PAGE.png, its sizes side by side on
// grey as the desktop would show them.
import AppKit
import SwiftUI
import WidgetKit

@main
enum Snapshot {
    static let sizes: [(WidgetFamily, CGSize)] = [
        // The sizes this macOS gives desktop widgets (chronod logs them as it renders: "systemLarge::344.00/344.00").
        (.systemSmall, CGSize(width: 164, height: 164)), (.systemMedium, CGSize(width: 344, height: 164)),
        (.systemLarge, CGSize(width: 344, height: 344)), (.systemExtraLarge, CGSize(width: 704, height: 344)),
    ]
    static let pages = ["clock", "music", "photos", "agents", "limits", "tokens", "system", "markets", "macs"]

    @MainActor static func main() {
        var args = Array(CommandLine.arguments.dropFirst())
        var meters: MeterFile.Result?
        if let i = args.firstIndex(of: "--meters"), i + 1 < args.count {
            let file = URL(fileURLWithPath: args[i + 1])
            meters = (try? Data(contentsOf: file)).map { MeterFile.parse($0, name: file.deletingPathExtension().lastPathComponent, modified: Date()) }
            for problem in meters?.problems ?? ["could not read \(file.path)"] { print("meters: " + problem) }
            args.removeSubrange(i...(i + 1))
        }
        var macs: Int?
        if let i = args.firstIndex(of: "--macs"), i + 1 < args.count {
            macs = Int(args[i + 1])
            args.removeSubrange(i...(i + 1))
        }
        if args.contains("--english") { Words.chinese = false }  // the sample feed's words in English, whatever macOS's are
        let names = args.filter { !$0.hasPrefix("--") }
        let out = URL(fileURLWithPath: names.first ?? ".")
        let only = Set(names.dropFirst())
        let now = Date()
        var entry = args.contains("--real") ? FeedSource.entry(at: now)
            : FeedEntry(date: now, feed: .demo(now), cover: nil, photo: nil)
        if args.contains("--no-track"), var feed = entry.feed {  // the clock page's glance at agents and meters
            feed.track = nil
            entry = FeedEntry(date: now, feed: feed, cover: nil, photo: entry.photo)
        }
        if let macs, var feed = entry.feed {
            feed.remotes = Array(WidgetFeed.demoMacs(now).prefix(max(0, macs)))
            entry = FeedEntry(date: now, feed: feed, cover: entry.cover, photo: entry.photo)
        }
        if args.contains("--offline"), var feed = entry.feed {  // every Mac last heard from a while ago
            feed.remotes = feed.remotes?.enumerated().map { i, mac in
                var m = mac
                m.written = now - Double(7 + 30 * i) * 60
                return m
            }
            entry = FeedEntry(date: now, feed: feed, cover: entry.cover, photo: entry.photo)
        }
        if let meters, var feed = entry.feed {
            feed.meters = MeterList(meters.meters)
            entry = FeedEntry(date: now, feed: feed, cover: entry.cover, photo: entry.photo)
        }
        for page in pages where only.isEmpty || only.contains(page) {
            let sheet = HStack(alignment: .top, spacing: 16) {
                VStack(spacing: 16) {
                    tile(page, entry, sizes[0])
                    tile(page, entry, sizes[1])
                }
                tile(page, entry, sizes[2])
                tile(page, entry, sizes[3])
            }
            .padding(16)
            .background(Color(white: 0.45))
            let renderer = ImageRenderer(content: sheet)
            renderer.scale = 2
            guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
                  let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { continue }
            let file = out.appendingPathComponent("widget-\(page).png")
            try? png.write(to: file)
            print(file.path)
        }
    }

    @MainActor static func tile(_ page: String, _ entry: FeedEntry, _ size: (WidgetFamily, CGSize)) -> some View {
        PageView(page: page, entry: entry, family: size.0)
            .padding(page == "photos" ? 14 : 16)
            .frame(width: size.1.width, height: size.1.height)
            .clipped()  // as the widgets themselves are: what does not fit is cut off, and shows here as it would
            .background(PageBackground(entry: entry, page: page))
            .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
            .environment(\.colorScheme, .dark)
    }
}
