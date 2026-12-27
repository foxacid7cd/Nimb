// SPDX-License-Identifier: MIT

import NimbCore
import NimbState
import Testing

/// A window of 3 rows over its status line and the command line's row.
@MainActor
struct OuterGridMarginsTests {
  private static let statusLine = Color(rgb: 0xFF0000)
  private static let segment = Color(rgb: 0x00FF00)

  private var harness = ReducerHarness()

  init() throws {
    try harness.redraw(
      Redraw.call("default_colors_set", [0xFFFFFF, 0x000080, 0x00FF00, 0, 0]),
      Redraw.call("hl_attr_define", [1, ["background": 0xFF0000], [:], []], [2, ["foreground": 0x00FF00, "reverse": true], [:], []]),
      Redraw.call("grid_resize", [1, 6, 5], [2, 6, 3]),
      Redraw.call("win_pos", [2, Redraw.window(2), 0, 0, 6, 3]),
      Redraw.line(row: 0, "      ", highlightID: 1),
      Redraw.line(row: 3, "ab", highlightID: 2),
      Redraw.line(row: 3, column: 2, "    ", highlightID: 1),
      Redraw.flush,
    )
  }

  @Test func `a status line goes on to the sides, and a window over the grid does not`() {
    let margins = OuterGridMargins(state: harness.state)
    #expect(margins.left == [.init(range: 3 ..< 4, color: Self.segment)])
    #expect(margins.right == [.init(range: 3 ..< 4, color: Self.statusLine)])
    #expect(margins.bottom.isEmpty)
  }

  @Test mutating func `the last row goes on down in its colours`() throws {
    try harness.redraw(
      Redraw.line(row: 4, "ab", highlightID: 2),
      Redraw.line(row: 4, column: 2, "    ", highlightID: 1),
      Redraw.flush,
    )
    let margins = OuterGridMargins(state: harness.state)
    #expect(margins.bottom == [.init(range: 0 ..< 2, color: Self.segment), .init(range: 2 ..< 6, color: Self.statusLine)])
    #expect(margins.left == [.init(range: 3 ..< 5, color: Self.segment)])
  }

  @Test func `nothing goes on without a grid`() {
    #expect(OuterGridMargins(state: State(font: Font())) == .init(state: State(font: Font())))
    #expect(OuterGridMargins(state: State(font: Font())).left.isEmpty)
  }
}
