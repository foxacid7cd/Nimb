// SPDX-License-Identifier: MIT

import NimbCore
import NimbState
import Testing

struct GridUpdateResultTests {
  @Test func `rectangles that meet along a whole side become one`() {
    #expect(coalesced((0, 0, 2, 1), (2, 0, 3, 1)) == [rectangle(0, 0, 5, 1)])
    #expect(coalesced((1, 0, 2, 1), (1, 1, 2, 3)) == [rectangle(1, 0, 2, 4)])
    #expect(coalesced((0, 0, 4, 2), (3, 1, 4, 2)) == [rectangle(0, 0, 7, 3)])
  }

  @Test func `rectangles apart or touching at a corner stay apart`() {
    #expect(coalesced((0, 0, 2, 1), (3, 0, 2, 1)).count == 2)
    #expect(coalesced((0, 0, 2, 1), (2, 1, 2, 1)).count == 2)
    #expect(coalesced((0, 0, 2, 1), (0, 1, 3, 1)).count == 2)
  }

  @Test func `a rectangle between two others joins them`() {
    #expect(coalesced((0, 0, 2, 1), (4, 0, 2, 1), (2, 0, 2, 1)) == [rectangle(0, 0, 6, 1)])
  }

  @Test func `empty rectangles are left out`() {
    #expect(coalesced((0, 0, 0, 1), (5, 5, 1, 1)) == [rectangle(5, 5, 1, 1)])
  }

  @Test func `a whole redraw takes over any rectangles`() {
    var update = Grid.UpdateResult.dirtyRectangles([rectangle(0, 0, 1, 1)])
    update.formUnion(.needsDisplay)
    update.formUnion(.dirtyRectangles([rectangle(0, 0, 1, 1)]))
    guard case .needsDisplay = update else {
      Issue.record("Expected needsDisplay, got \(update)")
      return
    }
    #expect(update.coalescedRectangles.isEmpty)
  }

  @Test func `scrolls add up only over the same rows`() {
    var scroll = Grid.ScrollUpdate(rectangle: rectangle(0, 1, 10, 5), rowsCount: 2)
    scroll.formUnion(.init(rectangle: rectangle(0, 1, 10, 5), rowsCount: -3))
    #expect(scroll == .init(rectangle: rectangle(0, 1, 10, 5), rowsCount: -1))
    scroll.formUnion(.init(rectangle: rectangle(0, 0, 10, 6), rowsCount: 1))
    #expect(scroll == .discontinuous)
    scroll.formUnion(.discontinuous)
    #expect(scroll == .discontinuous)
  }

  private func coalesced(_ rectangles: (Int, Int, Int, Int)...) -> [IntegerRectangle] {
    Grid.UpdateResult.dirtyRectangles(rectangles.map(rectangle)).coalescedRectangles
  }

  private func rectangle(_ column: Int, _ row: Int, _ columnsCount: Int, _ rowsCount: Int) -> IntegerRectangle {
    .init(origin: .init(column: column, row: row), size: .init(columnsCount: columnsCount, rowsCount: rowsCount))
  }
}
