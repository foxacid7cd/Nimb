// SPDX-License-Identifier: MIT

import Foundation
import NimbCore
import NimbNeovim
import NimbState
import Testing

@MainActor
struct ExtraCursorsTests {
  private static let windowID = References.Window(data: Data([5]))

  private var harness = ReducerHarness()

  private var cursors: [CursorDrawRun] {
    harness.state.grids[2]?.drawRuns.extraCursorDrawRuns ?? []
  }

  init() throws {
    try harness.redraw(
      Redraw.call("mode_info_set", [true, [
        ["cursor_shape": "block", "attr_id": 0],
        ["cursor_shape": "vertical", "cell_percentage": 25, "attr_id": 1, "attr_id_lm": 2],
      ]]),
      Redraw.call("mode_change", ["normal", 0]),
      Redraw.call("grid_resize", [1, 8, 4], [2, 8, 4]),
      Redraw.call("win_pos", [2, Redraw.window(5), 0, 0, 8, 4]),
      Redraw.line(grid: 2, row: 1, "abc"),
      Redraw.flush,
    )
  }

  @Test mutating func `they show in the grid of their window`() throws {
    let frame = try harness.frame(set([.init(column: 1, row: 1), .init(column: 0, row: 3)]))
    #expect(cursors.map(\.origin) == [.init(column: 1, row: 1), .init(column: 0, row: 3)])
    #expect(Array(frame.gridUpdates.keys) == [2])
    #expect(harness.apply(set([.init(column: 1, row: 1), .init(column: 0, row: 3)]))?.needFlush != true)

    _ = try harness.frame(set([]))
    #expect(cursors.isEmpty)
    harness.expectClean()
  }

  @Test mutating func `they take the shape of the main cursor and follow the text`() throws {
    harness.apply(set([.init(column: 1, row: 1)]))
    #expect(cursors.first?.style.cursorShape == .block)

    try harness.redraw(
      Redraw.call("mode_change", ["insert", 1]),
      Redraw.call("grid_cursor_goto", [2, 0, 0]),
      Redraw.line(grid: 2, row: 1, "xyz"),
      Redraw.flush,
    )
    let cursor = try #require(cursors.first)
    #expect(cursor.style.cursorShape == .vertical)
    guard case let .text(text, _, _) = cursor.parentDrawRun.rowPartContent else {
      Issue.record("Expected text under the cursor, got \(cursor.parentDrawRun.rowPartContent)")
      return
    }
    #expect(text == "xyz")
    harness.expectClean()
  }

  @Test mutating func `one past the edge shows once the grid has room`() throws {
    harness.apply(set([.init(column: 9, row: 1), .init(column: 0, row: 4)]))
    #expect(cursors.isEmpty)
    try harness.redraw(Redraw.call("grid_resize", [2, 10, 5]), Redraw.flush)
    #expect(cursors.count == 2)
    harness.expectClean()
  }

  @Test mutating func `they have the colors of MCursor`() throws {
    harness.apply(Actions.SetExtraCursors(value: .init(
      positions: [Self.windowID: [.init(column: 1, row: 1)]],
      foreground: 0x112233,
      background: 0x445566,
    )))
    let colors = try #require(cursors.first).colors(with: harness.state.appearance)
    #expect(colors.foreground == Color(rgb: 0x112233))
    #expect(colors.background == Color(rgb: 0x445566))
  }

  @Test mutating func `the cursor has its own highlight while lmap mappings apply`() throws {
    try harness.redraw(
      Redraw.call("mode_change", ["insert", 1]),
      Redraw.call("grid_cursor_goto", [2, 1, 1]),
      Redraw.flush,
    )
    func highlightID() -> Highlight.ID? {
      harness.state.grids[2]?.drawRuns.cursorDrawRun?.highlightID
    }
    #expect(highlightID() == 1)
    #expect(try harness.frame(Actions.SetLanguageMapping(isOn: true)).isCursorUpdated)
    #expect(highlightID() == 2)
    #expect(harness.apply(Actions.SetLanguageMapping(isOn: true))?.needFlush != true)
    _ = try harness.frame(Actions.SetLanguageMapping(isOn: false))
    #expect(highlightID() == 1)
    harness.expectClean()
  }

  private func set(_ positions: [IntegerPoint]) -> Actions.SetExtraCursors {
    .init(value: .init(positions: positions.isEmpty ? [:] : [Self.windowID: positions]))
  }
}
