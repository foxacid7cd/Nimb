// SPDX-License-Identifier: MIT

import NimbCore
import NimbState
import Testing

@MainActor
struct ApplyUIEventsTests {
  @Test func `grid_resize creates a blank grid`() throws {
    let harness = try harness(columns: 5, rows: 2)

    let grid = try #require(harness.state.outerGrid)
    #expect(grid.size == IntegerSize(columnsCount: 5, rowsCount: 2))
    #expect(grid.text == ["     ", "     "])
    harness.expectClean()
  }

  @Test func `grid_resize puts a new grid under the outer one`() throws {
    var harness = try harness()

    try harness.redraw(Redraw.call("grid_resize", [2, 3, 1]), Redraw.flush)

    #expect(harness.state.grids[2]?.size == IntegerSize(columnsCount: 3, rowsCount: 1))
    #expect(harness.state.gridsHierarchy.allNodes[2]?.parent == Grid.OuterID)
    harness.expectClean()
  }

  @Test func `grid_resize keeps the text that still fits`() throws {
    var harness = try harness(columns: 4, rows: 2)

    try harness.redraw(Redraw.line(row: 0, "abcd"), Redraw.line(row: 1, "efgh"), Redraw.flush)
    try harness.redraw(Redraw.call("grid_resize", [1, 2, 1]), Redraw.flush)

    #expect(harness.state.outerGrid?.text == ["ab"])
    harness.expectClean()
  }

  @Test func `grid_line writes text and highlights`() throws {
    var harness = try harness()

    try harness.redraw(Redraw.line(row: 1, column: 1, "hey", highlightID: 3), Redraw.flush)

    let grid = try #require(harness.state.outerGrid)
    #expect(grid.text == ["      ", " hey  ", "      "])
    #expect(grid.cell(column: 0, row: 1).highlightID == 0)
    #expect((1 ... 3).allSatisfy { grid.cell(column: $0, row: 1).highlightID == 3 })
    harness.expectClean()
  }

  @Test func `grid_line repeats cells and carries highlights over`() throws {
    var harness = try harness()

    try harness.redraw(
      Redraw.call("grid_line", [1, 0, 0, [["a", 5, 3], ["b"], ["c", 6]], false]),
      Redraw.flush,
    )

    let grid = try #require(harness.state.outerGrid)
    #expect(grid.text[0] == "aaabc ")
    #expect((0 ..< 5).map { grid.cell(column: $0, row: 0).highlightID } == [5, 5, 5, 5, 6])
    harness.expectClean()
  }

  @Test func `grid_line marks a wide character by the empty cell after it`() throws {
    var harness = try harness()

    try harness.redraw(Redraw.call("grid_line", [1, 0, 0, [["字", 0], [""], ["x"]], false]), Redraw.flush)

    let grid = try #require(harness.state.outerGrid)
    #expect(grid.cell(column: 0, row: 0).isDoubleWidth)
    #expect(!grid.cell(column: 1, row: 0).hasCharacter)
    #expect(grid.cell(column: 2, row: 0).character == "x")
    harness.expectClean()
  }

  @Test func `grid_line keeps a grapheme cluster in one cell`() throws {
    var harness = try harness()

    try harness.redraw(Redraw.call("grid_line", [1, 0, 0, [["e\u{301}", 0], ["x"]], false]), Redraw.flush)

    let grid = try #require(harness.state.outerGrid)
    #expect(grid.cell(column: 0, row: 0).character == "e\u{301}")
    #expect(grid.cell(column: 1, row: 0).character == "x")
    harness.expectClean()
  }

  @Test func `grid_line for a missing grid is an error`() throws {
    var harness = try harness()

    try harness.redraw(Redraw.line(grid: 7, row: 0, "x"), Redraw.flush)

    #expect(harness.errors.messages.count == 1)
  }

  @Test func `grid_clear blanks the grid`() throws {
    var harness = try harness(columns: 2, rows: 1)

    try harness.redraw(Redraw.line(row: 0, "ab"), Redraw.flush)
    try harness.redraw(Redraw.call("grid_clear", [1]), Redraw.flush)

    #expect(harness.state.outerGrid?.text == ["  "])
    harness.expectClean()
  }

