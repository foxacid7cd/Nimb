// SPDX-License-Identifier: MIT

import Foundation
import NimbCore
import NimbNeovim
import NimbState
import Testing

@MainActor
struct WindowEventsTests {
  @Test func `win_pos places a window on the outer grid`() throws {
    var harness = try harness()

    let frame = try harness.frame(Redraw.call("win_pos", [2, Redraw.window(5), 1, 2, 8, 4]), Redraw.flush)

    let window = try #require(harness.state.grids[2]?.plainWindow)
    #expect(window.id == References.Window(data: Data([5])))
    #expect(window.origin == IntegerPoint(column: 2, row: 1))
    #expect(window.size == IntegerSize(columnsCount: 8, rowsCount: 4))
    #expect(harness.state.grids[2]?.isHidden == false)
    #expect(harness.state.gridsHierarchy.allNodes[2]?.parent == Grid.OuterID)
    #expect(frame.updatedLayoutGridIDs.contains(2))
    #expect(frame.isGridsHierarchyUpdated)
    harness.expectClean()
  }

  @Test func `win_float_pos hangs a float off its anchor grid`() throws {
    var harness = try harness()
    try harness.redraw(Redraw.call("win_pos", [2, Redraw.window(5), 0, 0, 8, 4]), Redraw.flush)

    try harness.redraw(floatPosition(grid: 3, window: 6, anchorGrid: 2, row: 3, column: 4), Redraw.flush)

    let float = try #require(harness.state.grids[3]?.floatingWindow)
    #expect(float.anchorGridID == 2)
    #expect(float.screenRow == 3)
    #expect(float.screenColumn == 4)
    #expect(float.zIndex == 50)
    #expect(float.compositingIndex == 2)
    #expect(float.isFocusable)
    #expect(harness.state.gridsHierarchy.allNodes[3]?.parent == 2)
    #expect(harness.state.gridsHierarchy.allNodes[2]?.children.contains(3) == true)
    harness.expectClean()
  }

  @Test func `the popup menu takes the mouse, though Neovim sends that it does not`() throws {
    var harness = try harness()
    try harness.redraw(
      Redraw.call("win_pos", [2, Redraw.window(5), 0, 0, 8, 4]),
      floatPosition(grid: 3, window: 0xFF, anchorGrid: 2, row: 3, column: 4, takesMouse: false),
      Redraw.flush,
    )
    #expect(harness.state.grids[3]?.floatingWindow?.isPopupMenu == true)
    #expect(harness.state.grids[3]?.isFocusable == true)
    harness.expectClean()
  }

  @Test func `win_external_pos gives a grid a window of its own`() throws {
    var harness = try harness()
    let frame = try harness.frame(
      Redraw.call("win_pos", [2, Redraw.window(5), 0, 0, 8, 4]),
      Redraw.call("win_external_pos", [3, Redraw.window(6)]),
      Redraw.call("grid_cursor_goto", [3, 0, 0]),
      Redraw.flush,
    )
    #expect(frame.updatedLayoutGridIDs.contains(3))
    #expect(harness.state.externalGridIDs == [3])
    #expect(harness.state.grids[3]?.textWindowID == References.Window(data: Data([6])))
    #expect(harness.state.rootGridID(of: 3) == 3)
    #expect(harness.state.rootGridID(of: 2) == Grid.OuterID)
    #expect(harness.state.cursorWindowGridID == 3)

    try harness.redraw(Redraw.call("win_float_pos", [3, Redraw.window(6), "NW", 1, .float(0), .float(0), true, 50, 1, 0, 0]), Redraw.flush)
    #expect(harness.state.externalGridIDs.isEmpty)
    #expect(harness.state.rootGridID(of: 3) == Grid.OuterID)

    try harness.redraw(Redraw.call("win_external_pos", [3, Redraw.window(6)]), Redraw.call("win_close", [3]), Redraw.flush)
    #expect(harness.state.externalGridIDs.isEmpty)
    harness.expectClean()
  }

  @Test func `a float past the edge of its external window is detached, yet belongs to it`() throws {
    var harness = try harness()
    func popup(row: Int, column: Int) -> Value {
      Redraw.call("win_float_pos", [
        3, Redraw.window(0xFF), "NW", 2, .float(0), .float(0), false, 100, 1, .integer(row), .integer(column),
      ])
    }
    try harness.redraw(Redraw.call("win_external_pos", [2, Redraw.window(5)]), popup(row: 2, column: 2), Redraw.flush)
    #expect(harness.state.detachedGridIDs(ofWindowWithGridID: 2).isEmpty)
    #expect(harness.state.rootGridID(of: 3) == 2)

    for (row, column) in [(3, 2), (2, 3)] {
      try harness.redraw(popup(row: row, column: column), Redraw.flush)
      #expect(harness.state.detachedGridIDs(ofWindowWithGridID: 2) == [3])
      #expect(harness.state.rootGridID(of: 3) == 3)
      #expect(harness.state.windowGridID(of: 3) == 2)
    }

    // In the main window there is nothing to be detached from.
    try harness.redraw(Redraw.call("win_pos", [2, Redraw.window(5), 0, 0, 8, 4]), Redraw.flush)
    #expect(harness.state.rootGridID(of: 3) == Grid.OuterID)
    harness.expectClean()
  }

