// SPDX-License-Identifier: MIT

import CoreGraphics
import Foundation
import NimbCore
import NimbNeovim
import NimbRendering
import NimbState
import Testing

/// The outer grid has 20 columns and 10 rows, with window 2 in its upper right.
@MainActor
struct GridArrangementTests {
  private static let scale = 2.0

  private var harness = ReducerHarness()

  private var cellSize: CGSize {
    harness.state.font.cellSize
  }

  init() throws {
    try harness.redraw(
      Redraw.call("grid_resize", [1, 20, 10], [2, 8, 4], [3, 6, 2], [4, 6, 2], [5, 20, 10]),
      Redraw.call("win_pos", [2, Redraw.window(2), 1, 12, 8, 4]),
      Redraw.flush,
    )
  }

  @Test func `nothing is arranged without an outer grid`() {
    #expect(GridArrangement(state: State(font: Font()), backingScale: Self.scale) == nil)
  }

  @Test func `frames are measured from the bottom of the outer grid`() throws {
    let grids = try arrange().grids
    #expect(grids.map(\.id) == [1, 2])
    #expect(grids.map(\.frame) == [frame(column: 0, row: 0, 20, 10), frame(column: 12, row: 1, 8, 4)])
    #expect(grids[0].frame.origin == .zero)
  }

  @Test mutating func `floats go above windows, and messages are told apart`() throws {
    try harness.redraw(
      Redraw.call("win_float_pos", float(grid: 3, index: 7), float(grid: 4, index: 5)),
      Redraw.call("msg_set_pos", [5, 7, false, "─", 200, 9]),
      Redraw.call("cmdline_show", [[[0, "q", 0]], 1, ":", "", 0, 1, -1]),
      Redraw.flush,
    )
    let arrangement = try arrange()
    #expect(arrangement.order == [1, 2, 4, 3, 5])
    #expect(arrangement.floats == [4: .window, 3: .window, 5: .messages])
    #expect(GridArrangement(state: harness.state, rootGridID: Grid.CommandLineID, backingScale: Self.scale)?.order == [Grid.CommandLineID])
  }

  @Test mutating func `an external window is arranged by itself, with the floats that hang off it`() throws {
    try harness.redraw(
      Redraw.call("win_external_pos", [3, Redraw.window(3)]),
      Redraw.call("win_float_pos", [4, Redraw.window(4), "NW", 3, .float(0), .float(0), true, 50, 1, 0, 0]),
      Redraw.flush,
    )
    #expect(try arrange().order == [1, 2])

    let external = try #require(GridArrangement(state: harness.state, rootGridID: 3, backingScale: Self.scale))
    #expect(external.order == [3, 4])
    #expect(external.floats == [4: .window])
    #expect(external.grids[0].frame == .init(
      origin: .zero,
      size: .init(width: 6 * cellSize.width, height: 2 * cellSize.height),
    ).snappedToDevicePixels(scale: Self.scale))
    #expect(external.grids[1].frame == external.grids[0].frame)
    #expect(GridArrangement(state: harness.state, rootGridID: 9, backingScale: Self.scale) == nil)
  }

  @Test mutating func `a float past the edge of its external window is arranged by itself`() throws {
    try harness.redraw(
      Redraw.call("win_external_pos", [3, Redraw.window(3)]),
      Redraw.call("win_float_pos", [4, Redraw.window(0xFF), "NW", 3, .float(1), .float(2), false, 100, 1, 1, 2]),
      Redraw.flush,
    )
    #expect(try arrange().order == [1, 2])
    #expect(GridArrangement(state: harness.state, rootGridID: 3, backingScale: Self.scale)?.order == [3])

    let float = try #require(GridArrangement(state: harness.state, rootGridID: 4, backingScale: Self.scale))
    #expect(float.order == [4])
    #expect(float.floats.isEmpty)
    #expect(float.grids[0].frame.origin == .zero)
    #expect(float.grids[0].frame.width >= 6 * cellSize.width)
  }

  @Test mutating func `floats cover an image, except the one it is in and any below`() throws {
    try harness.redraw(
      Redraw.call("win_float_pos", float(grid: 3, index: 7), float(grid: 4, index: 5)),
      Redraw.flush,
    )
    let arrangement = try arrange()
    func covering(_ placement: NimbImage.Placement) -> [Grid.ID] {
      arrangement.grids(over: placement, in: harness.state).map(\.id)
    }
    func window(_ number: UInt8) -> References.Window {
      .init(data: .init([number]))
    }
    #expect(covering(.init()) == [4, 3])
    #expect(covering(.init(windowID: window(4))) == [3])
    #expect(covering(.init(windowID: window(3))).isEmpty)
    #expect(covering(.init(windowID: window(9))) == [4, 3])
    #expect(covering(.init(zIndex: 50)).isEmpty)
  }

  @Test mutating func `scrolled messages have a separator in the row above`() throws {
    try harness.redraw(Redraw.call("msg_set_pos", [5, 7, true, "─", 200, 9]), Redraw.flush)
    let messages = try #require(arrange().grids.last)
    let separator = try #require(messages.messageSeparator)
    #expect(messages.frame == frame(column: 0, row: 7, 20, 3))
    #expect(separator.character == "─")
    #expect(separator.frame.minY <= messages.frame.maxY && separator.frame.minY > messages.frame.maxY - 1 / Self.scale)
    #expect(separator.frame.width == messages.frame.width && separator.frame.height >= cellSize.height)

    try harness.redraw(Redraw.call("msg_set_pos", [5, 7, false, "─", 200, 9]), Redraw.flush)
    #expect(try arrange().grids.last?.messageSeparator == nil)
  }

  @Test func `the top left corner goes to the nearest pixel, the others outwards`() {
    let rect = CGRect(x: 10.3, y: 20.4, width: 5, height: 5.3)
    #expect(rect.snappedToDevicePixels(scale: 2) == .init(x: 10.5, y: 20, width: 5, height: 5.5))
    #expect(rect.snappedToDevicePixels(scale: 1) == .init(x: 10, y: 20, width: 6, height: 6))
    #expect(rect.snappedToDevicePixels(scale: 0) == rect)
  }

  private func arrange() throws -> GridArrangement {
    try #require(GridArrangement(state: harness.state, backingScale: Self.scale))
  }

  private func frame(column: Int, row: Int, _ columnsCount: Int, _ rowsCount: Int) -> CGRect {
    CGRect(
      x: Double(column) * cellSize.width,
      y: Double(10 - row - rowsCount) * cellSize.height,
      width: Double(columnsCount) * cellSize.width,
      height: Double(rowsCount) * cellSize.height,
    )
    .snappedToDevicePixels(scale: Self.scale)
  }

  private func float(grid: Int, index: Int) -> [Value] {
    [
      .integer(grid), Redraw.window(UInt8(grid)), "NW", 1, .float(0), .float(0), true,
      50, .integer(index), 2, 3,
    ]
  }
}
