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
    #expect(grid.text.map(trimmed) == [":echo 1"])
    #expect(grid.floatingWindow?.isFocusable == false)
    #expect(harness.state.cursor == .init(gridID: Grid.CommandLineID, position: .init(column: 5, row: 0)))
    #expect(harness.state.commandLinePanel == .init())
    // Four rows of the grid, then the panel's own height.
    let height = harness.state.font.cellHeight + 27
    #expect(harness.state.commandLinePosition?.row == 4 + Int((height / harness.state.font.cellHeight).rounded(.up)))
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
    #expect(trimmed(grid.text[0]) == ":あいb")
    #expect(grid.cell(column: 1, row: 0).isDoubleWidth)
    #expect(harness.state.cursor?.position == .init(column: 5, row: 0))
    harness.expectClean()
  }

  @Test func `long lines wrap, and the cursor past the end gets a row`() throws {
    var harness = try harness()

    try harness.redraw(show("q", at: 1), Redraw.flush)
    let columnsCount = try #require(harness.state.grids[Grid.CommandLineID]).columnsCount
    let row = try #require(harness.state.commandLinePosition).row

    let line = String(repeating: "x", count: columnsCount - 1)
    try harness.redraw(show(line, at: columnsCount - 1), Redraw.flush)

    #expect(try text(harness) == [":" + line, ""])
    #expect(harness.state.cursor?.position == .init(column: 0, row: 1))
    #expect(harness.state.commandLinePosition?.row == row + 1)
    harness.expectClean()
  }

  @Test func `a pending key, a prompt, a nested line and a block all show`() throws {
    var harness = try harness()

    try harness.redraw(show("ab", at: 1), Redraw.call("cmdline_special_char", ["^", true, 1]), Redraw.flush)
    #expect(try text(harness) == [":a^b"])

    try harness.redraw(show("1", at: 1, firstCharacter: "=", level: 2), Redraw.flush)
    #expect(try text(harness) == [":a^b", "=1"])
    #expect(harness.state.cursor?.position == .init(column: 2, row: 1))

    try harness.redraw(
      Redraw.call("cmdline_hide", [2, false], [1, false]),
      Redraw.call("cmdline_block_show", [[[[0, "if 1", 0]]]]),
      Redraw.call("cmdline_block_append", [[[0, "  echo", 0]]]),
      show("\u{1B}", at: 1, indent: 2),
      Redraw.flush,
    )
    #expect(try text(harness) == [":if 1", ":  echo", ":  ^["])

    try harness.redraw(
      Redraw.call("cmdline_hide", [1, false]),
      Redraw.call("cmdline_block_hide", []),
      show("", at: 0, firstCharacter: "", prompt: "Name: "),
      Redraw.flush,
    )
    #expect(try text(harness) == ["Name:"])
    #expect(harness.state.cursor?.position == .init(column: 6, row: 0))
    harness.expectClean()
  }

  @Test func `a prompt shows below its question, also when Neovim asks again`() throws {
    var harness = try harness()
    let prompt = "Pick: "
    try harness.redraw(ask("One\nTwo"), Redraw.flush)
    #expect(harness.state.commandLinePanel == nil)
    #expect(harness.state.messageCards == nil)

    try harness.redraw(show("", at: 0, firstCharacter: "", prompt: prompt), Redraw.flush)
    #expect(try text(harness) == ["One", "Two", "Pick:"])
    #expect(harness.state.cursor?.position == .init(column: 6, row: 2))

    try harness.redraw(Redraw.call("cmdline_hide", [1, false]), Redraw.flush)
    #expect(harness.state.grids[Grid.CommandLineID]?.isHidden == true)
    try harness.redraw(show("", at: 0, firstCharacter: "", prompt: prompt), Redraw.flush)
    #expect(try text(harness) == ["One", "Two", "Pick:"])
    harness.expectClean()
  }

  @Test func `a prompt that lists its answers is a question with buttons`() throws {
    var harness = try harness()
    try harness.redraw(
      ask("Save changes?"),
      show("", at: 0, firstCharacter: "", prompt: "[Y]es, (N)o, Save (A)ll: "),
      Redraw.flush,
    )

    let question = try #require(harness.state.commandLinePanel?.question)
    #expect(question.title == "Save changes?")
    #expect(question.options == [
      .init(label: "Yes", key: "y", isDefault: true),
      .init(label: "No", key: "n", isDefault: false),
      .init(label: "Save All", key: "a", isDefault: false),
    ])
    #expect(harness.state.grids[Grid.CommandLineID] == nil)
    #expect(harness.state.cursor?.gridID == 1)

    try harness.redraw(
      ask("One\nTwo"),
      Redraw.call("cmdline_hide", [1, false]),
      show("", at: 0, firstCharacter: "", prompt: "[O]K: "),
      Redraw.flush,
    )
    #expect(harness.state.commandLinePanel?.question?.title == nil)
    #expect(harness.state.commandLinePanel?.question?.rows.map { $0.map(\.text) } == [["One"], ["Two"]])

    try harness.redraw(Redraw.call("cmdline_hide", [1, false]), Redraw.flush)
    #expect(harness.state.commandLinePanel == nil)
    harness.expectClean()
  }

  @Test func `a question goes with its prompt, not with the next one`() throws {
    var harness = try harness()
    try harness.redraw(ask("One"), show("", at: 0, firstCharacter: "", prompt: "[Y]es: "), Redraw.flush)

    try harness.redraw(
      Redraw.call("cmdline_hide", [1, false]),
      show("", at: 0, firstCharacter: "", prompt: "Name: "),
      Redraw.flush,
    )
    #expect(harness.state.commandLinePanel?.question == nil)
    #expect(try text(harness) == ["Name:"])

    try harness.redraw(
      ask("Two"),
      Redraw.call("cmdline_hide", [1, false]),
      show("q", at: 1),
      Redraw.flush,
    )
    #expect(try text(harness) == [":q"])
    try harness.redraw(show("", at: 0, firstCharacter: "", prompt: "[Y]es: "), Redraw.flush)
    #expect(try text(harness) == ["[Y]es:"])
    harness.expectClean()
  }

  @Test func `a question too long for the window pages`() throws {
    var harness = try harness()
    let choices = (1 ... 40).map { "choice \($0)" }.joined(separator: "\n")
    try harness.redraw(ask(choices), show("", at: 0, firstCharacter: "", prompt: "Pick: "), Redraw.flush)

    var shown = try text(harness)
    #expect(harness.state.isQuestionScrollable)
    #expect(shown.count == 18)
    #expect(shown[0] == "[+24] Page Up")
    #expect(shown.suffix(2) == ["choice 40", "Pick:"])

    harness.apply(Actions.ScrollQuestion(isBackwards: true))
    shown = try text(harness)
    #expect(shown[0] == "[+8] Page Up")
    #expect(shown.last == "choice 25")
    #expect(harness.state.cursor?.gridID == 1)

    harness.apply(Actions.ScrollQuestion(isBackwards: true))
    #expect(try text(harness).first == "choice 1")

    for _ in 0 ..< 3 {
      harness.apply(Actions.ScrollQuestion(isBackwards: false))
    }
    #expect(try text(harness).last == "Pick:")
    #expect(harness.state.cursor?.gridID == Grid.CommandLineID)
    harness.expectClean()
  }

  @Test func `the cursor moves within the line shown`() throws {
    var harness = try harness()
    try harness.redraw(show("echo", at: 4), Redraw.flush)

    try harness.redraw(Redraw.call("cmdline_pos", [1, 1]), Redraw.flush)

    #expect(harness.state.cursor?.position == .init(column: 2, row: 0))
    harness.expectClean()
  }

  @Test func `typing leaves the panel in place, and a font moves it`() throws {
    var harness = try harness()
    try harness.redraw(show("e", at: 1), Redraw.flush)
    let typed = try harness.frame(show("ec", at: 2), Redraw.flush)
    #expect(!typed.updatedLayoutGridIDs.contains(Grid.CommandLineID))

    let position = harness.state.commandLinePosition
    let size = harness.state.grids[Grid.CommandLineID]?.size
    let larger = try harness.frame(Actions.SetFont(value: .init(.monospacedSystemFont(ofSize: 40, weight: .regular))))
    #expect(larger.updatedLayoutGridIDs.contains(Grid.CommandLineID))
    #expect(harness.state.grids[Grid.CommandLineID]?.size != size)
    #expect(harness.state.commandLinePosition != position)
    harness.expectClean()
  }

  @Test func `control characters show the way Neovim shows them`() throws {
    var harness = try harness()
    try harness.redraw(show("a\nb\tc\u{7F}\u{85}", at: 0), Redraw.flush)
    #expect(try text(harness) == [":a^@b^Ic^?<85>"])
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
    #expect(try text(harness) == [":q"])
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

    let completions = try #require(harness.state.commandLinePanel?.completions)
    #expect(completions.count == 30)
    #expect(completions.selectedIndex == 20)
    #expect(completions.items.contains("item20"))
    #expect(completions.items.first == "item\(completions.firstIndex)")
    #expect((1 ... 10).contains(completions.items.count))

    let updates = try harness.frame(Redraw.call("wildmenu_hide", []), Redraw.flush)
    #expect(updates.isCommandLinePanelUpdated)
    #expect(harness.state.commandLinePanel == .init())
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

  private func ask(_ question: String) -> Value {
    Redraw.call("msg_show", ["confirm", [[0, .string(question), 0]], false, false, false, 1, "typed_cmd"])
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
    try #require(harness.state.grids[Grid.CommandLineID]).text.map(trimmed)
  }

  private func trimmed(_ text: String) -> String {
    String(text.reversed().drop { $0 == " " }.reversed())
  }
}
