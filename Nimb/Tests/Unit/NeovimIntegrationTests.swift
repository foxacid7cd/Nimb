// SPDX-License-Identifier: MIT

import Foundation
import NimbCore
import NimbNeovim
import NimbState
import Testing

/// Runs the Neovim built by `make neovim`, feeding what it draws through the Reducer.
@MainActor
final class NeovimSession {
  struct Ended: Error { }

  struct WindowLayout: Equatable, CustomStringConvertible {
    var row: Int
    var column: Int
    var width: Int
    var height: Int
    var isFloating: Bool
    var lines: [String]

    var description: String {
      "\(isFloating ? "float" : "window") \(width)x\(height) at \(column),\(row) \(lines)"
    }
  }

  nonisolated static let executableURL = repositoryURL.appending(path: ".build/package/bin/nvim")
  nonisolated static let vimRuntimeURL = repositoryURL.appending(path: ".build/package/share/nvim/runtime")

  nonisolated static let repositoryURL = URL(filePath: #filePath)
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()
    .deletingLastPathComponent()

  nonisolated static var isAvailable: Bool {
    FileManager.default.isExecutableFile(atPath: executableURL.path(percentEncoded: false))
  }

  let neovim: Neovim
  private(set) var harness = ReducerHarness()
  private(set) var lastMessageHistory: UIEvent.MsgHistoryShow? = nil

  private var notifications: AsyncThrowingStream<[NeovimNotification], any Error>.Iterator
  private var run: Task<Neovim.Termination, any Error>? = nil
  private var channelNumber = 0
  private let homeURL: URL

  var state: State {
    harness.state
  }

  var windowGrid: Grid? {
    state.grids.values.first { $0.plainWindow != nil }
  }

  init(
    size: IntegerSize = .init(columnsCount: 40, rowsCount: 12),
    executableURL: URL = executableURL,
    vimrc: Vimrc = .none,
    invocation: Neovim.Invocation? = nil,
    background: Neovim.Background? = nil,
  ) {
    homeURL = FileManager.default.temporaryDirectory.appending(path: "NimbTests-\(UUID().uuidString)")
    try? FileManager.default.createDirectory(at: homeURL, withIntermediateDirectories: true)
    var environment = [String: String]()
    for (name, directory) in [
      ("XDG_CONFIG_HOME", "config"),
      ("XDG_DATA_HOME", "data"),
      ("XDG_STATE_HOME", "state"),
      ("XDG_CACHE_HOME", "cache"),
    ] {
      environment[name] = homeURL.appending(path: directory).path(percentEncoded: false)
    }
    var configuration = Neovim.Configuration(
      executableURL: executableURL,
      vimRuntimeURL: Self.vimRuntimeURL,
      nimbModulesURL: Self.repositoryURL.appending(path: "NeovimRuntime/src/nimb-gui"),
      nimbInitURL: Self.repositoryURL.appending(path: "NeovimRuntime/src/init.lua"),
      vimrc: vimrc,
      environmentOverlay: environment,
      usesLoginShell: false,
    )
    configuration.invocation = invocation
    if let background {
      configuration.background = { background }
    }
    neovim = Neovim(workingDirectory: homeURL, configuration: configuration)
    notifications = neovim.api.neovimNotifications.makeAsyncIterator()
    let neovim = neovim
    run = Task { try await neovim.bootstrap(outerGridSize: size) }
  }

  isolated deinit {
    run?.cancel()
    try? FileManager.default.removeItem(at: homeURL)
  }

  static func handle(_ data: Data) -> Int? {
    guard case let .integer(handle)? = try? Unpacker().unpack(data).first else {
      return nil
    }
    return handle
  }

  /// Applies what Neovim sends until `condition` holds after a completed frame.
  /// Past the timeout Neovim is told to quit, which ends the wait with `Ended`.
  func waitUntil(timeout: Duration = .seconds(10), _ condition: (NeovimSession) throws -> Bool) async throws {
    let neovim = neovim
    let watchdog = Task {
      try await Task.sleep(for: timeout)
      _ = try? await neovim.api.nvimCommand(cmd: "qa!")
    }
    defer { watchdog.cancel() }
    if try condition(self) {
      return
    }
    while true {
      var iterator = notifications
      let batch = try await iterator.next(isolation: #isolation)
      notifications = iterator
      guard let batch else {
        throw Ended()
      }
      var completedFrame = false
      for notification in batch {
        switch notification {
        case let .redraw(uiEvents):
          let updates = harness.apply(Actions.ApplyUIEvents(uiEvents: uiEvents))
          lastMessageHistory = updates?.messageHistory ?? lastMessageHistory
          completedFrame = updates != nil || completedFrame

        case let .customTabline(isCustom):
          neovim.api.setTablineExternal(!isCustom)

        case let .tabline(event):
          completedFrame = harness.apply(Actions.SetTabline(event: event)) != nil || completedFrame

        case let .cursors(cursors):
          completedFrame = harness.apply(Actions.SetExtraCursors(value: cursors)) != nil || completedFrame

        case let .languageMapping(isOn):
          completedFrame = harness.apply(Actions.SetLanguageMapping(isOn: isOn)) != nil || completedFrame

        case .channelClosed(channelNumber):
          throw Ended()

        default:
          break
        }
      }
      if completedFrame, try condition(self) {
        return
      }
    }
  }

  func lua(_ code: String, _ args: [Value] = []) async throws -> Value {
    try await neovim.api.nvimExecLua(code: code, args: args)
  }

  /// The visible lines of the current window, as Neovim has them.
  func visibleLines() async throws -> [String] {
    let lines = try await lua("return vim.api.nvim_buf_get_lines(0, vim.fn.line('w0') - 1, vim.fn.line('w$'), false)")
    return lines.array?.compactMap(\.string) ?? []
  }

  /// Every window of the current tabpage, by handle, as Neovim has it.
  func neovimWindows() async throws -> [Int: WindowLayout] {
    let value = try await lua("""
    local result = {}
    for _, win in ipairs(vim.api.nvim_tabpage_list_wins(0)) do
      local position = vim.api.nvim_win_get_position(win)
      local width = vim.api.nvim_win_get_width(win)
      local lines = vim.api.nvim_win_call(win, function()
        return vim.api.nvim_buf_get_lines(0, vim.fn.line("w0") - 1, vim.fn.line("w$"), false)
      end)
      for index, line in ipairs(lines) do
        lines[index] = vim.fn.strcharpart(line, 0, width)
      end
      table.insert(result, {
        win, position[1], position[2], width, vim.api.nvim_win_get_height(win),
        vim.api.nvim_win_get_config(win).relative ~= "", lines,
      })
    end
    return result
    """)
    var windows = [Int: WindowLayout]()
    for case let .array(fields) in value.array ?? [] {
      guard
        fields.count == 7,
        case let .integer(handle) = fields[0],
        case let .integer(row) = fields[1],
        case let .integer(column) = fields[2],
        case let .integer(width) = fields[3],
        case let .integer(height) = fields[4],
        case let .boolean(isFloating) = fields[5],
        case let .array(lines) = fields[6]
      else {
        Issue.record("Unexpected window description \(fields)")
        continue
      }
      windows[handle] = .init(
        row: row,
        column: column,
        width: width,
        height: height,
        isFloating: isFloating,
        lines: lines.compactMap(\.string),
      )
    }
    return windows
  }

  /// What differs between the visible window grids and `expected`, or nil.
  func windowsMismatch(_ expected: [Int: WindowLayout]) -> String? {
    var shown = [Int: (layout: WindowLayout, text: [String])]()
    for grid in state.grids.values where !grid.isHidden {
      switch grid.associatedWindow {
      case let .plain(window):
        guard let handle = Self.handle(window.id.data) else {
          return "grid \(grid.id) has window \(window.id)"
        }
        shown[handle] = (
          .init(
            row: window.origin.row,
            column: window.origin.column,
            width: window.size.columnsCount,
            height: window.size.rowsCount,
            isFloating: false,
            lines: [],
          ),
          grid.trimmedText,
        )

      case let .floating(window) where window.id != .current:
        guard let handle = Self.handle(window.id.data) else {
          return "grid \(grid.id) has window \(window.id)"
        }
        shown[handle] = (
          .init(
            row: window.screenRow,
            column: window.screenColumn,
            width: grid.size.columnsCount,
            height: grid.size.rowsCount,
            isFloating: true,
            lines: [],
          ),
          grid.trimmedText,
        )

      default:
        continue
      }
    }
    guard Set(shown.keys) == Set(expected.keys) else {
      return "windows \(shown.keys.sorted()) shown, Neovim has \(expected.keys.sorted())"
    }
    for (handle, layout) in expected {
      let (shownLayout, text) = shown[handle]!
      var withLines = shownLayout
      withLines.lines = Array(text.prefix(layout.lines.count))
      let trimmedLines = layout.lines.map { String($0.reversed().drop(while: { $0 == " " }).reversed()) }
      var expectedLayout = layout
      expectedLayout.lines = trimmedLines
      if withLines != expectedLayout {
        return "window \(handle) shows \(withLines), Neovim has \(expectedLayout)"
      }
    }
    return nil
  }

  /// Waits for the window grids to match what Neovim has now.
  func expectWindowsMatch(after label: String, sourceLocation: SourceLocation = #_sourceLocation) async throws {
    let expected = try await neovimWindows()
    var mismatch: String?
    do {
      try await waitUntil { session in
        mismatch = session.windowsMismatch(expected)
        return mismatch == nil
      }
    } catch is Ended {
      Issue.record("After \(label): \(mismatch ?? "Neovim quit")", sourceLocation: sourceLocation)
      throw Ended()
    }
  }

  /// Waits for the window grid to start with `rows`.
  func expectWindowText(_ rows: [String], sourceLocation: SourceLocation = #_sourceLocation) async throws {
    do {
      try await waitUntil { $0.windowGrid.map { Array($0.trimmedText.prefix(rows.count)) } == rows }
    } catch is Ended {
      Issue.record("Expected \(rows), the grid shows \(windowGrid?.trimmedText ?? [])", sourceLocation: sourceLocation)
      throw Ended()
    }
  }

  func quit() async throws -> Neovim.Termination {
    _ = try? await neovim.api.nvimCommand(cmd: "qa!")
    return try await termination()
  }

  /// Starts Neovim anew once the last one has ended.
  func restart(size: IntegerSize) {
    channelNumber += 1
    let neovim = neovim
    run = Task { try await neovim.restart(outerGridSize: size) }
  }

  func reattach(to address: String, size: IntegerSize) async throws {
    channelNumber = try await neovim.reattach(to: address, channelConfig: ["detach": true], outerGridSize: size)
  }

  func termination() async throws -> Neovim.Termination {
    guard let run else {
      throw Ended()
    }
    self.run = nil
    return try await run.value
  }
}

extension Grid {
  var trimmedText: [String] {
    text.map { String($0.reversed().drop(while: { $0 == " " }).reversed()) }
  }
}

@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)), .enabled(if: NeovimSession.isAvailable, "run 'make neovim' first"))
struct NeovimIntegrationTests {
  @Test func `attaches, draws typed text and exits cleanly`() async throws {
    let session = NeovimSession()
    try await session.waitUntil { $0.state.outerGrid != nil && $0.windowGrid != nil }
    let outerGrid = try #require(session.state.outerGrid)
    #expect(outerGrid.size == .init(columnsCount: 40, rowsCount: 12))

    _ = try await session.neovim.api.nvimInput(keys: "ihello<Esc>")
    try await session.waitUntil { $0.windowGrid?.trimmedText.first == "hello" }
    let cursor = try #require(session.state.cursor)
    #expect(cursor.gridID == session.windowGrid?.id)
    #expect(cursor.position == .init(column: 4, row: 0))

    let termination = try await session.quit()
    #expect(termination.status == 0)
    #expect(termination.reason == .exit)
    session.harness.expectClean()
  }