  @Test func `focus leaves an external window for the last window, or else the first split`() throws {
    var harness = try harness()
    try harness.redraw(
      Redraw.call("win_pos", [2, Redraw.window(5), 0, 0, 8, 4]),
      floatPosition(grid: 3, window: 6, anchorGrid: 2, row: 1, column: 1),
      Redraw.flush,
    )
    #expect(harness.state.gridToFocus(preferring: 3) == 3)
    #expect(harness.state.gridToFocus(preferring: nil) == 2)

    try harness.redraw(Redraw.call("win_hide", [3]), Redraw.flush)
    #expect(harness.state.gridToFocus(preferring: 3) == 2)
    harness.expectClean()
  }

  @Test func `win_hide hides the grid and takes it out of the hierarchy`() throws {
    var harness = try harness()
    try harness.redraw(Redraw.call("win_pos", [2, Redraw.window(5), 0, 0, 8, 4]), Redraw.flush)

    try harness.redraw(Redraw.call("win_hide", [2]), Redraw.flush)

    #expect(harness.state.grids[2]?.isHidden == true)
    #expect(harness.state.gridsHierarchy.allNodes[2] == nil)
    harness.expectClean()
  }

  @Test func `win_close forgets the window and its viewport`() throws {
    var harness = try harness()
    try harness.redraw(
      Redraw.call("win_pos", [2, Redraw.window(5), 0, 0, 8, 4]),
      Redraw.call("win_viewport", [2, Redraw.window(5), 0, 4, 1, 0, 100, 0]),
      Redraw.flush,
    )

    let frame = try harness.frame(Redraw.call("win_close", [2]), Redraw.flush)

    #expect(harness.state.grids[2]?.associatedWindow == nil)
    #expect(harness.state.viewports[2] == nil)
    #expect(harness.state.gridsHierarchy.allNodes[2] == nil)
    #expect(frame.updatedViewportGridIDs.contains(2))
    harness.expectClean()
  }

  @Test func `window events for a missing grid spare the rest of the batch`() throws {
    var harness = try harness()

    try harness.redraw(
      Redraw.call("win_pos", [9, Redraw.window(9), 0, 0, 1, 1], [2, Redraw.window(5), 1, 1, 8, 4]),
      Redraw.flush,
    )

    #expect(harness.state.grids[2]?.plainWindow?.origin == IntegerPoint(column: 1, row: 1))
  }

  @Test func `grid_line for a missing grid spares the rest of the batch`() throws {
    var harness = try harness()

    try harness.redraw(
      Redraw.call("grid_line", [9, 0, 0, Redraw.cells("x"), false], [2, 0, 0, Redraw.cells("ok"), false]),
      Redraw.flush,
    )

    #expect(harness.state.grids[2]?.text.first?.hasPrefix("ok") == true)
    #expect(harness.errors.messages.count == 1)
  }

  @Test func `msg_set_pos floats the message grid under the outer one`() throws {
    var harness = try harness()

    try harness.redraw(Redraw.call("msg_set_pos", [3, 7, true, "─", 200, 9]), Redraw.flush)

    let float = try #require(harness.state.grids[3]?.floatingWindow)
    #expect(float.anchorGridID == Grid.OuterID)
    #expect(float.screenRow == 7)
    #expect(float.zIndex == 200)
    #expect(float.compositingIndex == 9)
    #expect(float.messageSeparator == "─")
    #expect(harness.state.gridsHierarchy.allNodes[3]?.parent == Grid.OuterID)
    harness.expectClean()
  }

  @Test(arguments: [(false, 7), (true, 0)])
  func `msg_set_pos draws the separator only for scrolled messages below the top`(scrolled: Bool, row: Int) throws {
    var harness = try harness()

    try harness.redraw(Redraw.call("msg_set_pos", [3, .integer(row), .boolean(scrolled), "─", 200, 9]), Redraw.flush)

    #expect(harness.state.grids[3]?.floatingWindow?.messageSeparator == nil)
  }

  @Test func `msg_set_pos past the last row hides the message grid`() throws {
    var harness = try harness()
    try harness.redraw(Redraw.call("msg_set_pos", [3, 7, false, "", 200, 9]), Redraw.flush)

    try harness.redraw(Redraw.call("msg_set_pos", [3, 10, false, "", 200, 9]), Redraw.flush)

    #expect(harness.state.grids[3]?.isHidden == true)
    #expect(harness.state.gridsHierarchy.allNodes[3] == nil)
    harness.expectClean()
  }

