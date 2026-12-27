// SPDX-License-Identifier: MIT

import NimbCore
import NimbNeovim
import NimbState
import Testing

@MainActor
struct MessagesTests {
  @Test func `a message shows in the corner above the last status line, and expires`() throws {
    var harness = try harness()
    try harness.redraw(message("written", id: 1), Redraw.flush)

    let messageCards = try #require(harness.state.messageCards)
    #expect(messageCards.cards.map(\.kind) == [.info])
    #expect(try text(harness) == ["written"])
    #expect(messageCards.bottomRow == 19)
    #expect(messageCards.corner == .right)
    #expect(harness.state.cursor?.gridID == 1)
    #expect(!harness.state.hasMessagesAwaitingKey)

    harness.apply(Actions.ExpireMessages(through: harness.state.lastMessageNumber))
    #expect(harness.state.messageCards == nil)
    harness.expectClean()
  }

  @Test func `messages move to the other corner while they show`() throws {
    var harness = try harness()
    try harness.redraw(message("written", id: 1), Redraw.flush)

    let updates = try harness.frame(Actions.SetMessagesCorner(value: .left))
    #expect(updates.isMessageCardsUpdated)
    #expect(harness.state.messageCards?.corner == .left)
    #expect(harness.apply(Actions.SetMessagesCorner(value: .left)) == nil)
    harness.expectClean()
  }

  @Test func `a message keeps its own time`() throws {
    var harness = try harness()
    try harness.redraw(message("a", id: 1), Redraw.flush)
    let first = harness.state.lastMessageNumber
    try harness.redraw(message("b", id: 2), Redraw.flush)
    #expect(try text(harness) == ["a", "b"])

    harness.apply(Actions.ExpireMessages(through: first))
    #expect(try text(harness) == ["b"])
    harness.expectClean()
  }

  @Test func `a message replaces the one with its ID, and starts its time over`() throws {
    var harness = try harness()
    try harness.redraw(message("10%", kind: "progress", id: "load"), message("a", id: 1), Redraw.flush)
    let first = harness.state.lastMessageNumber
    try harness.redraw(message("90%", kind: "progress", id: "load"), Redraw.flush)
    #expect(try text(harness) == ["90%", "a"])

    harness.apply(Actions.ExpireMessages(through: first))
    #expect(try text(harness) == ["90%"])
    harness.expectClean()
  }

  @Test func `a message replaces or adds to the last one when told to`() throws {
    var harness = try harness()
    try harness.redraw(
      message("a", id: 1),
      message("b", id: 2),
      message("c", id: 3, replacesLast: true),
      message("d", id: 4, appends: true),
      Redraw.flush,
    )
    #expect(try text(harness) == ["a", "cd"])
    harness.expectClean()
  }

  @Test func `a command does not add to what the last one printed`() throws {
    var harness = try harness()
    try harness.redraw(message("a", id: 1), Redraw.flush)
    try harness.redraw(commandLine(), Redraw.flush)
    try harness.redraw(Redraw.call("cmdline_hide", [1, false]), message("b", id: 2, appends: true), Redraw.flush)
    #expect(try text(harness) == ["a", "b"])
    harness.expectClean()
  }

  @Test func `a status replaces the one before it, and an error repeated is counted`() throws {
    var harness = try harness()
    for (id, count) in [(1, "[1/3]"), (3, "[2/3]")] {
      try harness.redraw(message("/a", kind: "search_cmd", id: .integer(id)), Redraw.flush)
      try harness.redraw(message("/a \(count)", kind: "search_count", id: .integer(id + 1), replacesLast: true), Redraw.flush)
    }
    #expect(try text(harness) == ["/a [2/3]"])

    for id in 10 ..< 13 {
      try harness.redraw(message("E486", kind: "emsg", id: .integer(id)), Redraw.flush)
    }
    #expect(try text(harness) == ["/a [2/3]", "E486", "×3"])
    harness.expectClean()
  }

  @Test func `an empty message clears the rest, unless others come with it`() throws {
    var harness = try harness()
    let empty = Redraw.call("msg_show", ["empty", [], false, false, false, -1, ""])

    try harness.redraw(message("a", id: 1), empty, Redraw.flush)
    #expect(try text(harness) == ["a"])
    try harness.redraw(empty, Redraw.flush)
    #expect(harness.state.messageCards == nil)

    try harness.redraw(message("b", id: 2), Redraw.flush)
    try harness.redraw(Redraw.call("msg_clear", []), Redraw.flush)
    #expect(harness.state.messageCards == nil)
    harness.expectClean()
  }