  @Test func `cursor shows the text left after x`() async throws {
    let session = NeovimSession()
    try await session.waitUntil { $0.windowGrid != nil }
    _ = try await session.neovim.api.nvimInput(keys: "iabc<Esc>0x")
    try await session.waitUntil { $0.windowGrid?.trimmedText.first == "bc" }
    let grid = try #require(session.windowGrid)
    let parent = try #require(grid.drawRuns.cursorDrawRun?.parentDrawRun)
    guard case let .text(text, _, _) = parent.rowPartContent else {
      Issue.record("Expected text under the cursor, got \(parent.rowPartContent)")
      return
    }
    #expect(text == "bc")
    _ = try await session.quit()
    session.harness.expectClean()
  }

  @Test func `window grid follows scrolling`() async throws {
    let session = NeovimSession()
    try await session.waitUntil { $0.windowGrid != nil }
    _ = try await session.lua("vim.api.nvim_buf_set_lines(0, 0, -1, false, vim.fn.map(vim.fn.range(1, 200), '\"line \" .. v:val'))")
    for command in ["normal! G", "normal! gg", "normal! 5\u{05}", "normal! 3\u{19}", "normal! \u{04}", "normal! \u{15}", "normal! 100G", "normal! zt", "normal! zb"] {
      try await session.neovim.api.nvimCommand(cmd: command)
      let expected = try await session.visibleLines()
      do {
        try await session.waitUntil { session in
          guard let text = session.windowGrid?.trimmedText else {
            return false
          }
          return Array(text.prefix(expected.count)) == expected
        }
      } catch is NeovimSession.Ended {
        Issue.record("After \(command.debugDescription) Neovim shows \(expected), the grid \(session.windowGrid?.trimmedText ?? [])")
        return
      }
    }
    _ = try await session.quit()
    session.harness.expectClean()
  }

