// SPDX-License-Identifier: MIT

import CoreGraphics
import NimbCore
import NimbState
import Testing

/// Where State.walkingGridFrames puts each grid, and in which order.
@MainActor
struct GridFramesTests {
  private var harness = ReducerHarness()

  init() throws {
    try harness.redraw(
      Redraw.call("grid_resize", [1, 20, 10], [2, 8, 4], [3, 6, 2], [4, 6, 2], [5, 20, 10]),
      Redraw.call("win_pos", [2, Redraw.window(2), 1, 12, 8, 4]),
      Redraw.flush,
    )
  }

  @Test func `windows are placed on the outer grid, and grids without a place left out`() {
    let frames = frames()
    #expect(frames.map(\.id) == [1, 2])
    #expect(frames.map(\.cells) == [cells(0, 0, 20, 10), cells(12, 1, 8, 4)])
  }

  @Test mutating func `floats go above windows, in Neovim's order`() throws {
    try harness.redraw(
      Redraw.call("win_float_pos", float(grid: 3, index: 7, row: 2, column: 3), float(grid: 4, index: 5, row: 2, column: 4)),
      Redraw.flush,
    )
    #expect(frames().map(\.id) == [1, 2, 4, 3])
    #expect(frames().last?.cells == cells(3, 2, 6, 2))

    try harness.redraw(Redraw.call("win_hide", [3]), Redraw.flush)
    #expect(frames().map(\.id) == [1, 2, 4])
  }

  @Test mutating func `a float is cut at the edges of the screen`() throws {
    try harness.redraw(
      Redraw.call("msg_set_pos", [5, 7, true, "─", 200, 9]),
      Redraw.call("win_float_pos", float(grid: 3, index: 1, row: 0, column: 17), float(grid: 4, index: 2, row: 12, column: 0)),
      Redraw.flush,
    )
    let shown = Dictionary(uniqueKeysWithValues: frames().map { ($0.id, $0.cells) })
    #expect(shown[5] == cells(0, 7, 20, 3))
    #expect(shown[3] == cells(17, 0, 3, 2))
    #expect(shown[4]?.height == 0)
  }

  @Test mutating func `the mouse passes through a float that takes none`() throws {
    var mouseless = float(grid: 4, index: 5, row: 2, column: 4)
    mouseless[6] = false
    try harness.redraw(Redraw.call("win_float_pos", float(grid: 3, index: 7, row: 2, column: 3), mouseless), Redraw.flush)
    #expect(harness.state.grids[2]?.isFocusable == true)
    #expect(harness.state.grids[3]?.isFocusable == true)
    #expect(harness.state.grids[4]?.isFocusable == false)
  }

  @Test mutating func `a window may be smaller than its grid`() throws {
    try harness.redraw(Redraw.call("win_pos", [2, Redraw.window(2), 1, 12, 7, 3]), Redraw.flush)
    #expect(harness.state.grids[2]?.windowSizeOrSize == .init(columnsCount: 7, rowsCount: 3))
    #expect(harness.state.grids[3]?.windowSizeOrSize == .init(columnsCount: 6, rowsCount: 2))
  }

  private func frames() -> [(id: Grid.ID, cells: CGRect)] {
    let cellSize = harness.state.font.cellSize
    var frames = [(id: Grid.ID, cells: CGRect)]()
    harness.state.walkingGridFrames { id, frame, zPosition in
      #expect(zPosition == Double(frames.count))
      let cells = CGRect(
        x: (frame.minX / cellSize.width).rounded(),
        y: (frame.minY / cellSize.height).rounded(),
        width: (frame.width / cellSize.width).rounded(),
        height: (frame.height / cellSize.height).rounded(),
      )
      frames.append((id, cells))
    }
    return frames
  }

  private func cells(_ column: Int, _ row: Int, _ columnsCount: Int, _ rowsCount: Int) -> CGRect {
    .init(x: column, y: row, width: columnsCount, height: rowsCount)
  }

  private func float(grid: Int, index: Int, row: Int, column: Int) -> [Value] {
    [
      .integer(grid), Redraw.window(UInt8(grid)), "NW", 1, .float(0), .float(0), true,
      50, .integer(index), .integer(row), .integer(column),
    ]
  }
}
