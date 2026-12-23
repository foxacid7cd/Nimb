// SPDX-License-Identifier: MIT

import NimbCore
import NimbNeovim
import NimbState
import Testing

@MainActor
struct CommandLineTests {
  @Test func `the command line shows in a grid of its own, with the cursor`() throws {
    var harness = try harness()

    try harness.redraw(show("echo 1", at: 4), Redraw.flush)

    let grid = try #require(harness.state.grids[Grid.CommandLineID])
    #expect(!grid.isHidden)
    #expect(grid.text.map(trimmed) == ["", "  :echo 1", ""])
    #expect(grid.floatingWindow?.screenRow == 4)
    #expect(grid.floatingWindow?.isFocusable == false)
    #expect(harness.state.cursor == .init(gridID: Grid.CommandLineID, position: .init(column: 7, row: 1)))
    #expect(harness.state.commandLinePosition == .init(column: 2, row: 7))
    harness.expectClean()
  }

  @Test func `hiding the command line gives the cursor back where Neovim last put it`() throws {
    var harness = try harness()
    try harness.redraw(show("q", at: 1), Redraw.flush)

    try harness.redraw(Redraw.call("grid_cursor_goto", [1, 5, 6]), Redraw.flush)
    #expect(harness.state.cursor?.gridID == Grid.CommandLineID)

    try harness.redraw(Redraw.call("cmdline_hide", [1, false]), Redraw.flush)
    #expect(harness.state.grids[Grid.CommandLineID]?.isHidden == true)
    #expect(harness.state.cursor == .init(gridID: 1, position: .init(column: 6, row: 5)))
    harness.expectClean()
  }

  @Test func `the cursor offset counts bytes, and wide characters take two cells`() throws {
    var harness = try harness()

    try harness.redraw(show("あいb", at: 6), Redraw.flush)

    let grid = try #require(harness.state.grids[Grid.CommandLineID])
    #expect(trimmed(grid.text[1]) == "  :あいb")
    #expect(grid.cell(column: 3, row: 1).isDoubleWidth)
    #expect(harness.state.cursor?.position == .init(column: 7, row: 1))
    harness.expectClean()
  }

  @Test func `long lines wrap, and the cursor past the end gets a row`() throws {
    var harness = try harness()

    try harness.redraw(show(String(repeating: "x", count: 35), at: 35), Redraw.flush)

    let grid = try #require(harness.state.grids[Grid.CommandLineID])
    #expect(grid.text.map(trimmed) == ["", "  :" + String(repeating: "x", count: 35), "", ""])
    #expect(harness.state.cursor?.position == .init(column: 2, row: 2))
    #expect(harness.state.commandLinePosition?.row == 8)
    harness.expectClean()
  }

  @Test func `a pending key, a prompt, a nested line and a block all show`() throws {
    var harness = try harness()

    try harness.redraw(show("ab", at: 1), Redraw.call("cmdline_special_char", ["^", true, 1]), Redraw.flush)
    #expect(try text(harness) == ["  :a^b"])

    try harness.redraw(show("1", at: 1, firstCharacter: "=", level: 2), Redraw.flush)
    #expect(try text(harness) == ["  :a^b", "  =1"])
    #expect(harness.state.cursor?.position == .init(column: 4, row: 2))

    try harness.redraw(
      Redraw.call("cmdline_hide", [2, false], [1, false]),
      Redraw.call("cmdline_block_show", [[[[0, "if 1", 0]]]]),
      Redraw.call("cmdline_block_append", [[[0, "  echo", 0]]]),
      show("\u{1B}", at: 1, indent: 2),
      Redraw.flush,
    )
    #expect(try text(harness) == ["  :if 1", "  :  echo", "  :  ^["])

    try harness.redraw(
      Redraw.call("cmdline_hide", [1, false]),
      Redraw.call("cmdline_block_hide", []),
      show("", at: 0, firstCharacter: "", prompt: "Name: "),
      Redraw.flush,
    )
    #expect(try text(harness) == ["  Name:"])
    #expect(harness.state.cursor?.position == .init(column: 8, row: 1))
    harness.expectClean()
  }

  @Test func `a prompt takes in the question Neovim printed as a message, and gives it back`() throws {
    var harness = try harness()
    try harness.redraw(
      Redraw.call("grid_resize", [3, 40, 20]),
      Redraw.call("msg_set_pos", [3, 16, true, " ", 200, 1]),
      Redraw.call("grid_line", [3, 1, 0, [["O", 0], ["n"], ["e"]], false], [3, 2, 0, [["T", 0], ["w"], ["o"]], false]),
      Redraw.flush,
    )
    #expect(harness.state.grids[3]?.isHidden == false)

    try harness.redraw(show("", at: 0, firstCharacter: "", prompt: "[Y]es, (N)o: "), Redraw.flush)
    #expect(try text(harness) == ["  One", "  Two", "  [Y]es, (N)o:"])
    #expect(harness.state.cursor?.position == .init(column: 15, row: 3))
    #expect(harness.state.grids[3]?.isHidden == true)

    try harness.redraw(Redraw.call("cmdline_hide", [1, false]), Redraw.flush)
    #expect(harness.state.grids[3]?.isHidden == false)

    try harness.redraw(show("q", at: 1), Redraw.flush)
    #expect(try text(harness) == ["  :q"])
    #expect(harness.state.grids[3]?.isHidden == false)
    harness.expectClean()
  }