  @Test func `every scroll step goes by its own distance`() async throws {
    let session = NeovimSession()
    try await session.waitUntil { $0.windowGrid != nil }
    let gridID = try #require(session.windowGrid).id
    _ = try await session.lua("vim.api.nvim_buf_set_lines(0, 0, -1, false, vim.fn.map(vim.fn.range(1, 200), '\"line \" .. v:val'))")
    let sender = ScrollSender(api: session.neovim.api)
    func scroll(_ lines: Int) {
      sender.send(.init(lines: lines, columns: 0, gridID: gridID, row: 2, column: 2, modifier: ""))
    }
    // No step but the last ends on line 11, so the wait cannot end early.
    for lines in [1, 2, 1, 5, -2, 1, 4, -2] {
      scroll(lines)
    }
    try await session.expectWindowText(["line 11", "line 12"])

    session.neovim.api.input(text: "r")
    scroll(6)
    try await session.expectWindowText(["line 17", "line 18"])

    session.neovim.api.input(text: "r")
    for lines in [1, 2, 3] {
      scroll(lines)
    }
    try await session.expectWindowText(["line 23", "line 24"])
    // Time for a step too many to show.
    try await Task.sleep(for: .milliseconds(100))
    #expect(try await session.visibleLines().first == "line 23")
    _ = try await session.quit()
    session.harness.expectClean()
  }

  @Test func `the nimb command's arguments and environment reach Neovim`() async throws {
    let environment = ProcessInfo.processInfo.environment.merging(
      ["NIMB_TEST": "from the shell", "VIMRUNTIME": "/nowhere", "MYVIMRC": "/outer/init.lua"],
    ) { $1 }
    let session = NeovimSession(invocation: .init(arguments: ["--cmd", "let g:argument = 1"], environment: environment))
    try await session.waitUntil { $0.windowGrid != nil }
    let values = try await session.lua("return { vim.env.NIMB_TEST, vim.g.argument, vim.env.VIMRUNTIME, vim.env.MYVIMRC or '' }")
    #expect(values == ["from the shell", 1, .string(NeovimSession.vimRuntimeURL.path(percentEncoded: false)), ""])
    _ = try await session.quit()
  }

