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

  nonisolated static let executableURL = repositoryURL.appending(path: ".build/package/bin/nvim")

  private nonisolated static let repositoryURL = URL(filePath: #filePath)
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
        vimRuntimeURL: Self.repositoryURL.appending(path: ".build/package/share/nvim/runtime"),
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

  /// Applies what Neovim sends until `condition` holds after a completed frame.
  /// Past the timeout Neovim is told to quit, which ends the wait with `Ended`.
  func waitUntil(timeout: Duration = .seconds(10), _ condition: (NeovimSession) throws -> Bool) async throws {
    let neovim = neovim
    let watchdog = Task {
      try await Task.sleep(for: timeout)
      _ = try? await neovim.api.nvimCommand(cmd: "qa!")
    }
    defer { watchdog.cancel() }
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
}
