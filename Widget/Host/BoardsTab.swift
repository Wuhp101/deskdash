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
        change(&boards.boards[i])
        save()
    }

    func save() {
        try? boards.write()
        WidgetCenter.shared.reloadTimelines(ofKind: "deskdash.board")
    }

    // MARK: boards

    func add() {
        let names = Set(boards.boards.map(\.name))
        let name = (1...).lazy.map { t("Board \($0)", "看板 \($0)") }.first { !names.contains($0) }!
        let board = WidgetBoard(name: name, size: size, tiles: [])
        boards.boards.append(board)
        selected = board.id
        tile = nil
        save()
    }

    func duplicate() {
        guard let board else { return }
        var copy = board
        copy.id = UUID().uuidString
        copy.name = t("\(board.name) copy", "\(board.name) 副本")
        boards.boards.insert(copy, at: (boards.boards.firstIndex { $0.id == board.id } ?? boards.boards.count - 1) + 1)
        selected = copy.id
        save()
    }

    func delete() {
        guard let board else { return }
        let siblings = ofSize
        let i = siblings.firstIndex { $0.id == board.id } ?? 0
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
            Picker(t("Widget size", "小工具大小"), selection: Binding(get: { model.size }, set: { model.choose(size: $0) })) {
                ForEach(BoardSize.allCases, id: \.self) { Text($0.name(chinese: chinese)).tag($0) }
            }
            .pickerStyle(.segmented)
            HStack(alignment: .top, spacing: 14) {
                boardList.frame(width: 170)
                if let board = model.board {
                    BoardEditor(model: model, board: board)
                } else {
                    VStack(spacing: 8) {
                        Text(t("No boards for this size", "這個大小還沒有看板")).foregroundStyle(.secondary)
                        Button(t("New Board", "新增看板")) { model.add() }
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
                    .help(t("New board", "新增看板")).accessibilityLabel(t("New board", "新增看板"))
                Button { model.confirmDelete = true } label: { Image(systemName: "minus").frame(width: 18, height: 14) }
                    .disabled(model.board == nil)
                    .help(t("Delete board", "刪除看板")).accessibilityLabel(t("Delete board", "刪除看板"))
                Button { model.duplicate() } label: { Image(systemName: "plus.square.on.square").frame(width: 18, height: 14) }
                    .disabled(model.board == nil)
                    .help(t("Duplicate board", "複製看板")).accessibilityLabel(t("Duplicate board", "複製看板"))
            }
            .confirmationDialog(t("Delete \"\(model.board?.name ?? "")\"?", "刪除「\(model.board?.name ?? "")」？"),
                                isPresented: $model.confirmDelete) {
                Button(t("Delete", "刪除"), role: .destructive) { model.delete() }
            } message: {
                Text(t("Widgets showing it go back to this size's first board.", "顯示它的小工具會改顯示這個大小的第一個看板。"))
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
            TextField(t("Name", "名稱"), text: Binding(get: { board.name }, set: { name in model.edit { $0.name = name } }))
                .textFieldStyle(.roundedBorder)
            BoardGrid(model: model, board: board, layout: layout)
            if !layout.left.isEmpty {
                HStack(spacing: 6) {
                    Text(t("Not shown, no room:", "放不下，沒有顯示：")).font(.footnote).foregroundStyle(.orange)
                    ForEach(layout.left, id: \.self) { i in
                        Button(BoardTileKind.named(board.tiles[i].kind)?.name(chinese: chinese) ?? board.tiles[i].kind) { model.tile = i }
                            .controlSize(.small)
                    }
                }
            }
            if let i = model.tile, board.tiles.indices.contains(i) {
                TileInspector(model: model, board: board, index: i)
            } else {
                Note(t("Click a tile to change it, or an empty cell to add one. Drag a tile onto another to move it there. "
                       + "Tiles fill the grid in order, each at the first place it fits.",
                       "點格子可以修改，點空格可以新增。把格子拖到另一格上就會移到那裡。格子依順序填入，每格放在第一個放得下的位置。"))
            }
            Spacer(minLength: 0)
            Note(t("Right-click a Board widget → Edit to choose which board it shows.", "在看板小工具上按右鍵 →「編輯」選要顯示哪個看板。"))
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
                .help(t("Add a tile here", "在這裡新增格子"))
                .accessibilityLabel(t("Add a tile at column \(cell.column + 1), row \(cell.row + 1)",
                                      "在第 \(cell.row + 1) 列第 \(cell.column + 1) 欄新增格子"))
            }
            ForEach(layout.placed, id: \.index) { p in
                let tile = board.tiles[p.index]
                let kind = BoardTileKind.named(tile.kind)
                let selected = model.tile == p.index
                Button { model.tile = p.index } label: {
                    VStack(spacing: 3) {
                        Image(systemName: kind?.symbol ?? "questionmark").font(.system(size: 15))
                        Text(kind?.name(chinese: chinese) ?? tile.kind).font(.system(size: 10, weight: .semibold)).lineLimit(2)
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
                .accessibilityLabel(t("Tile \(p.index + 1): \(kind?.en ?? tile.kind), \(p.span)",
                                      "第 \(p.index + 1) 格：\(kind?.zh ?? tile.kind)，\(p.span)"))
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
                Picker(t("Tile", "格子"), selection: Binding(get: { tile.kind }, set: { model.set(kind: $0) })) {
                    ForEach(BoardTileKind.all, id: \.id) { k in
                        Label(k.name(chinese: chinese), systemImage: k.symbol).tag(k.id)
                    }
                }
                .frame(maxWidth: 220)
                Picker(t("Size", "大小"), selection: Binding(get: { tile.span }, set: { model.set(span: $0) })) {
                    ForEach(spans, id: \.self) { Text($0.description).tag($0) }
                }
                .frame(maxWidth: 140)
            }
            switch kind?.argument {
            case .symbol?:
                TextField(t("Symbol: AAPL, 2330.TW, BTC… (empty: deskdash's first ticker)", "代號：AAPL、2330.TW、BTC…（留空：deskdash 的第一個報價）"),
                          text: Binding(get: { tile.argument ?? "" }, set: { model.set(argument: $0) }))
                    .textFieldStyle(.roundedBorder)
            case .meter?:
                Picker(t("Meter", "額度"), selection: Binding(get: { tile.argument ?? "" }, set: { model.set(argument: $0) })) {
                    Text(t("Closest to running out", "最快用完的那個")).tag("")
                    Text(t("Second closest", "第二快用完的")).tag("2")
                    Text(t("Third closest", "第三快用完的")).tag("3")
                    ForEach(choices(tile.argument), id: \.0) { Text($0.1).tag($0.0) }
                }
                .frame(maxWidth: 360)
            case nil:
                EmptyView()
            }
            HStack {
                Button { model.step(-1) } label: { Label(t("Earlier", "往前"), systemImage: "arrow.left") }
                    .disabled(index == 0)
                Button { model.step(1) } label: { Label(t("Later", "往後"), systemImage: "arrow.right") }
                    .disabled(index == board.tiles.count - 1)
                Spacer()
                Button(role: .destructive) { model.remove() } label: { Label(t("Remove", "移除"), systemImage: "trash") }
            }
        }
        .padding(10)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
    }

    /// The feed's meters, and the chosen one even when the feed does not have it now.
    private func choices(_ current: String?) -> [(String, String)] {
        let names = ["CLAUDE": "Claude", "CHATGPT": "ChatGPT"]
        var out = model.meters.map { ($0.id, (names[$0.name] ?? $0.name.capitalized) + " · " + (chinese ? $0.labelZh : $0.label.capitalized)) }
        if let current, !current.isEmpty, Int(current) == nil, !out.contains(where: { $0.0 == current }) {
            out.append((current, current))
        }
        return out
    }
}