  @Test func `text Neovim marks as a link is one`() async throws {
    let session = NeovimSession()
    try await session.waitUntil { $0.windowGrid != nil }
    _ = try await session.lua("""
    vim.api.nvim_buf_set_lines(0, 0, -1, false, { "see docs" })
    local namespace = vim.api.nvim_create_namespace("test")
    vim.api.nvim_buf_set_extmark(0, namespace, 0, 4, { end_col = 8, url = "https://example.com" })
    """)
    try await session.expectWindowText(["see docs"])

    let cells = try Array(#require(session.windowGrid).layout.cells.rowSlice(0))
    let link = try #require(GridLink.find(in: cells, at: 5, appearance: session.state.appearance))
    #expect(try link.target == .url(#require(URL(string: "https://example.com"))))
    #expect(link.columns == 4 ..< 8)
    _ = try await session.quit()
    session.harness.expectClean()
  }

  @Test func `every cursor of a multicursor session shows, as a cursor`() async throws {
    let session = NeovimSession()
    try await session.waitUntil { $0.windowGrid != nil }
    let api = session.neovim.api
    func waitForCursors(_ positions: [IntegerPoint]) async throws {
      try await session.waitUntil { $0.windowGrid?.drawRuns.extraCursorDrawRuns.map(\.origin) == positions }
    }
    _ = try await session.lua("vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'one two', 'one two', 'one two' })")
    api.input(text: "QjQj")
    try await waitForCursors([.init(column: 0, row: 0), .init(column: 0, row: 1)])
    let text = try #require(session.windowGrid?.drawRuns.extraCursorDrawRuns.first?.parentDrawRun)
    #expect(text.highlightID == Highlight.defaultID)

    api.input(text: "ve")
    try await waitForCursors([.init(column: 2, row: 0), .init(column: 2, row: 1)])
    _ = try await api.nvimInput(keys: "<Esc>A")
    try await waitForCursors([.init(column: 7, row: 0), .init(column: 7, row: 1)])
    try await session.waitUntil {
      $0.windowGrid?.drawRuns.extraCursorDrawRuns.map(\.style.cursorShape) == [.vertical, .vertical]
    }
    _ = try await api.nvimInput(keys: "<Esc><C-l>")
    try await waitForCursors([])
    _ = try await session.quit()
    session.harness.expectClean()
  }

  @Test func `the cursor shows whether lmap mappings apply`() async throws {
    let session = NeovimSession()
    try await session.waitUntil { $0.windowGrid != nil }
    _ = try await session.lua("vim.cmd('lmap a b')")
    _ = try await session.neovim.api.nvimInput(keys: "i<C-^>")
    try await session.waitUntil { $0.state.isLanguageMappingOn }
    _ = try await session.neovim.api.nvimInput(keys: "<Esc>")
    try await session.waitUntil { !$0.state.isLanguageMappingOn }
    _ = try await session.neovim.api.nvimInput(keys: "/")
    try await session.waitUntil { $0.state.isLanguageMappingOn }
    _ = try await session.neovim.api.nvimInput(keys: "<C-^>")
    try await session.waitUntil { !$0.state.isLanguageMappingOn }
    _ = try await session.quit()
    session.harness.expectClean()
  }

  @Test func `menus are listed and run as if typed`() async throws {
    let session = NeovimSession()
    try await session.waitUntil { $0.windowGrid != nil }
    let api = session.neovim.api
    #expect(try await api.menus().isEmpty)
    _ = try await session.lua("""
    vim.cmd([[amenu 20.10 &Tools.&Add<Tab>:add Ahello<Esc>]])
    vim.cmd([[tmenu Tools.Add Adds]])
    vim.cmd([[amenu 20.20 Tools.-1- <Nop>]])
    vim.cmd([[inoremenu 20.30 Tools.More.Type there]])
    vim.cmd([[nmenu 20.40 Tools.Off :]])
    vim.cmd([[menu disable Tools.Off]])
    """)
    let menus = try await api.menus()
    #expect(menus.map(\.name) == ["Tools"])
    guard case let .submenu(items)? = menus.first?.content, items.count == 4 else {
      Issue.record("Unexpected menus \(menus)")
      return
    }
    #expect(items[0] == .init(name: "Add", content: .item(modes: ["n", "v", "s", "o", "i", "c"]), keys: ":add", tip: "Adds"))
    #expect(items[1].isSeparator)
    #expect(items[2].content == .submenu([.init(name: "Type", content: .item(modes: ["i"]))]))
    #expect(items[3].content == .item(modes: []))

    api.runMenu(path: ["Tools", "Add"])
    try await session.expectWindowText(["hello"])
    _ = try await api.nimb(method: "run_menu", parameters: [["Tools", "More", "Type"]])
    _ = try await api.nimb(method: "run_menu", parameters: [["Tools", "Gone"]])
    api.input(text: "o")
    try await session.waitUntil { $0.state.mode?.name == "insert" }
    api.runMenu(path: ["Tools", "More", "Type"])
    try await session.expectWindowText(["hello", "there"])
    _ = try await session.quit()
    session.harness.expectClean()
  }

  @Test func `a service takes the selection and replaces it`() async throws {
    let session = NeovimSession()
    try await session.waitUntil { $0.windowGrid != nil }
    let api = session.neovim.api
    _ = try await session.lua("vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'hello world' })")
    #expect(api.selectedText() == nil)

    api.input(text: "ve")
    try await session.waitUntil { $0.state.mode?.name.hasPrefix("visual") == true }
    #expect(api.selectedText() == "hello")
    api.paste("HELLO")
    try await session.expectWindowText(["HELLO world"])
    _ = try await session.quit()
    session.harness.expectClean()
  }

  @Test func `help tags match the query`() async throws {
    let session = NeovimSession()
    try await session.waitUntil { $0.windowGrid != nil }
    let api = session.neovim.api
    #expect(try await api.helpTags(matching: "split", limit: 3).count == 3)
    #expect(try await api.helpTags(matching: "no such subject", limit: 3).isEmpty)
    _ = try await session.quit()
  }

  @Test func `window grids follow splits, resizes and closes`() async throws {
    let session = NeovimSession(size: .init(columnsCount: 60, rowsCount: 20))
    try await session.waitUntil { $0.windowGrid != nil }
    _ = try await session.lua("vim.api.nvim_buf_set_lines(0, 0, -1, false, vim.fn.map(vim.fn.range(1, 100), '\"a \" .. v:val'))")
    try await session.expectWindowsMatch(after: "filling the buffer")
    for command in [
      "vsplit",
      "enew | call setline(1, map(range(1, 100), '\"b \" .. v:val'))",
      "split",
      "normal! 50Gzt",
      "wincmd l",
      "normal! G",
      "vertical resize 20",
      "resize 5",
      "wincmd t | close",
      "wincmd =",
      "only",
    ] {
      try await session.neovim.api.nvimCommand(cmd: command)
      try await session.expectWindowsMatch(after: command)
    }
    _ = try await session.quit()
    session.harness.expectClean()
  }

  @Test func `floating window grids follow their configuration`() async throws {
    let session = NeovimSession(size: .init(columnsCount: 60, rowsCount: 20))
    try await session.waitUntil { $0.windowGrid != nil }
    let window = try await session.lua("""
    local buffer = vim.api.nvim_create_buf(false, true)
    vim.api.nvim_buf_set_lines(buffer, 0, -1, false, { "float 1", "float 2", "float 3" })
    return vim.api.nvim_open_win(buffer, false, { relative = "editor", row = 2, col = 5, width = 12, height = 3 })
    """)
    try await session.expectWindowsMatch(after: "opening a float")
    for (label, code) in [
      ("moving it", "vim.api.nvim_win_set_config(..., { relative = 'editor', row = 6, col = 1 })"),
      ("resizing it", "vim.api.nvim_win_set_config(..., { width = 20, height = 2 })"),
      ("scrolling it", "vim.api.nvim_win_call(..., function() vim.cmd('normal! G') end)"),
      ("entering it", "vim.api.nvim_set_current_win(...)"),
      ("closing it", "vim.api.nvim_win_close(..., true)"),
    ] {
      _ = try await session.lua(code, [window])
      try await session.expectWindowsMatch(after: label)
    }
    _ = try await session.quit()
    session.harness.expectClean()
  }

  @Test(arguments: [0, 1, 2])
  func `a tab page closes, current or not, and asks about unsaved changes`(index: Int) async throws {
    let session = NeovimSession(size: .init(columnsCount: 80, rowsCount: 24))
    try await session.waitUntil { $0.windowGrid != nil }
    let api = session.neovim.api
    api.setTablineExternal(true)
    api.setCommandLineExternal(true)
    for command in ["edit a", "tabedit b", "tabedit c", "tabfirst"] {
      try await api.nvimCommand(cmd: command)
    }
    try await session.waitUntil { $0.state.tabline?.tabpages.count == 3 }
    let ids = try #require(session.state.tabline?.tabpages.map(\.id))

    api.closeTabpage(ids[index])
    try await session.waitUntil { $0.state.tabline?.tabpages.count == 2 }
    #expect(session.state.tabline?.tabpages.map(\.id) == ids.filter { $0 != ids[index] })

    _ = try await session.lua("vim.o.hidden = false; vim.api.nvim_buf_set_lines(0, 0, -1, false, { 'text' })")
    let current = try #require(session.state.tabline?.currentTabpageID)
    api.closeTabpage(current)
    try await session.waitUntil { $0.state.commandLinePanel?.question != nil }
    _ = try await api.nvimInput(keys: "n")
    try await session.waitUntil { $0.state.tabline?.tabpages.count == 1 }
    _ = try await session.quit()
    session.harness.expectClean()
  }

  @Test func `tabline and windows follow tabpages`() async throws {
    let session = NeovimSession()
    try await session.waitUntil { $0.windowGrid != nil }
    for command in [
      "tabnew",
      "vsplit",
      "tabnew",
      "badd notes.txt",
      "file renamed.txt",
      "badd other.txt",
      "bdelete notes.txt",
      "setlocal nobuflisted",
      "tabprevious",
      "tabclose",
      "bwipeout other.txt",
      "tabfirst",
      "tabonly",
    ] {
      try await session.neovim.api.nvimCommand(cmd: command)
      let tabs = try await session.lua("""
      local buffers = {}
      for _, buffer in ipairs(vim.api.nvim_list_bufs()) do
        if vim.bo[buffer].buflisted then
          local name = vim.api.nvim_buf_get_name(buffer)
          table.insert(buffers, name == "" and "[No Name]" or vim.fn.fnamemodify(name, ":t"))
        end
      end
      return { vim.api.nvim_list_tabpages(), vim.api.nvim_get_current_tabpage(), buffers }
      """).array ?? []
      let expectedTabpages = tabs.first?.array?.compactMap { value -> Int? in
        if case let .integer(handle) = value {
          handle
        } else {
          nil
        }
      }
      let expectedCurrent: Int? =
        if case let .integer(handle)? = tabs.dropFirst().first {
          handle
        } else {
          nil
        }
      let expectedBuffers = tabs.last?.array?.compactMap(\.string)
      var shown = ""
      do {
        try await session.waitUntil { session in
          guard let tabline = session.state.tabline else {
            return false
          }
          let tabpages = tabline.tabpages.map { NeovimSession.handle($0.id.data) }
          let current = NeovimSession.handle(tabline.currentTabpageID.data)
          let buffers = tabline.buffers.map { URL(filePath: $0.name).lastPathComponent }
          shown = "tabpages \(tabpages), current \(String(describing: current)), buffers \(buffers)"
          return tabpages == expectedTabpages && current == expectedCurrent && buffers == expectedBuffers
        }
      } catch is NeovimSession.Ended {
        Issue.record("After \(command): \(shown), Neovim has \(String(describing: expectedTabpages)) \(String(describing: expectedCurrent)) \(String(describing: expectedBuffers))")
        return
      }
      try await session.expectWindowsMatch(after: command)
    }
    _ = try await session.quit()
    session.harness.expectClean()
  }

  @Test func `a tabline the config draws is shown, and the tabs still listed`() async throws {
    let session = NeovimSession()
    try await session.waitUntil { $0.windowGrid != nil }
    let api = session.neovim.api
    func isShown(_ session: NeovimSession) -> Bool {
      session.state.outerGrid?.trimmedText.first == "mine"
    }

    try await api.nvimCommand(cmd: "set showtabline=2 tabline=mine")
    try await session.waitUntil(isShown)
    try await session.expectWindowsMatch(after: "set tabline")

    try await api.nvimCommand(cmd: "tabnew other.txt")
    try await session.waitUntil { session in
      session.state.tabline?.tabpages.count == 2 && session.state.tabline?.buffers.last?.name == "other.txt"
    }

    try await api.nvimCommand(cmd: "set tabline=")
    try await session.waitUntil { !isShown($0) }
    try await session.expectWindowsMatch(after: "set tabline=")
    _ = try await session.quit()
    session.harness.expectClean()
  }

  @Test func `the command line shows in Nimb's own grid once asked for`() async throws {
    let session = NeovimSession(size: .init(columnsCount: 60, rowsCount: 20))
    try await session.waitUntil { $0.windowGrid != nil }
    let api = session.neovim.api
    func isShown(_ text: String) -> (NeovimSession) -> Bool {
      { $0.state.grids[Grid.CommandLineID]?.trimmedText.contains { $0.hasSuffix(text) } == true }
    }

    #expect(try await api.allowsExternalCommandLine())
    api.setCommandLineExternal(true)
    _ = try await api.nvimInput(keys: ":set number<Left>")
    try await session.waitUntil(isShown(":set number"))
    #expect(session.state.cursor?.gridID == Grid.CommandLineID)

    _ = try await api.nvimInput(keys: "<End><C-u>set nu<Tab>")
    try await session.waitUntil { $0.state.commandLinePanel?.completions != nil }

    _ = try await api.nvimInput(keys: "<C-e><Esc>")
    try await session.waitUntil { $0.state.grids[Grid.CommandLineID]?.isHidden == true }
    #expect(session.state.cursor?.gridID == session.windowGrid?.id)
    _ = try await session.quit()
    session.harness.expectClean()
  }

  @Test func `messages and questions show in Nimb's own grids, and the history in a window`() async throws {
    let session = NeovimSession(size: .init(columnsCount: 80, rowsCount: 24))
    try await session.waitUntil { $0.windowGrid != nil }
    let api = session.neovim.api
    func messages() -> [String] {
      session.state.messageCards?.cards.flatMap { $0.rows.map { $0.map(\.text).joined() } } ?? []
    }

    api.setCommandLineExternal(true)
    try await session.waitUntil { $0.windowGrid?.rowsCount == 23 }
    _ = try await api.nvimInput(keys: ":echo 'one' | echo 'two'<CR>")
    try await session.waitUntil { _ in messages() == ["one", "two"] }

    _ = try await api.nvimInput(keys: ":echo join(range(1, 100), \"\\n\")<CR>")
    try await session.waitUntil { ($0.state.messageCards?.cards.last?.hiddenLinesCount ?? 0) > 0 }
    try await api.nvimCommand(cmd: "normal! g<")
    try await session.waitUntil { $0.lastMessageHistory?.prevCmd == true }

    _ = try await api.nvimInput(keys: "itext<Esc>:confirm q<CR>")
    try await session.waitUntil { _ in
      let question = session.state.commandLinePanel?.question
      return question?.title?.hasPrefix("Save changes") == true && question?.options.map(\.key) == ["y", "n", "c"]
    }
    _ = try await api.nvimInput(keys: "c:foo<CR>")
    try await session.waitUntil { _ in messages().last == "E492: Not an editor command: foo" }

    _ = try await api.nvimInput(keys: "qq")
    try await session.waitUntil { $0.state.status == "recording @q" }
    _ = try await api.nvimInput(keys: "q:messages<CR>")
    try await session.waitUntil { $0.harness.state.status.isEmpty }
    let entries: [Value] = [["emsg", [[0, "E492", 0]], false]]
    try await api.nimb(method: "show_messages", parameters: [.array(entries), false])
    try await session.expectWindowsMatch(after: "messages")
    #expect(try await session.visibleLines() == ["E492"])

    api.setCommandLineExternal(false)
    try await session.waitUntil { _ in messages().isEmpty }
    _ = try await session.quit()
    session.harness.expectClean()
  }

  @Test func `the popup menu is used past the window it opened in`() async throws {
    let session = NeovimSession(size: .init(columnsCount: 80, rowsCount: 24))
    try await session.waitUntil { $0.windowGrid != nil }
    try await session.neovim.api.nvimCommand(cmd: "botright 2new")
    func windowGrid() -> Grid? {
      session.state.grids.values.first { $0.plainWindow?.size.rowsCount == 2 }
    }
    func menuGrid() -> Grid? {
      session.state.grids.values.first { !$0.isHidden && $0.floatingWindow?.isPopupMenu == true }
    }
    func click(_ button: String, on gridID: Grid.ID, row: Int) {
      for action in ["press", "release"] {
        session.neovim.api.fastCall(APIFunctions.NvimInputMouse(
          button: button, action: action, modifier: "", grid: gridID, row: row, col: 2,
        ))
      }
    }
    try await session.waitUntil { _ in windowGrid() != nil }
    try click("right", on: #require(windowGrid()).id, row: 0)
    try await session.waitUntil { _ in menuGrid()?.trimmedText.contains { $0.hasSuffix("Select All") } == true }

    let menu = try #require(menuGrid())
    let window = try #require(windowGrid()?.plainWindow)
    let row = try #require(menu.trimmedText.firstIndex { $0.hasSuffix("Select All") })
    #expect(try #require(menu.floatingWindow).screenRow + row < window.origin.row)
    click("left", on: menu.id, row: row)
    try await session.waitUntil { $0.state.mode?.name == "visual" && menuGrid() == nil }
    _ = try await session.quit()
    session.harness.expectClean()
  }

  @Test func `nimb-gui edits leave insert mode first`() async throws {
    // Wide enough for the error at the end to fit on one line, without a hit-enter prompt.
    let session = NeovimSession(size: .init(columnsCount: 120, rowsCount: 12))
    try await session.waitUntil { $0.windowGrid != nil }
    let api = session.neovim.api
    func mode() async throws -> String? {
      try await session.lua("return vim.api.nvim_get_mode().mode").string
    }

    _ = try await api.nvimInput(keys: "ccfirst<Esc>ccsecond")
    try await session.expectWindowText(["second"])
    #expect(try await mode() == "i")
    #expect(try await api.nimb(method: "cut") == nil)
    try await api.nimb(method: "undo")
    try await session.expectWindowText(["first", "~"])
    #expect(try await mode() == "n")

    try await api.nimb(method: "redo")
    try await session.expectWindowText(["second", "~"])
    try await api.nimb(method: "undo")
    try await session.expectWindowText(["first", "~"])

    _ = try await api.nvimInput(keys: "osecond<Esc>othird")
    try await session.expectWindowText(["first", "second", "third"])
    try await api.nimb(method: "select_all")
    try await session.waitUntil { _ in true }
    #expect(try await mode() == "V")
    #expect(try await session.lua("return { vim.fn.line('v'), vim.fn.line('.') }") == [1, 3])

    await #expect(throws: NimbNeovimError.self) {
      try await api.nimb(method: "open_folder", parameters: ["/nonexistent/folder"])
    }
    _ = try await session.quit()
    session.harness.expectClean()
  }

  @Test func `the configuration chosen is the one loaded`() async throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "NimbTests \(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let vimrc = directory.appending(path: "my 'vimrc'.vim")
    try "let g:from_vimrc = 1".write(to: vimrc, atomically: true, encoding: .utf8)

    let custom = NeovimSession(vimrc: .custom(vimrc))
    try await custom.waitUntil { $0.windowGrid != nil }
    #expect(try await custom.lua("return vim.g.from_vimrc") == 1)
    _ = try await custom.quit()

    let norc = NeovimSession(vimrc: .norc)
    try await norc.waitUntil { $0.windowGrid != nil }
    #expect(try await norc.lua("return { vim.env.MYVIMRC == nil, vim.o.loadplugins }") == [true, true])
    _ = try await norc.quit()
  }

