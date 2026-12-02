// Draws every widget page in every size to PNGs without installing anything, as deskdash's own `snapshot` does for
// its pages:
//     swiftc -D SNAPSHOT -parse-as-library Widget/Extension/*.swift Sources/deskdash/WidgetFeed.swift \
//         Sources/deskdash/WidgetBoards.swift Widget/snapshot.swift -o /tmp/widget-snapshot
//     /tmp/widget-snapshot OUTDIR [--real] [PAGE...] [boards]
// Sample numbers by default; --real reads this Mac's feed (~/.local/state/deskdash/widgets). Each page comes out as
// OUTDIR/widget-PAGE.png, its sizes side by side on grey as the desktop would show them. The Board widget's boards
// (boards.json, or the defaults without one; DESKDASH_BOARDS_DIR=DIR reads DIR/boards.json instead) come out as
// OUTDIR/board-NAME.png, the boards of one name in every size they exist in.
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
        let args = CommandLine.arguments.dropFirst()
        let names = args.filter { !$0.hasPrefix("--") }
        let out = URL(fileURLWithPath: names.first ?? ".")
        let only = Set(names.dropFirst())
        let now = Date()
        let entry = args.contains("--real") ? FeedSource.entry(at: now)
            : FeedEntry(date: now, feed: .demo(now), cover: nil, photo: nil)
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
        // The sample feed's limits only: Claude's per-model weeks come from this Mac's own file.
        let meters = BoardMeter.all(entry.feed).filter { real || $0.id.hasSuffix(".5h") || $0.id.hasSuffix(".week") }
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
                    .background(Color.black)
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
