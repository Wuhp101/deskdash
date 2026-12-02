// Draws every widget page in every size to PNGs without installing anything, as deskdash's own `snapshot` does for
// its pages:
//     swiftc -D SNAPSHOT -parse-as-library Widget/Extension/*.swift Sources/deskdash/WidgetFeed.swift \
//         Sources/deskdash/Meter.swift Widget/snapshot.swift -o /tmp/widget-snapshot
//     /tmp/widget-snapshot OUTDIR [--real] [--meters FILE] [--prefs DIR] [--cost] [--no-track] [PAGE...]
// Sample numbers by default; --real reads this Mac's feed (~/.local/state/deskdash/widgets). --meters FILE puts the
// meters in FILE (a meter file as docs/meters.md describes, one object or an array) in place of the feed's, to see
// how the limits page lays out other sets; --no-track leaves out the track, for the clock page's glance at the agents
// and meters in its place. --prefs DIR reads the Meters tab's choices from DIR/meters.json (by default none with the
// sample numbers, and this Mac's beside the feed with --real); --cost puts a made-up estimated cost on the tokens page,
// as prices in config give it. Each page comes out as OUTDIR/widget-PAGE.png, its sizes side by side on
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
    static let pages = ["clock", "music", "photos", "agents", "limits", "tokens", "system", "markets"]

    @MainActor static func main() {
        var args = Array(CommandLine.arguments.dropFirst())
        var meters: MeterFile.Result?
        if let i = args.firstIndex(of: "--meters"), i + 1 < args.count {
            let file = URL(fileURLWithPath: args[i + 1])
            meters = (try? Data(contentsOf: file)).map { MeterFile.parse($0, name: file.deletingPathExtension().lastPathComponent, modified: Date()) }
            for problem in meters?.problems ?? ["could not read \(file.path)"] { print("meters: " + problem) }
            args.removeSubrange(i...(i + 1))
        }
        if let i = args.firstIndex(of: "--prefs"), i + 1 < args.count {
            MeterPrefs.directory = URL(fileURLWithPath: args[i + 1], isDirectory: true)
            args.removeSubrange(i...(i + 1))
        } else if !args.contains("--real") {
            MeterPrefs.directory = URL(fileURLWithPath: "/nonexistent")  // sample numbers: none of this Mac's choices
        }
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
        if args.contains("--cost"), var feed = entry.feed, feed.tokens != nil {
            let agents = Set(feed.tokens!.byAgent.keys).subtracting(["gemini"]).sorted()  // one agent left unpriced
            feed.tokens!.cost = .init(today: 38.62, month: 412.5, agents: agents)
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
