// SPDX-License-Identifier: MIT

import NimbCore
import NimbNeovim
import NimbState
import Testing

@MainActor
struct ReducerTests {
  private struct SetTitleSilently: Action {
    func apply(to state: inout State, handleError: @Sendable (Error) -> Void) -> State.Updates {
      state.title = "silent"
      return .init(needFlush: true)
    }
  }

  @Test func `merging updates keeps every flag`() {
    func unsetFlags(of value: Any) -> [String] {
      Mirror(reflecting: value).children.filter { $0.value as? Bool == false }.compactMap(\.label)
    }
    let all = State.Updates(
      needFlush: true,
      isFromRedrawBatch: true,
      isRawOptionsUpdated: true,
      isDebugUpdated: true,
      isModeUpdated: true,
      isTitleUpdated: true,
      isFontUpdated: true,
      isAppearanceUpdated: true,
      isHighlightsUpdated: true,
      isCursorUpdated: true,
      tabline: .init(
        isTabpagesUpdated: true,
        isTabpagesContentUpdated: true,
        isBuffersUpdated: true,
        isSelectedTabpageUpdated: true,
        isSelectedBufferUpdated: true,
      ),
      isGridsHierarchyUpdated: true,
      isCursorBlinkingPhaseUpdated: true,
      isBusyUpdated: true,
      isMouseOnUpdated: true,
      isApplicationActiveUpdated: true,
      isWindowKeyUpdated: true,
      isErrorExitStatusUpdated: true,
      isPendingReattachUpdated: true,
      isClosedChannelUpdated: true,
      isDocumentUpdated: true,
      isVimEnteredUpdated: true,
      isBellRung: true,
      isVisualBellRung: true,
      isStatusUpdated: true,
      isProgressUpdated: true,
      isModifiedUpdated: true,
      isImagesUpdated: true,
      isMenuUpdated: true,
      isCommandLinePanelUpdated: true,
      isMessageCardsUpdated: true,
      messageHistory: .init(entries: [], prevCmd: true),
    )
    #expect(unsetFlags(of: all).isEmpty && unsetFlags(of: all.tabline).isEmpty)

    var merged = State.Updates()
    merged.formUnion(all)
    #expect(unsetFlags(of: merged).isEmpty && unsetFlags(of: merged.tabline).isEmpty)
    #expect(merged.messageHistory == all.messageHistory)
  }

  @Test func `redraw batch without flush waits for the one with it`() throws {
    var harness = ReducerHarness()

    #expect(try harness.redraw(Redraw.call("grid_resize", [1, 4, 2])) == nil)
    let frame = try harness.frame(Redraw.line(row: 0, "ab"), Redraw.flush)

    #expect(frame.needFlush)
    #expect(frame.updatedLayoutGridIDs == [1])
    #expect(frame.gridUpdates[1] != nil)
    harness.expectClean()
  }

  @Test func `pending font arrives with the grid resized for it`() throws {
    var harness = ReducerHarness()
    _ = try harness.frame(Redraw.call("grid_resize", [1, 8, 4]), Redraw.flush)
    let font = harness.state.font
    let larger = font.withLineSpace(4)
    let largest = font.withLineSpace(8)

    harness.apply(Actions.SetFontOnResize(value: larger, outerGridSize: .init(columnsCount: 8, rowsCount: 3)))
    harness.apply(Actions.SetFontOnResize(value: largest, outerGridSize: .init(columnsCount: 8, rowsCount: 2)))
    #expect(harness.state.font == font)
    #expect(harness.state.latestFont == largest)

    let first = try harness.frame(Redraw.call("grid_resize", [1, 8, 3]), Redraw.flush)
    #expect(first.isFontUpdated)
    #expect(harness.state.font == larger)

    let second = try harness.frame(Redraw.call("grid_resize", [1, 8, 2]), Redraw.flush)
    #expect(second.isFontUpdated)
    #expect(harness.state.font == largest)
    #expect(harness.state.pendingFonts.isEmpty)
    harness.expectClean()
  }

