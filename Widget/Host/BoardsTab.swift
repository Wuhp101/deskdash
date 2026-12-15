import AppKit
import SwiftUI
import WidgetKit

// The Boards tab: the Board widget's boards (boards.json, `WidgetBoards`), each a grid of tiles for one widget size.
// Pick a size, a board, a tile; change the tile's kind, span and symbol or meter; move it earlier or later (buttons,
// or drag one tile onto another); click an empty cell to add one there. Every change is saved at once, and the Board
// widgets redraw. Which board a widget shows is chosen in the widget's own Edit sheet.

final class BoardsModel: ObservableObject {
    @Published var boards = WidgetBoards.read()
    @Published var size: BoardSize = .medium
    @Published var selected: String?
    @Published var tile: Int?
    @Published var confirmDelete = false
    @Published private(set) var history = BoardHistory()
    @Published private(set) var saveFailed = false

    private var snapshot: BoardHistory.Snapshot {
        .init(boards: boards, size: size, selected: selected, tile: tile)
    }

    func restore(redo: Bool) {
        let current = snapshot
        guard let value = redo ? history.redo(current) : history.undo(current) else { return }
        confirmDelete = false
        tile = nil
        boards = value.boards
        size = value.size
        selected = value.selected
        tile = value.tile
        save()
    }

    func duplicateTile() {
        guard let index = tile, let copy = board?.duplicatingTile(at: index) else { return }
        edit { $0 = copy }
        tile = copy.tiles.count - 1
    }
    /// The meters the feed has now, for a meter tile's picker.
    let meters: [BoardMeter] = BoardMeter.all(WidgetFeed.read())

    init() {
        selected = boards.boards.first { $0.size == size }?.id
    }

    var ofSize: [WidgetBoard] { boards.boards.filter { $0.size == size } }

    var board: WidgetBoard? { boards.boards.first { $0.id == selected } }

    func choose(size: BoardSize) {
        self.size = size
        selected = ofSize.first?.id
        tile = nil
    }

    /// Changes the selected board, saves, and asks the Board widgets to redraw.
    func edit(_ change: (inout WidgetBoard) -> Void) {
        guard let i = boards.boards.firstIndex(where: { $0.id == selected }) else { return }
        var next = boards.boards[i]
        change(&next)
        guard next != boards.boards[i] else { return }
        history.record(snapshot)
        boards.boards[i] = next
        save()
    }

    func save() {
        do { try boards.write(); saveFailed = false }
        catch { saveFailed = true; return }
        WidgetCenter.shared.reloadTimelines(ofKind: "deskdash.board")
    }

    // MARK: boards

    func create(_ preset: BoardPreset) {
        var board = preset.make(size)
        let base = board.name
        var number = 2
        while boards.boards.contains(where: { $0.name == board.name }) {
            board.name = base + " " + String(number)
            number += 1
        }
        insert(board)
    }

    func add() {
        let names = Set(boards.boards.map(\.name))
        let name = (1...).lazy.map { t("Board %@", $0) }.first { !names.contains($0) }!
        insert(WidgetBoard(name: name, size: size, tiles: []))
    }

    private func insert(_ board: WidgetBoard) {
        history.record(snapshot)
        boards.boards.append(board)
        selected = board.id
        tile = nil
        save()
    }

    func duplicate() {
        guard let board else { return }
        var copy = board
        copy.id = UUID().uuidString
        copy.name = t("%@ copy", board.name)
        history.record(snapshot)
        boards.boards.insert(copy, at: (boards.boards.firstIndex { $0.id == board.id } ?? boards.boards.count - 1) + 1)
        selected = copy.id
        save()
    }

    func delete() {
        guard let board else { return }
        let siblings = ofSize
        let i = siblings.firstIndex { $0.id == board.id } ?? 0
        history.record(snapshot)
        boards.boards.removeAll { $0.id == board.id }
        let rest = ofSize
        selected = rest.isEmpty ? nil : rest[min(i, rest.count - 1)].id
        tile = nil
        save()
    }

    /// The board list's own order, by drag.
    func moveBoards(from source: IndexSet, to destination: Int) {
        var list = ofSize
        list.move(fromOffsets: source, toOffset: destination)
        // This size's boards, in their new order, go first; the other sizes' keep theirs.
        history.record(snapshot)
        boards.boards = list + boards.boards.filter { $0.size != size }
        save()
    }

