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

  private var notifications: AsyncThrowingStream<[NeovimNotification], any Error>.Iterator
  private var run: Task<Neovim.Termination, any Error>? = nil
  private let homeURL: URL

  var state: State {
    harness.state
  }

  var windowGrid: Grid? {
    state.grids.values.first { $0.plainWindow != nil }
  }

  init(size: IntegerSize = .init(columnsCount: 40, rowsCount: 12)) {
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
    neovim = Neovim(
      workingDirectory: homeURL,
      configuration: .init(
        executableURL: Self.executableURL,
        vimRuntimeURL: Self.vimRuntimeURL,
        nimbModulesURL: Self.repositoryURL.appending(path: "NeovimRuntime/src/nimb-gui"),
        nimbInitURL: Self.repositoryURL.appending(path: "NeovimRuntime/src/init.lua"),
        vimrc: .none,
        environmentOverlay: environment,
        usesLoginShell: false,
      ),
    )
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
          completedFrame = harness.apply(Actions.ApplyUIEvents(uiEvents: uiEvents)) != nil || completedFrame
        case let .customTabline(isCustom):
          neovim.api.setTablineExternal(!isCustom)
        case let .tabline(event):
          completedFrame = harness.apply(Actions.SetTabline(event: event)) != nil || completedFrame
        case .channelClosed:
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
    try await session.waitUntil { $0.state.grids[Grid.CompletionsID]?.isHidden == false }

    _ = try await api.nvimInput(keys: "<C-e><Esc>")
    try await session.waitUntil { $0.state.grids[Grid.CommandLineID]?.isHidden == true }
    #expect(session.state.cursor?.gridID == session.windowGrid?.id)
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
}