  @Test func `the system's appearance is there for the config, and followed`() async throws {
    let vimrc = FileManager.default.temporaryDirectory.appending(path: "NimbTests-\(UUID().uuidString).vim")
    defer { try? FileManager.default.removeItem(at: vimrc) }
    try "let g:seen = &background".write(to: vimrc, atomically: true, encoding: .utf8)

    let session = NeovimSession(vimrc: .custom(vimrc), background: .light)
    try await session.waitUntil { $0.windowGrid != nil }
    #expect(try await session.lua("return { vim.g.seen, vim.o.background }") == ["light", "light"])
    let light = session.state.appearance.defaultBackgroundColor

    session.neovim.api.setBackground(.dark)
    try await session.waitUntil { $0.state.appearance.defaultBackgroundColor != light }
    #expect(try await session.lua("return vim.o.background") == "dark")
    _ = try await session.quit()
  }

  @Test func `Neovim starts again after it quits`() async throws {
    let session = NeovimSession()
    try await session.waitUntil { $0.windowGrid != nil }
    let first = try await session.lua("return vim.fn.getpid()")
    _ = try await session.quit()

    session.restart(size: .init(columnsCount: 30, rowsCount: 8))
    try await session.waitUntil { $0.state.outerGrid?.size == .init(columnsCount: 30, rowsCount: 8) }
    #expect(try await session.lua("return vim.fn.getpid()") != first)
    #expect(try await session.quit().status == 0)
  }