  @Test func `output of a typed command waits for a key`() throws {
    var harness = try harness()
    try harness.redraw(message("a", id: 1, isTyped: true), message("b", id: 2, isTyped: true), Redraw.flush)
    let number = harness.state.lastMessageNumber
    #expect(harness.state.hasMessagesAwaitingKey)

    harness.apply(Actions.ExpireMessages(through: number))
    #expect(try text(harness) == ["a", "b"])
    harness.apply(Actions.DismissMessages(through: number - 1))
    #expect(try text(harness) == ["b"])
    harness.apply(Actions.DismissMessages(through: number))
    #expect(harness.state.messageCards == nil)
    harness.expectClean()
  }

  @Test func `a command line typed after some output keeps it until it closes`() throws {
    var harness = try harness()
    try harness.redraw(message("1 a\n2 b", id: 1, isTyped: true), Redraw.flush)
    try harness.redraw(commandLine(), Redraw.flush)

    harness.apply(Actions.DismissMessages(through: harness.state.lastMessageNumber))
    #expect(try text(harness) == ["1 a", "2 b"])

    try harness.redraw(Redraw.call("cmdline_hide", [1, false]), message("c", id: 2, isTyped: true), Redraw.flush)
    #expect(try text(harness) == ["c"])
    #expect(!harness.state.hasMessagesAwaitingKey)
    harness.expectClean()
  }

  @Test func `a long message nobody typed for has its time, then waits for a key`() throws {
    var harness = try harness()
    try harness.redraw(message("E5108\nstack", kind: "lua_error", id: 1), Redraw.flush)
    let number = harness.state.lastMessageNumber
    #expect(!harness.state.hasMessagesAwaitingKey)

    // The app learns of it only with a frame.
    _ = try harness.frame(Actions.ExpireMessages(through: number))
    #expect(harness.state.hasMessagesAwaitingKey)
    harness.apply(Actions.DismissMessages(through: number))
    #expect(harness.state.messageCards == nil)
    harness.expectClean()
  }

  @Test func `a list too long shows its start, and shell output its end`() throws {
    var harness = try harness()
    let lines = (1 ... 40).map(String.init).joined(separator: "\n") + "\n"
    try harness.redraw(message(lines, kind: "list_cmd", id: 1), Redraw.flush)
    let start = try #require(harness.state.messageCards?.cards.first)
    #expect(start.kind == .output)
    let rowsCount = start.rows.count
    #expect((2 ..< 40).contains(rowsCount))
    #expect(try text(harness) == (1 ... rowsCount).map(String.init) + ["+\(40 - rowsCount)"])

    try harness.redraw(
      Redraw.call("msg_clear", []),
      message(":!seq\r\n", kind: "shell_cmd", id: 2),
      message(lines, kind: "shell_out", id: 3, appends: true),
      Redraw.flush,
    )
    // The command itself is a line too.
    #expect(try text(harness) == ["+\(41 - rowsCount)"] + (41 - rowsCount ... 40).map(String.init))
    harness.expectClean()
  }

  @Test func `older messages make room for new ones`() throws {
    var harness = try harness()
    for id in 0 ..< 12 {
      try harness.redraw(message("m\(id)", id: .integer(id)), Redraw.flush)
    }
    let shown = try text(harness)
    #expect((2 ... 4).contains(shown.count))
    #expect(shown == (12 - shown.count ..< 12).map { "m\($0)" })
    harness.expectClean()
  }

  @Test func `a card tells errors, warnings and output apart`() throws {
    var harness = try harness()
    try harness.redraw(
      Redraw.call("hl_attr_define", [3, ["foreground": 0xFFFF00], [:], []]),
      Redraw.call("hl_group_set", ["WarningMsg", 3]),
      Redraw.flush,
    )
    func kind(of message: Value) throws -> MessageCard.Kind? {
      try harness.redraw(message, Redraw.flush)
      defer { _ = try? harness.redraw(Redraw.call("msg_clear", []), Redraw.flush) }
      return harness.state.messageCards?.cards.last?.kind
    }
    #expect(try kind(of: message("E486", kind: "emsg", id: 1)) == .error)
    #expect(try kind(of: message("W10", kind: "wmsg", id: 2)) == .warning)
    #expect(try kind(of: Redraw.call("msg_show", ["echomsg", [[3, "notified", 0]], false, false, false, 3, ""])) == .warning)
    #expect(try kind(of: message("written", id: 4)) == .info)
    #expect(try kind(of: message("1\n2", kind: "list_cmd", id: 5)) == .output)
    harness.expectClean()
  }