  @Test func `win_viewport reports a scroll only within the same lines`() throws {
    var harness = ReducerHarness()
    _ = try harness.frame(
      Redraw.call("grid_resize", [1, 10, 6]),
      Redraw.call("win_viewport", [2, Redraw.window(5), 0, 4, 1, 0, 200, 0]),
      Redraw.flush,
    )

    let jump = try harness.frame(Redraw.call("win_viewport", [2, Redraw.window(5), 150, 154, 151, 0, 200, 150]), Redraw.flush)
    #expect(jump.viewportScrolls == [2: 150])

    let otherBuffer = try harness.frame(Redraw.call("win_viewport", [2, Redraw.window(5), 0, 4, 1, 0, 90, -150]), Redraw.flush)
    #expect(otherBuffer.viewportScrolls.isEmpty)
    harness.expectClean()
  }

  @Test func `win_viewport and its margins are kept per grid`() throws {
    var harness = try harness()

    let frame = try harness.frame(
      Redraw.call("win_viewport", [2, Redraw.window(5), 10, 14, 12, 3, 200, -2]),
      Redraw.call("win_viewport_margins", [2, Redraw.window(5), 1, 2, 3, 4]),
      Redraw.flush,
    )

    let viewport = try #require(harness.state.viewports[2])
    #expect(viewport.topLine == 10)
    #expect(viewport.bottomLine == 14)
    #expect(viewport.cursorLine == 12)
    #expect(viewport.cursorColumn == 3)
    #expect(viewport.lineCount == 200)
    #expect(viewport.scrollDelta == -2)
    let margins = try #require(harness.state.viewportMargins[2])
    #expect([margins.top, margins.bottom, margins.left, margins.right] as [Int] == [1, 2, 3, 4])
    #expect(frame.updatedViewportGridIDs == [2])
    harness.expectClean()
  }

  /// An outer grid with grid 2 and grid 3 resized but not yet placed.
  private func harness() throws -> ReducerHarness {
    var harness = ReducerHarness()
    try harness.redraw(
      Redraw.call("grid_resize", [1, 20, 10], [2, 8, 4], [3, 6, 2]),
      Redraw.flush,
    )
    return harness
  }

  private func floatPosition(
    grid: Int,
    window: UInt8,
    anchorGrid: Int,
    row: Int,
    column: Int,
    takesMouse: Bool = true,
  )
  -> Value {
    Redraw.call("win_float_pos", [
      .integer(grid), Redraw.window(window), "NW", .integer(anchorGrid), .float(0), .float(0), .boolean(takesMouse),
      50, 2, .integer(row), .integer(column),
    ])
  }
}

@MainActor
struct TablineEventsTests {
  @Test func `first tabline_update sets every part`() throws {
    var harness = ReducerHarness()

    let frame = try harness.frame(tablineUpdate(current: 2, tabs: [(1, "a"), (2, "b")]), Redraw.flush)

    let tabline = try #require(harness.state.tabline)
    #expect(tabline.tabpages.map(\.name) == ["a", "b"])
    #expect(tabline.currentTabpageID == References.Tabpage(data: Data([2])))
    #expect(tabline.buffers.map(\.name) == ["main.swift"])
    #expect(frame.tabline.isTabpagesUpdated)
    #expect(frame.tabline.isBuffersUpdated)
    #expect(frame.tabline.isSelectedTabpageUpdated)
    #expect(frame.tabline.isSelectedBufferUpdated)
    harness.expectClean()
  }

  @Test func `renamed tab updates only its content`() throws {
    var harness = ReducerHarness()
    try harness.redraw(tablineUpdate(current: 2, tabs: [(1, "a"), (2, "b")]), Redraw.flush)

    let frame = try harness.frame(tablineUpdate(current: 2, tabs: [(1, "a"), (2, "c")]), Redraw.flush)

    #expect(frame.tabline.isTabpagesContentUpdated)
    #expect(!frame.tabline.isTabpagesUpdated)
    #expect(!frame.tabline.isSelectedTabpageUpdated)
    #expect(!frame.tabline.isBuffersUpdated)
    harness.expectClean()
  }

  @Test func `switching tabs updates only the selection`() throws {
    var harness = ReducerHarness()
    try harness.redraw(tablineUpdate(current: 2, tabs: [(1, "a"), (2, "b")]), Redraw.flush)

    let frame = try harness.frame(tablineUpdate(current: 1, tabs: [(1, "a"), (2, "b")]), Redraw.flush)

    #expect(frame.tabline.isSelectedTabpageUpdated)
    #expect(!frame.tabline.isTabpagesUpdated)
    #expect(!frame.tabline.isTabpagesContentUpdated)
    harness.expectClean()
  }

