// SPDX-License-Identifier: MIT

import AppKit
import NimbCore
import NimbState
import XCTest

@MainActor
final class GridTests: XCTestCase {
  func testBatchedLineUpdatesMatchSequentialUpdates() {
    let font = Font()
    let appearance = Appearance()
    let updates = [
      Grid.LineUpdate(
        originColumn: 2,
        cells: [.init(character: "a", isDoubleWidth: false, highlightID: 1)],
        row: 0,
      ),
      Grid.LineUpdate(
        originColumn: 8,
        cells: [.init(character: "b", isDoubleWidth: false, highlightID: 2)],
        row: 0,
      ),
      Grid.LineUpdate(
        originColumn: 4,
        cells: [.init(character: "c", isDoubleWidth: false, highlightID: 3)],
        row: 1,
      ),
    ]
    var sequential = Grid(
      id: Grid.OuterID,
      size: .init(columnsCount: 12, rowsCount: 2),
      font: font,
      appearance: appearance,
    )
    var batched = sequential

    for update in updates {
      _ = sequential.applyLineUpdate(
        originColumn: update.originColumn,
        cells: update.cells,
        row: update.row,
        font: font,
        appearance: appearance,
      )
    }
    let dirtyRectangles = batched.applyLineUpdates(
      updates,
      font: font,
      appearance: appearance,
    )

    XCTAssertEqual(batched.layout.cells, sequential.layout.cells)
    XCTAssertEqual(batched.layout.rowLayouts.map(\.parts), sequential.layout.rowLayouts.map(\.parts))
    XCTAssertEqual(dirtyRectangles.count, updates.count)
  }

  func testUnchangedLineUpdatesDoNotInvalidateGrid() {
    let font = Font()
    let appearance = Appearance()
    var grid = Grid(
      id: Grid.OuterID,
      size: .init(columnsCount: 12, rowsCount: 4),
      font: font,
      appearance: appearance,
    )
    let cells = [
      Cell(character: "a", isDoubleWidth: false, highlightID: 1),
      Cell(character: "b", isDoubleWidth: false, highlightID: 1),
    ]
    _ = grid.applyLineUpdate(
      originColumn: 4,
      cells: cells,
      row: 3,
      font: font,
      appearance: appearance,
    )

    let dirtyRectangles = grid.applyLineUpdates(
      [.init(originColumn: 4, cells: cells, row: 3)],
      font: font,
      appearance: appearance,
    )

    XCTAssertTrue(dirtyRectangles.isEmpty)
  }

  func testPartialRedrawIncludesBothPartsOfLigature() throws {
    let font = try Font(XCTUnwrap(NSFont(name: "Baskerville", size: 16)))
    let appearance = Appearance()
    var grid = Grid(id: Grid.OuterID, size: .init(columnsCount: 4, rowsCount: 1), font: font, appearance: appearance)
    let f = Cell(character: "f", isDoubleWidth: false, highlightID: 0)
    let i = Cell(character: "i", isDoubleWidth: false, highlightID: 1)
    _ = grid.applyLineUpdate(originColumn: 0, cells: [f], row: 0, font: font, appearance: appearance)

    let joined = grid.applyLineUpdate(originColumn: 1, cells: [i], row: 0, font: font, appearance: appearance)
    XCTAssertEqual(joined.columns, 0 ..< 2)

    let visible = grid.drawRuns.visibleRowDrawRuns(
      boundingRect: .init(origin: .init(column: 1, row: 0), size: .init(columnsCount: 1, rowsCount: 1)),
      font: font,
      upsideDownTransform: .identity,
    )
    XCTAssertEqual(visible.first?.drawRuns.map(\.drawRun.originColumn), [0, 1])

    let split = grid.applyLineUpdate(
      originColumn: 1,
      cells: [.whitespace],
      row: 0,
      font: font,
      appearance: appearance,
    )
    XCTAssertEqual(split.columns, 0 ..< 2)
  }

  func testHighlightRefreshOnlyRebuildsRowsUsingIt() {
    let font = Font()
    var appearance = Appearance()
    var grid = Grid(
      id: Grid.OuterID,
      size: .init(columnsCount: 4, rowsCount: 2),
      font: font,
      appearance: appearance,
    )
    _ = grid.applyLineUpdates(
      [
        .init(
          originColumn: 0,
          cells: [.init(character: "a", isDoubleWidth: false, highlightID: 1)],
          row: 0,
        ),
        .init(
          originColumn: 0,
          cells: [.init(character: "b", isDoubleWidth: false, highlightID: 2)],
          row: 1,
        ),
      ],
      font: font,
      appearance: appearance,
    )
    let oldIDs = grid.drawRuns.rowDrawRuns.map(\.id)
    var highlight = Highlight(id: 1)
    highlight.isBold = true
    appearance.highlights[1] = highlight

    XCTAssertTrue(grid.refreshDrawRuns(forHighlightIDs: [1], font: font, appearance: appearance))
    XCTAssertNotEqual(grid.drawRuns.rowDrawRuns[0].id, oldIDs[0])
    XCTAssertEqual(grid.drawRuns.rowDrawRuns[1].id, oldIDs[1])
  }

  func testRowLayoutsFollowCellsAfterFullWidthScroll() {
    let font = Font()
    let appearance = Appearance()
    var grid = Grid(
      id: Grid.OuterID,
      size: .init(columnsCount: 4, rowsCount: 4),
      font: font,
      appearance: appearance,
    )
    let blank = Array(repeating: Cell.whitespace, count: 4)
    for (row, character) in zip(1 ..< 4, ["b", "c", "d"] as [Character]) {
      _ = grid.applyLineUpdate(
        originColumn: 0,
        cells: Array(repeating: Cell(character: character, isDoubleWidth: false, highlightID: 1), count: 4),
        row: row,
        font: font,
        appearance: appearance,
      )
    }

    _ = grid.apply(
      update: .scroll(
        rectangle: .init(origin: .init(column: 0, row: 0), size: .init(columnsCount: 4, rowsCount: 4)),
        offset: .init(columnsCount: 0, rowsCount: 1),
      ),
      font: font,
      appearance: appearance,
    )
    _ = grid.applyLineUpdates(
      [.init(originColumn: 0, cells: blank, row: 3)],
      font: font,
      appearance: appearance,
    )

    for row in 0 ..< 4 {
      XCTAssertEqual(
        grid.layout.rowLayouts[row].parts,
        RowLayout(rowCells: grid.layout.cells.rowSlice(row)).parts,
        "row \(row)",
      )
    }
  }
}