  @Test func `pending font applies without its resize when told to`() throws {
    var harness = ReducerHarness()
    _ = try harness.frame(Redraw.call("grid_resize", [1, 8, 4]), Redraw.flush)
    let font = harness.state.font.withLineSpace(4)

    harness.apply(Actions.SetFontOnResize(value: font, outerGridSize: .init(columnsCount: 8, rowsCount: 3)))
    let frame = try harness.frame(Actions.ApplyPendingFont(value: font))
    #expect(frame.isFontUpdated)
    #expect(harness.state.font == font)
    #expect(harness.apply(Actions.ApplyPendingFont(value: font)) == nil)
    harness.expectClean()
  }

  @Test func `action in the middle of a frame waits for its flush`() throws {
    var harness = ReducerHarness()

    try harness.redraw(Redraw.call("grid_resize", [1, 4, 2]))
    #expect(harness.apply(Actions.SetApplicationActive(value: true)) == nil)
    let frame = try harness.frame(Redraw.flush)

    #expect(frame.isApplicationActiveUpdated)
    #expect(frame.updatedLayoutGridIDs == [1])
    harness.expectClean()
  }

  @Test func `a moved cursor shows in the same frame even mid-blink`() throws {
    var harness = ReducerHarness()
    try harness.redraw(Redraw.call("grid_resize", [1, 4, 2]), Redraw.call("grid_cursor_goto", [1, 0, 0]), Redraw.flush)
    _ = try harness.frame(Actions.SetCursorBlinkingPhase(value: false))

    let frame = try harness.frame(Redraw.call("grid_cursor_goto", [1, 1, 2]), Redraw.flush)

    #expect(frame.isCursorBlinkingPhaseUpdated)
    #expect(harness.state.cursorBlinkingPhase)
  }

  @Test func `showing a cursor already shown is no frame`() throws {
    var harness = ReducerHarness()
    try harness.redraw(Redraw.call("grid_resize", [1, 4, 2]), Redraw.flush)

    #expect(harness.apply(Actions.SetCursorBlinkingPhase(value: true))?.needFlush != true)
  }

  @Test func `blinking redraws only the grids with text that blinks`() throws {
    var harness = ReducerHarness()
    try harness.redraw(
      Redraw.call("grid_resize", [1, 4, 2], [2, 4, 2]),
      Redraw.call("hl_attr_define", [1, ["blink": true], [:], []]),
      Redraw.line(grid: 1, row: 0, "text"),
      Redraw.line(grid: 2, row: 0, "text", highlightID: 1),
      Redraw.flush,
    )

    let frame = try harness.frame(Actions.SetTextBlinkingPhase(value: false))
    #expect(Array(frame.gridUpdates.keys) == [2])
    #expect(harness.state.appearance.isTextHidden(for: 1))

    _ = try harness.frame(Actions.SetTextBlinkingPhase(value: true))
    try harness.redraw(Redraw.line(grid: 2, row: 0, "text"), Redraw.flush)
    #expect(harness.apply(Actions.SetTextBlinkingPhase(value: false))?.needFlush != true)
    harness.expectClean()
  }

  @Test func `action between frames renders at once`() throws {
    var harness = ReducerHarness()

    try harness.redraw(Redraw.call("grid_resize", [1, 4, 2]), Redraw.flush)
    let frame = try harness.frame(Actions.SetApplicationActive(value: true))

    #expect(frame.isApplicationActiveUpdated)
    #expect(frame.updatedLayoutGridIDs.isEmpty)
    #expect(harness.state.isApplicationActive)
  }

  @Test func `next frame starts without the updates already rendered`() throws {
    var harness = ReducerHarness()

    try harness.redraw(Redraw.call("grid_resize", [1, 4, 2]), Redraw.flush)
    let frame = try harness.frame(Redraw.call("busy_start", []), Redraw.flush)

    #expect(frame.isBusyUpdated)
    #expect(frame.updatedLayoutGridIDs.isEmpty)
    #expect(frame.gridUpdates.isEmpty)
  }

  @Test func `undeclared change is reported`() {
    var harness = ReducerHarness()

    harness.apply(SetTitleSilently())

    #expect(harness.undeclared == ["title"])
  }

  @Test func `declared change is not reported`() {
    var harness = ReducerHarness()

    harness.apply(Actions.SetWindowKey(value: true))

    harness.expectClean()
    #expect(harness.state.isWindowKey)
  }
}