  @Test func `the window moves over to another server, which outlives it`() async throws {
    let address = FileManager.default.temporaryDirectory.appending(path: "nimb-\(UUID().uuidString.prefix(8))")
      .path(percentEncoded: false)
    let server = Process()
    server.executableURL = NeovimSession.executableURL
    server.arguments = ["--clean", "--headless", "--listen", address, "+call setline(1, 'on the server')"]
    let homeURL = FileManager.default.temporaryDirectory.appending(path: "NimbTests-\(UUID().uuidString)")
    server.environment = [
      "VIMRUNTIME": NeovimSession.vimRuntimeURL.path(percentEncoded: false),
      "XDG_CACHE_HOME": homeURL.path(percentEncoded: false),
      "XDG_STATE_HOME": homeURL.path(percentEncoded: false),
    ]
    server.standardError = FileHandle.nullDevice
    try server.run()
    defer {
      server.terminate()
      try? FileManager.default.removeItem(atPath: address)
      try? FileManager.default.removeItem(at: homeURL)
    }
    while !FileManager.default.fileExists(atPath: address) {
      try await Task.sleep(for: .milliseconds(10))
    }

    let session = NeovimSession()
    try await session.waitUntil { $0.windowGrid != nil }
    session.neovim.prepareForReattach()
    _ = try await session.quit()
    #expect(session.neovim.consumeExpectedServerExit())
    #expect(!session.neovim.consumeExpectedServerExit())

    try await session.reattach(to: address, size: .init(columnsCount: 50, rowsCount: 10))
    try await session.waitUntil { session in
      session.state.grids.values.contains { $0.trimmedText.first == "on the server" }
    }
    #expect(session.state.outerGrid?.size == .init(columnsCount: 50, rowsCount: 10))
    let window = try await session.lua("return vim.api.nvim_get_current_win()")
    #expect(try await session.neovim.api.nimb(method: "text_offset", parameters: [window]) == 0)
    #expect(server.isRunning)
  }

