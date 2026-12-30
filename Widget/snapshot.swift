// Draws every widget page in every size to PNGs without installing anything, as deskdash's own `snapshot` does for
// its pages (run from the checkout, where it finds the words in Widget/Words; --words DIR points elsewhere):
//     sh -c '. scripts/widget-sources.sh; xcrun swiftc -D SNAPSHOT -parse-as-library Widget/Extension/*.swift $WIDGET_SHARED \
//         Widget/snapshot.swift -o /tmp/widget-snapshot'
//     /tmp/widget-snapshot OUTDIR [--real] [--meters FILE] [--prefs DIR] [--cost] [--no-track] [--no-gpu] [--macs N] [--offline]
//         [--wide-clock] [--english | --language CODE] [--at EPOCH] [PAGE...] [boards]
//     /tmp/widget-snapshot OUTDIR --no-feed | --empty | --stale    (the empty states: see below)
//     /tmp/widget-snapshot --welcome-picture FILE                  (the welcome's picture of widgets on a desktop)
// Sample numbers by default; --real reads this Mac's feed (~/.local/state/deskdash/widgets). --meters FILE puts the
// meters in FILE (a meter file as docs/meters.md describes, one object or an array) in place of the feed's, to see
// how the limits page lays out other sets; --no-track leaves out the track, for the clock page's glance at the agents
// and meters in its place; --no-gpu a Mac that reports no GPU (the system page's five figures with the battery). --prefs DIR reads the Meters tab's choices from DIR/meters.json (by default none with the
// sample numbers, and this Mac's beside the feed with --real); --cost puts a made-up estimated cost on the tokens page,
// as prices in config give it. Each page comes out as OUTDIR/widget-PAGE.png, its sizes side by side on
// grey as the desktop would show them. The Board widget's boards (boards.json, or the defaults without one;
// DESKDASH_BOARDS_DIR=DIR reads DIR/boards.json instead) come out as OUTDIR/board-NAME.png, the boards of one name in
// every size they exist in. The empty states (Widget/Extension/EmptyStates.swift): --no-feed draws every page as it
// is with no feed at all (the feeder not running), --empty with a feed that has nothing in it yet (a first minute),
// --stale with the sample feed written three hours ago. The words follow macOS's languages (`-AppleLanguages '(zh-Hant)'`
// draws them in Chinese), --language CODE a table's (Widget/Words/CODE.lproj), --english English. --macs N draws the
// Macs page with N of the sample Macs (0 to 4; 2 by default), --offline as if none had been heard from for a while.
// --wide-clock gives the clock pages a live text as wide as macOS can measure one: they must draw as they do without it.
// --at EPOCH draws the sample at that moment (seconds since 1970) rather than now, so two builds' PNGs can be compared.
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
        while let i = args.firstIndex(where: { $0.hasPrefix("-Apple") }), i + 1 < args.count { args.removeSubrange(i...(i + 1)) }  // Foundation's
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
        var macs: Int?
        if let i = args.firstIndex(of: "--macs"), i + 1 < args.count {
            macs = Int(args[i + 1])
            args.removeSubrange(i...(i + 1))
        }
        if let i = args.firstIndex(of: "--words"), i + 1 < args.count {
            Words.folder = URL(fileURLWithPath: args[i + 1], isDirectory: true)
            args.removeSubrange(i...(i + 1))
        }
        Words.use("")  // macOS's languages (or -AppleLanguages), matched to the tables found
        if let i = args.firstIndex(of: "--language"), i + 1 < args.count {
            Words.use(args[i + 1])
            args.removeSubrange(i...(i + 1))
        }
        if args.contains("--english") { Words.use("en") }  // the sample feed's words in English, whatever macOS's are
        var at: Date?
        if let i = args.firstIndex(of: "--at"), i + 1 < args.count {
            at = Double(args[i + 1]).map { Date(timeIntervalSince1970: $0) }
            args.removeSubrange(i...(i + 1))
        }
        SnapshotClock.wide = args.contains("--wide-clock")  // the live clock measured as endless: every page must still draw
        let names = args.filter { !$0.hasPrefix("--") }
        let out = URL(fileURLWithPath: names.first ?? ".")
        let only = Set(names.dropFirst())
        let now = at ?? Date()
        if let i = args.firstIndex(of: "--welcome-picture"), i + 1 < args.count {
            return welcomePicture(URL(fileURLWithPath: args[i + 1]), now)
        }
        var entry = args.contains("--real") ? FeedSource.entry(at: now)
            : FeedEntry(date: now, feed: .demo(now), cover: nil, photo: nil)
        if args.contains("--no-feed") { entry = FeedEntry(date: now, feed: nil) }
        if args.contains("--empty") {
            var empty = WidgetFeed()
            empty.set(language: Words.language)
            empty.written = now
            entry = FeedEntry(date: now, feed: empty)
        }
        if args.contains("--stale") { entry = FeedEntry(date: now, feed: .demo(now - 3 * 3600), cover: nil, photo: nil) }
        if args.contains("--no-track"), var feed = entry.feed {  // the clock page's glance at agents and meters
            feed.track = nil
            entry = FeedEntry(date: now, feed: feed, cover: nil, photo: entry.photo)
        }
        if args.contains("--no-gpu"), var feed = entry.feed {  // a Mac that reports no GPU: the battery in its place
            feed.system?.gpu = nil
            entry = FeedEntry(date: now, feed: feed, cover: entry.cover, photo: entry.photo)
        }
        if args.contains("--cost"), var feed = entry.feed, feed.tokens != nil {
            let agents = Set(feed.tokens!.byAgent.keys).subtracting(["gemini"]).sorted()  // one agent left unpriced
            feed.tokens!.cost = .init(today: 38.62, month: 412.5, agents: agents)
            entry = FeedEntry(date: now, feed: feed, cover: entry.cover, photo: entry.photo)
        }
        if let macs, var feed = entry.feed {
            feed.remotes = Array(WidgetFeed.demoMacs(now).prefix(max(0, macs)))
            entry = FeedEntry(date: now, feed: feed, cover: entry.cover, photo: entry.photo)
        }
        // Builds: this Mac's and the sample Macs' the same, but the MacBook Air's a day older (its Macs-page row says so).
        MacName.own = RemoteStatus.Build(commit: "d1aabda", date: now - 3600)
        if var feed = entry.feed, feed.remotes != nil {
            feed.remotes = feed.remotes?.enumerated().map { i, mac in
                var m = mac
                m.build = mac.name == "MacBook Air" ? RemoteStatus.Build(commit: "2ac3ab0", date: now - 86400) : MacName.own
                return m
            }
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
        if only.isEmpty || only.contains("boards") { boards(entry, out, real: args.contains("--real")) }
    }

    /// Each board name's boards, in the sizes they come in, laid out as the pages are.
    @MainActor static func boards(_ entry: FeedEntry, _ out: URL, real: Bool) {
        let all = WidgetBoards.read().boards
        let meters = BoardMeter.all(entry.feed, at: entry.date)
        var names: [String] = []
        for b in all where !names.contains(b.name) { names.append(b.name) }
        for name in names {
            func board(_ size: BoardSize) -> AnyView {
                let (w, h) = size.points
                guard let b = all.first(where: { $0.name == name && $0.size == size }) else {
                    return AnyView(Color.clear.frame(width: w, height: h))
                }
                let quotes = BoardQuotes.local(BoardQuotes.symbols(b), entry.feed?.markets ?? [], exact: true)
                let e = BoardEntry(date: entry.date, base: entry, board: b, quotes: quotes, meters: meters)
                return AnyView(BoardView(entry: e, size: size)
                    .frame(width: w, height: h)
                    .clipped()
                    .background(Palette.backdrop)
                    .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                    .environment(\.colorScheme, .dark))
            }
            let sheet = HStack(alignment: .top, spacing: 16) {
                VStack(spacing: 16) {
                    board(.small)
                    board(.medium)
                }
                board(.large)
                board(.extraLarge)
            }
            .padding(16)
            .background(Color(white: 0.45))
            let renderer = ImageRenderer(content: sheet)
            renderer.scale = 2
            guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
                  let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { continue }
            // The defaults' ids name them in English ("ai-usage-small"); the user's own boards go by their names.
            let id = all.first { $0.name == name }?.id ?? name
            let key = BoardSize.allCases.map { "-" + $0.rawValue }.first { id.hasSuffix($0) }.map { String(id.dropLast($0.count)) }
            let slug = (key ?? name).lowercased().map { $0.isLetter || $0.isNumber ? String($0) : "-" }.joined()
            let file = out.appendingPathComponent("board-\(slug).png")
            try? png.write(to: file)
            print(file.path)
        }
    }

    /// A few sample widgets on a desktop's colors, for the welcome's "put a widget on the desktop" step
    /// (Widget/Host/Resources/welcome-widgets.png, and welcome-widgets-<language>.png in the others).
    @MainActor static func welcomePicture(_ file: URL, _ now: Date) {
        let entry = FeedEntry(date: now, feed: .demo(now), cover: nil, photo: nil)
        let sheet = HStack(alignment: .top, spacing: 18) {
            tile("clock", entry, sizes[0])
            tile("limits", entry, sizes[0])
            tile("agents", entry, sizes[1])
        }
        .padding(.horizontal, 30)
        .padding(.vertical, 26)
        .background(LinearGradient(colors: [Color(red: 0.16, green: 0.33, blue: 0.55), Color(red: 0.45, green: 0.36, blue: 0.62),
                                            Color(red: 0.86, green: 0.55, blue: 0.48)],
                                   startPoint: .topLeading, endPoint: .bottomTrailing))
        let renderer = ImageRenderer(content: sheet)
        renderer.scale = 1.5
        guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
              let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { return }
        try? png.write(to: file)
        print(file.path)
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