  @Test func `grid_scroll moves rows up`() throws {
    var harness = try harness(columns: 1, rows: 3)
    try harness.redraw(Redraw.line(row: 0, "a"), Redraw.line(row: 1, "b"), Redraw.line(row: 2, "c"), Redraw.flush)

    let frame = try harness.frame(Redraw.call("grid_scroll", [1, 0, 3, 0, 1, 1, 0]), Redraw.flush)

    #expect(harness.state.outerGrid?.text.prefix(2) == ["b", "c"])
    #expect(frame.gridScrolls[1] == Grid.ScrollUpdate(
      rectangle: .init(origin: .init(column: 0, row: 0), size: .init(columnsCount: 1, rowsCount: 3)),
      rowsCount: 1,
    ))
    harness.expectClean()
  }

  @Test func `grid_scroll moves rows down`() throws {
    var harness = try harness(columns: 1, rows: 3)
    try harness.redraw(Redraw.line(row: 0, "a"), Redraw.line(row: 1, "b"), Redraw.line(row: 2, "c"), Redraw.flush)

    try harness.redraw(Redraw.call("grid_scroll", [1, 0, 3, 0, 1, -1, 0]), Redraw.flush)

    #expect(harness.state.outerGrid?.text.suffix(2) == ["a", "b"])
    harness.expectClean()
  }

  @Test func `grid_cursor_goto moves the cursor`() throws {
    var harness = try harness()

    let frame = try harness.frame(Redraw.call("grid_cursor_goto", [1, 2, 4]), Redraw.flush)

    #expect(harness.state.cursor?.gridID == 1)
    #expect(harness.state.cursor?.position == IntegerPoint(column: 4, row: 2))
    #expect(frame.isCursorUpdated)
    harness.expectClean()
  }

  @Test(arguments: [
    (row: 4, column: 2, columns: 10, rows: 3),
    (row: 1, column: 8, columns: 6, rows: 5),
    (row: 4, column: 8, columns: 6, rows: 3),
  ])
  func `grid_resize drops a cursor the grid no longer holds`(
    cursor: (row: Int, column: Int, columns: Int, rows: Int),
  ) throws {
    var harness = try harness(columns: 10, rows: 5)
    try harness.redraw(Redraw.call("grid_cursor_goto", [1, .integer(cursor.row), .integer(cursor.column)]), Redraw.flush)

    let frame = try harness.frame(Redraw.call("grid_resize", [1, .integer(cursor.columns), .integer(cursor.rows)]), Redraw.flush)

    #expect(harness.state.cursor == nil)
    #expect(frame.isCursorUpdated)
    harness.expectClean()
  }

  @Test func `grid_resize keeps a cursor the grid still holds`() throws {
    var harness = try harness(columns: 10, rows: 5)
    try harness.redraw(Redraw.call("grid_cursor_goto", [1, 2, 3]), Redraw.flush)

    try harness.redraw(Redraw.call("grid_resize", [1, 6, 3]), Redraw.flush)

    #expect(harness.state.cursor?.position == IntegerPoint(column: 3, row: 2))
    harness.expectClean()
  }

  @Test func `cursor shows the new text under it when it does not move`() throws {
    var harness = try harness()
    try harness.redraw(
      Redraw.call("mode_info_set", [true, [["cursor_shape": "block"]]]),
      Redraw.call("mode_change", ["normal", 0]),
      Redraw.line(row: 0, "abc"),
      Redraw.call("grid_cursor_goto", [1, 0, 1]),
      Redraw.flush,
    )

    try harness.redraw(Redraw.line(row: 0, "ac "), Redraw.flush)

    let parent = try #require(harness.state.outerGrid?.drawRuns.cursorDrawRun?.parentDrawRun)
    guard case let .text(text, _, _) = parent.rowPartContent else {
      Issue.record("Expected text under the cursor, got \(parent.rowPartContent)")
      return
    }
    #expect(text == "ac")
    harness.expectClean()
  }

  @Test func `grid_destroy removes the grid`() throws {
    var harness = try harness()
    try harness.redraw(Redraw.call("grid_resize", [2, 3, 1]), Redraw.flush)

    let frame = try harness.frame(Redraw.call("grid_destroy", [2]), Redraw.flush)

    #expect(harness.state.grids[2] == nil)
    #expect(harness.state.gridsHierarchy.allNodes[2] == nil)
    #expect(frame.destroyedGridIDs == [2])
    harness.expectClean()
  }

  @Test func `default_colors_set updates the appearance once`() throws {
    var harness = try harness()
    let colors = Redraw.call("default_colors_set", [0xFFFFFF, 0x000000, 0xFF0000, 0, 0])

    let first = try harness.frame(colors, Redraw.flush)
    let second = try harness.frame(colors, Redraw.flush)

    #expect(harness.state.appearance.defaultForegroundColor == Color(rgb: 0xFFFFFF))
    #expect(harness.state.appearance.defaultBackgroundColor == Color(rgb: 0x000000))
    #expect(harness.state.appearance.defaultSpecialColor == Color(rgb: 0xFF0000))
    #expect(first.isAppearanceUpdated)
    #expect(!second.isAppearanceUpdated)
    harness.expectClean()
  }

  @Test func `hl_attr_define defines a highlight`() throws {
    var harness = try harness()

    let frame = try harness.frame(
      Redraw.call("hl_attr_define", [
        3,
        ["foreground": 0x112233, "background": 0x445566, "bold": true, "italic": true, "undercurl": true, "blend": 20],
        [:],
        [],
      ]),
      Redraw.flush,
    )

    let highlight = try #require(harness.state.appearance.highlights[3])
    #expect(highlight.foregroundColor == Color(rgb: 0x112233))
    #expect(highlight.backgroundColor == Color(rgb: 0x445566))
    #expect(highlight.isBold)
    #expect(highlight.isItalic)
    #expect(!highlight.isReverse)
    #expect(highlight.decorations.isUndercurl)
    #expect(!highlight.decorations.isUnderline)
    #expect(highlight.blend == 20)
    #expect(frame.isHighlightsUpdated)
    harness.expectClean()
  }

  @Test func `hl_attr_define tells the background of the cursor line from the ones around it`() throws {
    var harness = try harness()
    let item = { (id: Int, name: Value) -> Value in ["kind": "ui", "ui_name": name, "hi_name": name, "id": .integer(id)] }
    let (normal, cursorLine, search) = (item(1, "Normal"), item(2, "CursorLine"), item(3, "Search"))
    let number = item(4, "CursorLineNr")

    try harness.redraw(
      Redraw.call(
        "hl_attr_define",
        [1, ["background": 0x111111], [:], [normal]],
        [2, ["background": 0x222222], [:], [cursorLine]],
        [3, ["background": 0x333333], [:], [search]],
        [4, ["background": 0x444444], [:], [number]],
        [5, ["background": 0x555555], [:], []],
        [6, ["background": 0x222222], [:], [normal, cursorLine]],
        [7, ["background": 0x333333], [:], [normal, cursorLine, search]],
      ),
      Redraw.call("hl_group_set", ["LineNr", 5]),
      Redraw.flush,
    )

    let appearance = harness.state.appearance
    func colors(_ id: Highlight.ID) -> [Color]? {
      appearance.cursorLineBackground(for: id).map { [$0.color, $0.under] }
    }
    #expect(colors(1) == nil && colors(3) == nil)
    #expect(colors(2) == [Color(rgb: 0x222222), appearance.defaultBackgroundColor])
    #expect(colors(4) == [Color(rgb: 0x444444), Color(rgb: 0x555555)])
    #expect(colors(6) == [Color(rgb: 0x222222), Color(rgb: 0x111111)])
    #expect(colors(7) == [Color(rgb: 0x222222), Color(rgb: 0x111111)])
    harness.expectClean()
  }

  @Test func `hl_attr_define carries the link of the text`() throws {
    var harness = try harness()

    try harness.redraw(
      Redraw.call("hl_attr_define", [3, ["url": "https://example.com"], [:], []]),
      Redraw.flush,
    )

    #expect(harness.state.appearance.highlights[3]?.url == "https://example.com")
    harness.expectClean()
  }

  @Test func `hl_attr_define reports an unknown attribute`() throws {
    var harness = try harness()

    try harness.redraw(Redraw.call("hl_attr_define", [3, ["sparkle": true], [:], []]), Redraw.flush)

    #expect(harness.errors.messages.count == 1)
    #expect(harness.state.appearance.highlights[3] != nil)
  }

  @Test(arguments: ["altfont", "nocombine", "standout"])
  func `hl_attr_define skips attributes Nimb does not draw`(attribute: String) throws {
    var harness = try harness()

    try harness.redraw(
      Redraw.call("hl_attr_define", [3, [.string(attribute): true, "bold": true], [:], []]),
      Redraw.flush,
    )

    #expect(harness.state.appearance.highlights[3]?.isBold == true)
    harness.expectClean()
  }

  @Test func `hl_attr_define replaces the previous definition`() throws {
    var harness = try harness()

    try harness.redraw(Redraw.call("hl_attr_define", [3, ["foreground": 0x112233, "bold": true], [:], []]), Redraw.flush)
    try harness.redraw(Redraw.call("hl_attr_define", [3, ["italic": true, "nocombine": true], [:], []]), Redraw.flush)

    let highlight = try #require(harness.state.appearance.highlights[3])
    #expect(highlight.isItalic)
    #expect(!highlight.isBold)
    #expect(highlight.foregroundColor == nil)
    harness.expectClean()
  }

  @Test func `mode_change sets the mode`() throws {
    var harness = try harness()

    let frame = try harness.frame(Redraw.call("mode_change", ["insert", 1]), Redraw.flush)

    #expect(harness.state.mode?.name == "insert")
    #expect(harness.state.mode?.cursorStyleIndex == 1)
    #expect(frame.isModeUpdated)
    harness.expectClean()
  }

  @Test func `set_title sets the title`() throws {
    var harness = try harness()

    try harness.redraw(Redraw.call("set_title", ["main.swift - Nimb"]), Redraw.flush)

    #expect(harness.state.title == "main.swift - Nimb")
    harness.expectClean()
  }

  @Test func `busy and mouse events toggle their flags`() throws {
    var harness = try harness()

    try harness.redraw(Redraw.call("busy_start", []), Redraw.call("mouse_off", []), Redraw.flush)
    #expect(harness.state.isBusy)
    #expect(!harness.state.isMouseOn)
    #expect(!harness.state.isMouseUserInteractionEnabled)

    try harness.redraw(Redraw.call("busy_stop", []), Redraw.call("mouse_on", []), Redraw.flush)
    #expect(!harness.state.isBusy)
    #expect(harness.state.isMouseOn)
    #expect(harness.state.isMouseUserInteractionEnabled)

    let frame = try harness.frame(Redraw.call("busy_start", []), Redraw.flush)
    #expect(frame.isMouseUserInteractionEnabledUpdated)
    #expect(!harness.state.isMouseUserInteractionEnabled)
    harness.expectClean()
  }

  @Test func `option_set records options in order`() throws {
    var harness = try harness()

    try harness.redraw(
      Redraw.call("option_set", ["guifont", "Menlo:h12"], ["mousehide", true]),
      Redraw.flush,
    )

    #expect(Array(harness.state.rawOptions.keys) == ["guifont", "mousehide"])
    #expect(harness.state.rawOptions["guifont"] == "Menlo:h12")
    harness.expectClean()
  }

  private func harness(columns: Int = 6, rows: Int = 3) throws -> ReducerHarness {
    var harness = ReducerHarness()
    try harness.redraw(Redraw.call("grid_resize", [1, .integer(columns), .integer(rows)]), Redraw.flush)
    return harness
  }
}
