// SPDX-License-Identifier: MIT

import NimbCore
import NimbNeovim
import NimbState
import Testing

@MainActor
struct ServerReportsTests {
  private var harness = ReducerHarness()
  private var reports = ServerReports()

  @Test mutating func `a server hears what is new, and hears it once`() throws {
    #expect(due().isEmpty)
    #expect(try due(after: attach()) == [.background, .focus(false)])
    #expect(due().isEmpty)

    #expect(try due(after: harness.frame(Actions.SetWindowKey(value: true))).isEmpty)
    #expect(try due(after: harness.frame(Actions.SetApplicationActive(value: true))) == [.focus(true)])
    #expect(try due(after: harness.frame(Actions.SetWindowKey(value: false))) == [.focus(false)])
    #expect(try due(after: harness.frame(Actions.SetApplicationActive(value: false))).isEmpty)
  }

  @Test mutating func `a server hears nothing before it draws, and then what holds by now`() throws {
    #expect(try due(after: harness.frame(Actions.SetApplicationActive(value: true))).isEmpty)
    #expect(try due(after: harness.frame(Actions.SetWindowKey(value: true))).isEmpty)
    #expect(try due(after: attach()) == [.background, .focus(true)])

    let reset = Actions.ResetState(initialState: State(font: Font(), isApplicationActive: true, isWindowKey: true))
    #expect(try due(after: harness.frame(reset)).isEmpty)
    #expect(try due(after: attach()) == [.background, .focus(true)])
  }

  @Test mutating func `the langmap and the command line wait for the config`() throws {
    #expect(try due(after: attach(), langmap: "ц;w", isFloating: true) == [.background, .focus(false)])
    #expect(!reports.isVimEntered)

    let entered = try harness.frame(Actions.SetVimEntered())
    #expect(due(after: entered, langmap: "ц;w", isFloating: true) == [.langmap("ц;w"), .commandLineFloating(true)])
    #expect(reports.isVimEntered)
    #expect(due(langmap: "ц;w") == [.commandLineFloating(false)])
    #expect(due(langmap: "") == [.langmap("")])
  }

  @Test mutating func `the command line's place is told while Nimb draws it`() throws {
    #expect(try due(after: attach()) == [.background, .focus(false)])
    let shown = try harness.frame(
      Redraw.call("option_set", ["ext_cmdline", true]),
      Redraw.call("cmdline_show", [[[0, "q", 0]], 1, ":", "", 0, 1, 0]),
      Redraw.flush,
    )
    let position = try #require(harness.state.commandLinePosition)
    #expect(due(after: shown) == [.commandLinePosition(position)])

    let handedBack = try harness.frame(Redraw.call("option_set", ["ext_cmdline", false]), Redraw.flush)
    #expect(due(after: handedBack) == [.commandLinePosition(nil)])
  }

  @Test(arguments: [false, true])
  mutating func `the next server hears it all again`(isFrameMerged: Bool) throws {
    let everything: [ServerReports.Report] = [.background, .langmap("ц;w"), .commandLineFloating(true), .focus(false)]
    var updates = try attach()
    try updates.formUnion(harness.frame(Actions.SetVimEntered()))
    #expect(due(after: updates, langmap: "ц;w", isFloating: true) == everything)
    #expect(reports.newGuifont(in: harness.state) == "Menlo:h12")
    #expect(reports.newGuifont(in: harness.state) == nil)

    updates = try harness.frame(Actions.ResetState(initialState: State(font: Font())))
    if !isFrameMerged {
      reports.follow(harness.state, updates: updates)
      #expect(!reports.isVimEntered)
      updates = try attach()
    } else {
      try updates.formUnion(attach())
    }
    try updates.formUnion(harness.frame(Actions.SetVimEntered()))
    #expect(due(after: updates, langmap: "ц;w", isFloating: true) == everything)
    #expect(reports.newGuifont(in: harness.state) == "Menlo:h12")
  }

  private mutating func attach() throws -> State.Updates {
    try harness.frame(
      Redraw.call("option_set", ["guifont", "Menlo:h12"]),
      Redraw.call("grid_resize", [1, 40, 10]),
      Redraw.flush,
    )
  }

  private mutating func due(
    after updates: State.Updates? = nil,
    langmap: String = "",
    isFloating: Bool = false,
  )
  -> [ServerReports.Report] {
    if let updates {
      reports.follow(harness.state, updates: updates)
    }
    return reports.due(in: harness.state, langmap: langmap, isCommandLineFloating: isFloating)
  }
}