  @Test func `malformed tab is an error`() throws {
    var harness = ReducerHarness()

    try harness.redraw(
      Redraw.call("tabline_update", [Redraw.tabpage(1), [["name": "no id"]], Redraw.buffer(1), []]),
      Redraw.flush,
    )

    #expect(harness.errors.messages.count == 1)
    #expect(harness.state.tabline == nil)
  }

  private func tablineUpdate(current: UInt8, tabs: [(UInt8, String)], buffer: UInt8 = 1) -> Value {
    Redraw.call("tabline_update", [
      Redraw.tabpage(current),
      .array(tabs.map { ["tab": Redraw.tabpage($0.0), "name": .string($0.1)] }),
      Redraw.buffer(buffer),
      [["buffer": Redraw.buffer(1), "name": "main.swift"]],
    ])
  }
}

@MainActor
struct StateEventsTests {
  @Test func `mode_info_set and mode_change pick the cursor style`() throws {
    var harness = ReducerHarness()
    try harness.redraw(Redraw.call("grid_resize", [1, 4, 2]), Redraw.call("grid_cursor_goto", [1, 0, 1]), Redraw.flush)

    let frame = try harness.frame(
      Redraw.call("mode_info_set", [true, [["cursor_shape": "block"], ["cursor_shape": "vertical", "cell_percentage": 25]]]),
      Redraw.call("mode_change", ["insert", 1]),
      Redraw.flush,
    )

    #expect(harness.state.modeInfo?.cursorStyles.count == 2)
    #expect(harness.state.currentCursorStyle?.cursorShape == .vertical)
    #expect(frame.isCursorUpdated)
    #expect(frame.gridUpdates[1] != nil)
    harness.expectClean()
  }

  @Test func `mode past the known styles has no cursor style`() throws {
    var harness = ReducerHarness()

    try harness.redraw(
      Redraw.call("mode_info_set", [true, [["cursor_shape": "block"]]]),
      Redraw.call("mode_change", ["visual", 4]),
      Redraw.flush,
    )

    #expect(harness.state.currentCursorStyle == nil)
    harness.expectClean()
  }

  @Test func `restart and connect ask to reattach`() throws {
    var harness = ReducerHarness()

    try harness.redraw(Redraw.call("restart", ["/tmp/nvim.sock", ["rpc": true]]), Redraw.flush)
    #expect(harness.state.pendingReattach == .init(address: "/tmp/nvim.sock", channelConfig: ["rpc": true], isRestart: true))

    try harness.redraw(Redraw.call("connect", ["127.0.0.1:6666"]), Redraw.flush)
    #expect(harness.state.pendingReattach == .init(address: "127.0.0.1:6666", channelConfig: ["addr": "127.0.0.1:6666"]))
    harness.expectClean()
  }

  @Test func `chdir keeps the last directory of the batch`() throws {
    var harness = ReducerHarness()

    try harness.redraw(Redraw.call("chdir", ["/tmp"], ["/usr"]), Redraw.flush)

    #expect(harness.state.workingDirectory == "/usr")
  }

  @Test func `hl_group_set observes only the groups Nimb draws`() throws {
    var harness = ReducerHarness()

    let frame = try harness.frame(Redraw.call("hl_group_set", ["Pmenu", 12], ["Comment", 13]), Redraw.flush)

    #expect(harness.state.appearance.observedHighlights[.pmenu] == 12)
    #expect(frame.updatedObservedHighlightNames == [.pmenu])
    harness.expectClean()
  }

  @Test func `hl_attr_define info names observed groups`() throws {
    var harness = ReducerHarness()

    try harness.redraw(
      Redraw.call("hl_attr_define", [7, ["bold": true], [:], [["hi_name": "TabLineSel", "id": 7], ["hi_name": "Comment", "id": 8]]]),
      Redraw.flush,
    )

    #expect(harness.state.appearance.observedHighlights[.tabLineSel] == 7)
    #expect(harness.state.appearance.observedHighlights.count == 1)
    harness.expectClean()
  }

  @Test func `bells ring for one frame`() throws {
    var harness = ReducerHarness()

    let rung = try harness.frame(Redraw.call("bell", []), Redraw.call("visual_bell", []), Redraw.flush)
    let next = try harness.frame(Redraw.flush)

    #expect(rung.isBellRung)
    #expect(rung.isVisualBellRung)
    #expect(!next.isBellRung)
  }

  @Test func `error_exit records the status`() throws {
    var harness = ReducerHarness()

    let frame = try harness.frame(Redraw.call("error_exit", [2, ""]), Redraw.flush)

    #expect(harness.state.errorExitStatus == 2)
    #expect(frame.isErrorExitStatusUpdated)
    harness.expectClean()
  }
}