    // MARK: tiles

    /// One place earlier (-1) or later (+1) in the order the grid fills.
    func step(_ by: Int) {
        guard let i = tile, let board, board.tiles.indices.contains(i + by) else { return }
        edit { $0.tiles.swapAt(i, i + by) }
        tile = i + by
    }

    /// A dragged tile dropped on another: it takes that one's place in the order.
    func move(_ from: Int, before to: Int) {
        guard let board, board.tiles.indices.contains(from), board.tiles.indices.contains(to), from != to else { return }
        edit { b in
            let t = b.tiles.remove(at: from)
            b.tiles.insert(t, at: to)
        }
        tile = to
    }

    func remove() {
        guard let i = tile else { return }
        edit { $0.tiles.remove(at: i) }
        tile = nil
    }

    /// A 1x1 tile in the empty cell clicked: at the place in the order that puts it there, or, if none does, after
    /// blank tiles that hold the free cells before it.
    func add(at column: Int, _ row: Int) {
        guard let board else { return }
        let new = BoardTile("clock")
        for i in 0...board.tiles.count {
            var tiles = board.tiles
            tiles.insert(new, at: i)
            let layout = BoardLayout(tiles: tiles, size: board.size)
            let old = board.layout()
            let here = layout.placed.first { $0.index == i }
            // There, and every other tile where it was.
            let kept = old.placed.allSatisfy { p in
                layout.placed.contains { $0.index == (p.index >= i ? p.index + 1 : p.index) && $0.column == p.column && $0.row == p.row }
            }
            if here?.column == column, here?.row == row, kept {
                edit { $0.tiles = tiles }
                tile = i
                return
            }
        }
        let before = board.layout().emptyCells.prefix { $0.row < row || ($0.row == row && $0.column < column) }.count
        edit { $0.tiles += Array(repeating: BoardTile("empty"), count: before) + [new] }
        tile = board.tiles.count + before
    }

    func set(kind: String) {
        guard let i = tile, let board, let k = BoardTileKind.named(kind) else { return }
        edit { b in
            b.tiles[i].kind = kind
            b.tiles[i].span = k.span(board.tiles[i].span, in: board.size) ?? .unit
            if k.argument == nil { b.tiles[i].argument = nil }
        }
    }

    func set(span: BoardSpan) {
        guard let i = tile else { return }
        edit { $0.tiles[i].span = span }
    }

    func set(argument: String) {
        guard let i = tile else { return }
        edit { $0.tiles[i].argument = argument.isEmpty ? nil : argument }
    }
}

struct BoardsTab: View {
    @StateObject private var model: BoardsModel

