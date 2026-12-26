// SPDX-License-Identifier: MIT

import Foundation
import NimbCore
import NimbNeovim
import NimbState
import Testing

/// Window 2 has ten columns and five rows, from column 2 and row 1 of the outer grid.
@MainActor
struct GridHitsTests {
  private static let window = References.Window(data: Data([2]))

  private var harness = ReducerHarness()

  init() throws {
    try harness.redraw(
      Redraw.call("grid_resize", [1, 20, 10], [2, 10, 5], [3, 6, 2], [4, 6, 2]),
      Redraw.call("win_pos", [2, Redraw.window(2), 1, 2, 10, 5]),
      Redraw.flush,
    )
  }

  @Test mutating func `text leaves out the winbar, the border and the gutter`() throws {
    try harness.redraw(Redraw.call("win_viewport_margins", [2, Redraw.window(2), 1, 0, 0, 2]), Redraw.flush)
    for cell in [(3, 1), (7, 4)] {
      #expect(windowOfText(column: cell.0, row: cell.1, textOffset: 3) == Self.window)
    }
    for cell in [(2, 1), (3, 0), (8, 4), (3, 5), (-1, 1)] {
      #expect(windowOfText(column: cell.0, row: cell.1, textOffset: 3) == nil)
    }
    #expect(windowOfText(column: 0, row: 1, textOffset: nil) == Self.window)
  }

  @Test mutating func `a float has text, the popup menu and the outer grid none`() throws {
    try harness.redraw(
      Redraw.call("win_float_pos", float(grid: 3, window: 3), float(grid: 4, window: 0xFF)),
      Redraw.flush,
    )
    #expect(windowOfText(column: 0, row: 0, in: 3) == .init(data: Data([3])))
    #expect(windowOfText(column: 0, row: 0, in: 4) == nil)
    #expect(windowOfText(column: 0, row: 0, in: 1) == nil)
    #expect(windowOfText(column: 0, row: 0, in: 9) == nil)
  }

  @Test mutating func `a separator is right of a window, its status line below`() throws {
    #expect(edge(column: 12, row: 1) == .separator)
    #expect(edge(column: 12, row: 5) == .separator)
    #expect(edge(column: 2, row: 6) == .statusLine)
    #expect(edge(column: 11, row: 6) == .statusLine)
    for cell in [(12, 0), (12, 6), (1, 6), (5, 3)] {
      #expect(edge(column: cell.0, row: cell.1) == nil)
    }

    try harness.redraw(Redraw.call("win_hide", [2]), Redraw.flush)
    #expect(edge(column: 12, row: 1) == nil)
  }

  @Test mutating func `the pointer focuses windows only with mousefocus, and not while a command is typed`() throws {
    try harness.redraw(
      Redraw.call("win_float_pos", float(grid: 3, window: 3), float(grid: 4, window: 0xFF)),
      Redraw.call("mode_change", ["normal", 0]),
      Redraw.flush,
    )
    #expect(harness.state.windowFocusedByPointer(inGridWithID: 2) == nil)

    try harness.redraw(Redraw.call("option_set", ["mousefocus", true]), Redraw.flush)
    #expect(harness.state.windowFocusedByPointer(inGridWithID: 2) == Self.window)
    #expect(harness.state.windowFocusedByPointer(inGridWithID: 3) == .init(data: Data([3])))
    #expect(harness.state.windowFocusedByPointer(inGridWithID: 4) == nil)
    #expect(harness.state.windowFocusedByPointer(inGridWithID: 1) == nil)

    for mode in ["cmdline_normal", "operator"] {
      try harness.redraw(Redraw.call("mode_change", [.string(mode), 0]), Redraw.flush)
      #expect(harness.state.windowFocusedByPointer(inGridWithID: 2) == nil)
    }
  }

  @Test mutating func `the pointer hides while typing unless mousehide is off`() throws {
    #expect(harness.state.hidesPointerWhileTyping)
    try harness.redraw(Redraw.call("option_set", ["mousehide", false]), Redraw.flush)
    #expect(!harness.state.hidesPointerWhileTyping)
  }

  private func windowOfText(column: Int, row: Int, in gridID: Grid.ID = 2, textOffset: Int? = 0) -> References.Window? {
    harness.state.windowOfText(at: .init(column: column, row: row), inGridWithID: gridID) { _ in textOffset }
  }

  private func edge(column: Int, row: Int) -> WindowEdge? {
    harness.state.windowEdge(at: .init(column: column, row: row))
  }

  private func float(grid: Int, window: UInt8) -> [Value] {
    [.integer(grid), Redraw.window(window), "NW", 1, .float(0), .float(0), true, 50, 1, 0, 0]
  }
}
