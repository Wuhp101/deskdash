import XCTest
@testable import deskdash

final class BoardHistoryTests: XCTestCase {
    func testEveryPresetFitsAllWidgetSizesWithoutImplicitSymbols() {
        for preset in BoardPreset.allCases {
            for size in BoardSize.allCases {
                let board = preset.make(size)
                XCTAssertNotEqual(board.id, preset.make(size).id)
                XCTAssertFalse(board.tiles.isEmpty)
                XCTAssertTrue(board.layout().left.isEmpty, "\(preset) \(size)")
                for tile in board.tiles {
                    XCTAssertTrue(BoardTileKind.named(tile.kind)?.spans(in: size).contains(tile.span) == true)
                    if tile.kind == "ticker" { XCTAssertNil(tile.argument) }
                }
            }
        }
    }

    func testDuplicatePreservesContentAndPlacement() throws {
        let original = BoardTile("meter", BoardSpan(2, 1), "example")
        for size in BoardSize.allCases {
            let board = WidgetBoard(name: "Example", size: size, tiles: [original])
            let copy = try XCTUnwrap(board.duplicatingTile(at: 0))
            XCTAssertEqual(copy.tiles, [original, original])
            XCTAssertEqual(copy.layout().placed.first, board.layout().placed.first)
            XCTAssertNil(board.duplicatingTile(at: -1))
            XCTAssertNil(board.duplicatingTile(at: 1))
            var full = board
            full.tiles = Array(repeating: original, count: size.grid.columns * size.grid.rows / 2)
            XCTAssertNil(full.duplicatingTile(at: 0))
        }
    }

    func testUndoRestoresSelectionAndNewChangeDiscardsRedo() {
        var history = BoardHistory()
        let board = WidgetBoard(name: "One", size: .small, tiles: [BoardTile("date")])
        let before = BoardHistory.Snapshot(boards: .init(boards: [board]), size: .small, selected: board.id, tile: 0)
        let after = BoardHistory.Snapshot(boards: .init(boards: []), size: .large, selected: nil, tile: nil)
        XCTAssertNil(history.undo(before))
        history.record(before)
        XCTAssertEqual(history.undo(after), before)
        XCTAssertEqual(history.redo(before), after)
        XCTAssertEqual(history.undo(after), before)
        history.record(before)
        XCTAssertFalse(history.canRedo)
        XCTAssertNil(history.redo(after))
        for _ in 0..<60 { history.record(before) }
        for _ in 0..<50 { XCTAssertNotNil(history.undo(after)) }
        XCTAssertFalse(history.canUndo)
    }
}