    init(model: @autoclosure @escaping () -> BoardsModel = BoardsModel()) {
        _model = StateObject(wrappedValue: model())
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Menu(Words.t("New from preset")) {
                    Button(t("New Board")) { model.add() }
                    Divider()
                    ForEach(BoardPreset.allCases, id: \.self) { preset in
                        Button(preset.title) { model.create(preset) }
                    }
                }.fixedSize()
                Spacer()
                Button(Words.t("Undo board edit")) { model.restore(redo: false) }.disabled(!model.history.canUndo)
                Button(Words.t("Redo board edit")) { model.restore(redo: true) }.disabled(!model.history.canRedo)
                if model.saveFailed {
                    Button(Words.t("Save failed. Retry")) { model.save() }.foregroundStyle(.orange)
                }
            }
            Picker(t("Widget size"), selection: Binding(get: { model.size }, set: { model.choose(size: $0) })) {
                ForEach(BoardSize.allCases, id: \.self) { Text($0.name).tag($0) }
            }
            .pickerStyle(.segmented)
            HStack(alignment: .top, spacing: 14) {
                boardList.frame(width: 170)
                if let board = model.board {
                    BoardEditor(model: model, board: board)
                } else {
                    VStack(spacing: 8) {
                        Text(t("No boards for this size")).foregroundStyle(.secondary)
                        Button(t("New Board")) { model.add() }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .padding(8)
    }

    private var boardList: some View {
        VStack(alignment: .leading, spacing: 6) {
            List(selection: Binding(get: { model.selected }, set: { model.selected = $0; model.tile = nil })) {
                ForEach(model.ofSize) { board in
                    Text(board.name).tag(board.id as String?)
                }
                .onMove { model.moveBoards(from: $0, to: $1) }
            }
            .listStyle(.bordered(alternatesRowBackgrounds: false))
            HStack(spacing: 4) {
                Button { model.add() } label: { Image(systemName: "plus").frame(width: 18, height: 14) }
                    .help(t("New board")).accessibilityLabel(t("New board"))
                Button { model.confirmDelete = true } label: { Image(systemName: "minus").frame(width: 18, height: 14) }
                    .disabled(model.board == nil)
                    .help(t("Delete board")).accessibilityLabel(t("Delete board"))
                Button { model.duplicate() } label: { Image(systemName: "plus.square.on.square").frame(width: 18, height: 14) }
                    .disabled(model.board == nil)
                    .help(t("Duplicate board")).accessibilityLabel(t("Duplicate board"))
            }
            .confirmationDialog(t("Delete \"%@\"?", model.board?.name ?? ""),
                                isPresented: $model.confirmDelete) {
                Button(t("Delete"), role: .destructive) { model.delete() }
            } message: {
                Text(t("Widgets showing it go back to this size's first board."))
            }
        }
    }
}

/// The selected board: its name, its grid, and the selected tile's settings.
struct BoardEditor: View {
    @ObservedObject var model: BoardsModel
    let board: WidgetBoard

    var body: some View {
        let layout = board.layout()
        VStack(alignment: .leading, spacing: 10) {
            TextField(t("Name"), text: Binding(get: { board.name }, set: { name in model.edit { $0.name = name } }))
                .textFieldStyle(.roundedBorder)
            BoardGrid(model: model, board: board, layout: layout)
            if !layout.left.isEmpty {
                HStack(spacing: 6) {
                    Text(t("Not shown, no room:")).font(.footnote).foregroundStyle(.orange)
                    ForEach(layout.left, id: \.self) { i in
                        Button(BoardTileKind.named(board.tiles[i].kind)?.name ?? board.tiles[i].kind) { model.tile = i }
                            .controlSize(.small)
                    }
                }
            }
            if let i = model.tile, board.tiles.indices.contains(i) {
                TileInspector(model: model, board: board, index: i)
            } else {
                Note(t("Click a tile to change it, or an empty cell to add one. Drag a tile onto another to move it there. "
                       + "Tiles fill the grid in order, each at the first place it fits."))
            }
            Spacer(minLength: 0)
            Note(t("Right-click a Board widget → Edit to choose which board it shows."))
        }
    }
}

/// The board drawn to scale: a block per tile, a dashed cell where there is room.
struct BoardGrid: View {
    @ObservedObject var model: BoardsModel
    let board: WidgetBoard
    let layout: BoardLayout

    var body: some View {
        let (w, h) = board.size.points
        let scale = min(380 / w, 190 / h)
        let margin = 10 * scale, gap = 6 * scale
        let (columns, rows) = board.size.grid
        let cellW = (w * scale - 2 * margin - gap * Double(columns - 1)) / Double(columns)
        let cellH = (h * scale - 2 * margin - gap * Double(rows - 1)) / Double(rows)
        let x = { (c: Int) -> Double in margin + Double(c) * (cellW + gap) }
        let y = { (r: Int) -> Double in margin + Double(r) * (cellH + gap) }
        ZStack(alignment: .topLeading) {
            RoundedRectangle(cornerRadius: 22 * scale, style: .continuous).fill(Color.black)
            ForEach(Array(layout.emptyCells.enumerated()), id: \.offset) { _, cell in
                Button { model.add(at: cell.column, cell.row) } label: {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.25), style: StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        .overlay { Image(systemName: "plus").foregroundStyle(Color.white.opacity(0.4)) }
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .frame(width: cellW, height: cellH)
                .offset(x: x(cell.column), y: y(cell.row))
                .help(t("Add a tile here"))
                .accessibilityLabel(t("Add a tile at column %1$@, row %2$@", cell.column + 1, cell.row + 1))
            }
            ForEach(layout.placed, id: \.index) { p in
                let tile = board.tiles[p.index]
                let kind = BoardTileKind.named(tile.kind)
                let selected = model.tile == p.index
                Button { model.tile = p.index } label: {
                    VStack(spacing: 3) {
                        Image(systemName: kind?.symbol ?? "questionmark").font(.system(size: 15))
                        Text(kind?.name ?? tile.kind).font(.system(size: 10, weight: .semibold)).lineLimit(2)
                            .multilineTextAlignment(.center)
                        if let arg = tile.argument, !arg.isEmpty {
                            Text(arg).font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .minimumScaleFactor(0.7)
                    .foregroundStyle(tile.kind == "empty" ? Color.white.opacity(0.35) : Color.white)
                    .padding(3)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(tile.kind == "empty" ? Color.clear : Color(white: 0.16),
                                in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(selected ? Color.accentColor : Color.white.opacity(tile.kind == "empty" ? 0.2 : 0),
                                          lineWidth: selected ? 2.5 : 1)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .frame(width: cellW * Double(p.span.columns) + gap * Double(p.span.columns - 1),
                       height: cellH * Double(p.span.rows) + gap * Double(p.span.rows - 1))
                .draggable(String(p.index))
                .dropDestination(for: String.self) { items, _ in
                    guard let from = items.first.flatMap(Int.init) else { return false }
                    model.move(from, before: p.index)
                    return true
                }
                .offset(x: x(p.column), y: y(p.row))
                .accessibilityLabel(t("Tile %@: %@, %@", p.index + 1, kind?.name ?? tile.kind, p.span))
            }
        }
        .frame(width: w * scale, height: h * scale, alignment: .topLeading)
        .frame(maxWidth: .infinity)
    }
}

/// The selected tile: its kind, span, symbol or meter, and its place in the order.
struct TileInspector: View {
    @ObservedObject var model: BoardsModel
    let board: WidgetBoard
    let index: Int

    var body: some View {
        let tile = board.tiles[index]
        let kind = BoardTileKind.named(tile.kind)
        let spans = kind?.spans(in: board.size) ?? [.unit]
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Picker(t("Tile"), selection: Binding(get: { tile.kind }, set: { model.set(kind: $0) })) {
                    ForEach(BoardTileKind.all, id: \.id) { k in
                        Label(k.name, systemImage: k.symbol).tag(k.id)
                    }
                }
                .frame(maxWidth: 220)
                Picker(t("Size"), selection: Binding(get: { tile.span }, set: { model.set(span: $0) })) {
                    ForEach(spans, id: \.self) { Text($0.description).tag($0) }
                }
                .frame(maxWidth: 140)
            }
            switch kind?.argument {
            case .symbol?:
                TextField(t("Symbol: AAPL, 2330.TW, BTC… (empty: DeskDash's first ticker)"),
                          text: Binding(get: { tile.argument ?? "" }, set: { model.set(argument: $0) }))
                    .textFieldStyle(.roundedBorder)
            case .meter?:
                Picker(t("Meter"), selection: Binding(get: { tile.argument ?? "" }, set: { model.set(argument: $0) })) {
                    Text(t("Closest to running out")).tag("")
                    Text(t("Second closest")).tag("2")
                    Text(t("Third closest")).tag("3")
                    ForEach(choices(tile.argument), id: \.0) { Text($0.1).tag($0.0) }
                }
                .frame(maxWidth: 360)
            case nil:
                EmptyView()
            }
            HStack {
                Button { model.step(-1) } label: { Label(t("Earlier"), systemImage: "arrow.left") }
                    .disabled(index == 0)
                Button { model.step(1) } label: { Label(t("Later"), systemImage: "arrow.right") }
                    .disabled(index == board.tiles.count - 1)
                Spacer()
                Button(Words.t("Duplicate tile")) { model.duplicateTile() }
                    .disabled(board.duplicatingTile(at: index) == nil)
                Button(role: .destructive) { model.remove() } label: { Label(t("Remove"), systemImage: "trash") }
            }
        }
        .padding(10)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }

    /// The feed's meters, and the chosen one even when the feed does not have it now.
    private func choices(_ current: String?) -> [(String, String)] {
        // A name in capitals ("CLAUDE") is put in ordinary case; one that has its own ("ChatGPT · Codex") is left alone.
        let names = ["CLAUDE": "Claude", "CHATGPT": "ChatGPT"]
        func name(_ n: String) -> String { names[n] ?? (n == n.uppercased() && n != n.lowercased() ? n.capitalized : n) }
        var out = model.meters.map { ($0.id, name($0.name) + " · " + (Words.spacedCapitals ? $0.label.capitalized : $0.label)) }
        if let current, !current.isEmpty, Int(current) == nil, !out.contains(where: { $0.0 == current }) {
            out.append((current, current))
        }
        return out
    }
}