  @Test func `a prompt leaves alone messages that are not its question`() throws {
    var harness = try harness()
    try harness.redraw(
      Redraw.call("grid_resize", [3, 40, 20]),
      Redraw.call("msg_set_pos", [3, 18, true, " ", 200, 1]),
      Redraw.call("grid_line", [3, 0, 0, [["a", 0]], false], [3, 1, 0, [["b", 0]], false]),
      show("", at: 0, firstCharacter: "", prompt: "Name: "),
      Redraw.flush,
    )
    #expect(try text(harness) == ["  Name:"])
    #expect(harness.state.grids[3]?.isHidden == false)
    harness.expectClean()
  }

  @Test func `a question too long for the panel stays where Neovim printed it`() throws {
    var harness = try harness()
    try harness.redraw(
      Redraw.call("grid_resize", [3, 40, 20]),
      Redraw.call("msg_set_pos", [3, 4, true, " ", 200, 1]),
      Redraw.call("grid_line", [3, 0, 0, [["a", 0]], false], [3, 14, 0, [["b", 0]], false]),
      show("", at: 0, firstCharacter: "", prompt: "Pick: "),
      Redraw.flush,
    )
    #expect(try text(harness) == ["  Pick:"])
    #expect(harness.state.grids[3]?.isHidden == false)
    harness.expectClean()
  }

  @Test func `the cursor moves within the line shown`() throws {
    var harness = try harness()
    try harness.redraw(show("echo", at: 4), Redraw.flush)

    try harness.redraw(Redraw.call("cmdline_pos", [1, 1]), Redraw.flush)

    #expect(harness.state.cursor?.position == .init(column: 4, row: 1))
    harness.expectClean()
  }

  @Test func `control characters show the way Neovim shows them`() throws {
    var harness = try harness()
    try harness.redraw(show("a\nb\tc\u{7F}\u{85}", at: 0), Redraw.flush)
    #expect(try text(harness) == ["  :a^@b^Ic^?<85>"])
    harness.expectClean()
  }

  @Test func `a malformed line is an error, and the next one shows`() throws {
    var harness = try harness()
    try harness.redraw(
      Redraw.call("cmdline_show", [[["no highlight"]], 0, ":", "", 0, 1, -1]),
      Redraw.call("cmdline_block_show", [["no chunks"]]),
      Redraw.flush,
    )
    #expect(harness.errors.messages.count == 2)

    try harness.redraw(show("q", at: 1), Redraw.flush)
    #expect(try text(harness) == ["  :q"])
  }

  @Test func `completions list below the command line, keeping the selected one in view`() throws {
    var harness = try harness()
    let items = (0 ..< 30).map { Value.string("item\($0)") }

    try harness.redraw(
      show("item20", at: 6),
      Redraw.call("wildmenu_show", [.array(items)]),
      Redraw.call("wildmenu_select", [20]),
      Redraw.flush,
    )

    let grid = try #require(harness.state.grids[Grid.CompletionsID])
    #expect(grid.floatingWindow?.screenRow == 7)
    #expect(grid.floatingWindow?.screenColumn == 2)
    #expect(grid.rowsCount == 10)
    #expect(grid.text.contains(" item20 "))

    try harness.redraw(Redraw.call("wildmenu_hide", []), Redraw.flush)
    #expect(harness.state.grids[Grid.CompletionsID]?.isHidden == true)
    #expect(harness.state.grids[Grid.CommandLineID]?.isHidden == false)
    harness.expectClean()
  }

  @Test func `the command line goes once Neovim draws it again`() throws {
    var harness = try harness()
    try harness.redraw(show("q", at: 1), Redraw.flush)

    try harness.redraw(Redraw.call("option_set", ["ext_cmdline", false]), Redraw.flush)

    #expect(harness.state.grids[Grid.CommandLineID]?.isHidden == true)
    #expect(harness.state.cursor?.gridID == 1)
    harness.expectClean()
  }

  private func harness() throws -> ReducerHarness {
    var harness = ReducerHarness()
    try harness.redraw(
      Redraw.call("grid_resize", [1, 40, 20]),
      Redraw.call("mode_info_set", [true, [["cursor_shape": "block", "cell_percentage": 0, "attr_id": 0]]]),
      Redraw.call("mode_change", ["normal", 0]),
      Redraw.call("grid_cursor_goto", [1, 2, 3]),
      Redraw.flush,
    )
    return harness
  }

  private func show(
    _ text: String,
    at position: Int,
    firstCharacter: String = ":",
    prompt: String = "",
    indent: Int = 0,
    level: Int = 1,
  )
  -> Value {
    Redraw.call("cmdline_show", [
      [[0, .string(text), 0]], .integer(position), .string(firstCharacter), .string(prompt),
      .integer(indent), .integer(level), -1,
    ])
  }

  private func text(_ harness: ReducerHarness) throws -> [String] {
    try #require(harness.state.grids[Grid.CommandLineID]).text.dropFirst().dropLast().map(trimmed)
  }

  private func trimmed(_ text: String) -> String {
    String(text.reversed().drop { $0 == " " }.reversed())
  }
}