  @Test func `connect moves the window to a server on TCP, which learns the address it was reached by`() async throws {
    let server = NeovimSession()
    try await server.waitUntil { $0.windowGrid != nil }
    let address = try #require(await server.lua("return vim.fn.serverstart('127.0.0.1:0')").string)

    let session = NeovimSession()
    try await session.waitUntil { $0.windowGrid != nil }
    _ = try? await session.neovim.api.nvimCommand(cmd: "connect \(address)")
    #expect(try await session.termination().status == 0)
    await #expect(throws: NeovimSession.Ended.self) {
      try await session.waitUntil { _ in false }
    }
    let pendingReattach = try #require(session.state.pendingReattach)
    #expect(pendingReattach.address == address)

    _ = try await session.neovim.reattach(to: address, channelConfig: pendingReattach.channelConfig)
    #expect(try await session.lua("return vim.fn.getpid()") == server.lua("return vim.fn.getpid()"))
    let addresses = try await session.lua(
      "return vim.tbl_map(function(ui) return vim.api.nvim_get_chan_info(ui.chan).addr or '' end, vim.api.nvim_list_uis())",
    )
    #expect(addresses.array?.compactMap(\.string).sorted() == ["", address])
    _ = try await server.quit()
  }

  @Test func `restart moves the window to a new server once the old one has quit`() async throws {
    let session = NeovimSession()
    try await session.waitUntil { $0.windowGrid != nil }
    let first = try await session.lua("return vim.fn.getpid()")
    let oldChannelNumber = session.neovim.channelNumber

    _ = try? await session.neovim.api.nvimCommand(cmd: "restart!")
    #expect(try await session.termination().status == 0)
    await #expect(throws: NeovimSession.Ended.self) {
      try await session.waitUntil { _ in false }
    }
    let address = try #require(session.state.pendingReattach?.address)

    try await session.reattach(to: address, size: .init(columnsCount: 50, rowsCount: 10))
    try await session.waitUntil { $0.state.outerGrid?.size == .init(columnsCount: 50, rowsCount: 10) }
    #expect(session.neovim.channelNumber == oldChannelNumber + 1)
    #expect(try await session.lua("return vim.fn.getpid()") != first)
    _ = try? await session.neovim.api.nvimCommand(cmd: "qa!")
  }

  @Test func `a server that will not quit for a restart stays, and there is no other`() async throws {
    let session = NeovimSession()
    try await session.waitUntil { $0.windowGrid != nil }
    _ = try await session.neovim.api.nvimInput(keys: "iunsaved<Esc>")
    try await session.waitUntil { $0.windowGrid?.trimmedText.first == "unsaved" }

    _ = try? await session.neovim.api.nvimCommand(cmd: "restart!")
    try await session.waitUntil { $0.state.pendingReattach != nil }
    let address = try #require(session.state.pendingReattach?.address)
    #expect(try await session.lua("return vim.api.nvim_get_current_line()") == "unsaved")
    #expect(session.windowGrid?.trimmedText.first == "unsaved")

    await #expect(throws: SocketChannel.ConnectionFailure.self) {
      try await session.neovim.reattach(to: address) {
        Issue.record("Connected to a server that should be gone")
      }
    }
    #expect(try await session.quit().status == 0)
  }

  @Test func `moving to a server that is not there fails, and expects no exit any more`() async throws {
    let session = NeovimSession()
    try await session.waitUntil { $0.windowGrid != nil }
    for address in ["/tmp/nimb-no-such-server", "/tmp/" + String(repeating: "long", count: 30)] {
      session.neovim.prepareForReattach()
      let failure = await #expect(throws: SocketChannel.ConnectionFailure.self) {
        try await session.neovim.reattach(to: address)
      }
      #expect(failure?.address == address)
      #expect(!session.neovim.consumeExpectedServerExit())
    }
    _ = try await session.quit()
  }

  @Test func `a Neovim that is killed or never starts says how it ended`() async throws {
    let killed = NeovimSession()
    try await killed.waitUntil { $0.windowGrid != nil }
    let pid = try #require(await killed.lua("return vim.fn.getpid()").integer)
    kill(pid_t(pid), SIGKILL)
    let signal = try await killed.termination()
    #expect(signal.reason == .uncaughtSignal)
    #expect(signal.status == SIGKILL)

    let script = FileManager.default.temporaryDirectory.appending(path: "nimb-\(UUID().uuidString)")
    // The channel closes well before the process is gone, as it can by itself.
    try "#!/bin/sh\necho 'no such library' >&2\nexec <&- >&-\nsleep 0.2\nexit 3\n".write(to: script, atomically: true, encoding: .utf8)
    defer { try? FileManager.default.removeItem(at: script) }
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path(percentEncoded: false))
    let exit = try await NeovimSession(executableURL: script).termination()
    #expect(exit.reason == .exit)
    #expect(exit.status == 3)
    #expect(exit.standardError == "no such library\n")
  }
}