  @Test func `tabs, carriage returns and blank ends are laid out as in a terminal`() throws {
    var harness = try harness()
    try harness.redraw(message("\na\tb\r\n10%\r20%\n\n", id: 1), Redraw.flush)
    #expect(try text(harness) == ["a       b", "20%"])
    harness.expectClean()
  }

  @Test func `the title bar gets the last row's status, without the mode it names itself`() throws {
    var harness = try harness()
    let updates = try harness.frame(
      Redraw.call("msg_showmode", [[[1, "-- INSERT --", 2], [1, "recording @q", 2]]]),
      Redraw.call("msg_showcmd", [[[0, "2d", 0]]]),
      Redraw.call("msg_ruler", [[[0, "1,1          All", 0]]]),
      Redraw.flush,
    )
    #expect(updates.isStatusUpdated)
    #expect(harness.state.status == "recording @q  2d  1,1 All")

    try harness.redraw(
      Redraw.call("msg_showmode", [[[1, "-- VISUAL LINE --", 2]]]),
      Redraw.call("msg_showcmd", [[]]),
      Redraw.call("msg_ruler", [[]]),
      Redraw.flush,
    )
    #expect(harness.state.status == "-- VISUAL LINE --")
    #expect(try !harness.frame(Redraw.flush).isStatusUpdated)
    harness.expectClean()
  }

  @Test func `the history goes to the app to open`() throws {
    var harness = try harness()
    let updates = try harness.frame(
      Redraw.call("msg_history_show", [[["echo", [[0, "a", 0]], false]], true]),
      Redraw.flush,
    )
    #expect(updates.messageHistory == .init(entries: [["echo", [[0, "a", 0]], false]], prevCmd: true))
    #expect(harness.state.messageCards == nil)
    harness.expectClean()
  }

  @Test func `messages go once Neovim draws them again`() throws {
    var harness = try harness()
    try harness.redraw(message("a", id: 1), Redraw.call("msg_showcmd", [[[0, "2d", 0]]]), Redraw.flush)
    try harness.redraw(Redraw.call("option_set", ["ext_messages", false]), Redraw.flush)
    #expect(harness.state.messageCards == nil)
    #expect(harness.state.status.isEmpty)
    harness.expectClean()
  }

  @Test func `a malformed message is an error, and the next one shows`() throws {
    var harness = try harness()
    try harness.redraw(
      Redraw.call("msg_show", ["echo", ["no chunk"], false, false, false, 1, ""]),
      Redraw.call("msg_showcmd", [["no chunk"]]),
      message("a", id: 2),
      Redraw.flush,
    )
    #expect(harness.errors.messages.count == 2)
    #expect(try text(harness) == ["a"])
  }

  /// One window of 19 rows over a status line.
  private func harness() throws -> ReducerHarness {
    var harness = ReducerHarness()
    try harness.redraw(
      Redraw.call("grid_resize", [1, 40, 20], [2, 40, 19]),
      Redraw.call("win_pos", [2, Redraw.window(1), 0, 0, 40, 19]),
      Redraw.call("grid_cursor_goto", [1, 2, 3]),
      Redraw.flush,
    )
    return harness
  }

  private func message(
    _ text: String,
    kind: String = "echo",
    id: Value,
    replacesLast: Bool = false,
    appends: Bool = false,
    isTyped: Bool = false,
  )
  -> Value {
    Redraw.call("msg_show", [
      .string(kind), [[0, .string(text), 0]], .boolean(replacesLast), false, .boolean(appends), id,
      .string(isTyped ? "typed_cmd" : ""),
    ])
  }

  private func commandLine() -> Value {
    Redraw.call("cmdline_show", [[[0, "b2", 0]], 2, ":", "", 0, 1, -1])
  }

  private func text(_ harness: ReducerHarness) throws -> [String] {
    try #require(harness.state.messageCards).cards.flatMap { card in
      let rows = card.rows.map { $0.map(\.text).joined() }
      let more = card.hiddenLinesCount > 0 ? ["+\(card.hiddenLinesCount)"] : []
      let repeats = card.repeatsCount > 1 ? ["×\(card.repeatsCount)"] : []
      return (card.showsEnd ? more + rows : rows + more) + repeats
    }
  }
}
