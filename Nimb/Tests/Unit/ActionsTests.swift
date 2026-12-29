// SPDX-License-Identifier: MIT

import AppKit
import Foundation
import NimbCore
import NimbState
import Testing

@MainActor
struct ActionsTests {
  @Test func `resetting forgets the grids and tells what to redraw`() throws {
    var harness = ReducerHarness()
    try harness.redraw(
      Redraw.call("grid_resize", [1, 4, 2], [2, 4, 2]),
      Redraw.call("win_viewport", [2, Redraw.window(5), 0, 2, 0, 0, 2, 0]),
      Redraw.call("set_title", ["old"]),
      Redraw.flush,
    )

    let frame = try harness.frame(Actions.ResetState(initialState: State(font: Font())))

    #expect(harness.state.grids.isEmpty)
    #expect(harness.state.title == nil)
    #expect(frame.destroyedGridIDs == [1, 2])
    #expect(frame.updatedViewportGridIDs == [2])
    harness.expectClean()
  }

  @Test func `debug switches turn on and off`() throws {
    var harness = ReducerHarness()
    #expect(try harness.frame(Actions.ToggleCoreGraphicsRendering()).isDebugUpdated)
    #expect(try harness.frame(Actions.ToggleFrameStatsLogging()).isDebugUpdated)
    #expect(harness.state.debug == .init(isCoreGraphicsRenderingEnabled: true, isFrameStatsLoggingEnabled: true))
    harness.apply(Actions.ToggleCoreGraphicsRendering())
    #expect(harness.state.debug == .init(isFrameStatsLoggingEnabled: true))
    harness.expectClean()
  }

  @Test func `debug settings saved before a switch existed still load`() throws {
    let debug = try JSONDecoder().decode(State.Debug.self, from: Data(#"{"isFrameStatsLoggingEnabled": true}"#.utf8))
    #expect(debug == .init(isFrameStatsLoggingEnabled: true))
    #expect(try JSONDecoder().decode(State.Debug.self, from: JSONEncoder().encode(debug)) == debug)
  }

  @Test func `a closed channel ends the frame it left open`() throws {
    var harness = ReducerHarness()
    #expect(try harness.redraw(Redraw.call("set_title", ["unfinished"])) == nil)

    let frame = try harness.frame(Actions.SetClosedChannel(number: 3))

    #expect(harness.state.closedChannelNumber == 3)
    #expect(frame.isClosedChannelUpdated)
    #expect(frame.isTitleUpdated)
    harness.expectClean()
  }

  @Test func `setting what is already set is no frame`() throws {
    var harness = ReducerHarness()
    let url = URL(filePath: "/a.txt")

    #expect(try harness.frame(Actions.SetVimEntered()).isVimEnteredUpdated)
    #expect(harness.apply(Actions.SetVimEntered()) == nil)
    #expect(try harness.frame(Actions.SetDocument(url: url)).isDocumentUpdated)
    #expect(harness.state.documentURL == url)
    #expect(harness.apply(Actions.SetDocument(url: url)) == nil)
    harness.expectClean()
  }

  @Test func `unsaved changes are a frame once they start and end`() throws {
    var harness = ReducerHarness()
    #expect(harness.apply(Actions.SetModified(value: false)) == nil)
    #expect(try harness.frame(Actions.SetModified(value: true)).isModifiedUpdated)
    #expect(harness.state.isModified)
    #expect(harness.apply(Actions.SetModified(value: true)) == nil)
    harness.expectClean()
  }

  @Test func `progress is that of all running tasks`() throws {
    var harness = ReducerHarness()
    func report(_ id: String, _ percent: Int?, isRunning: Bool = true) -> State.Progress? {
      harness.apply(Actions.SetProgress(value: .init(id: id, isRunning: isRunning, percent: percent)))
      return harness.state.progress
    }

    #expect(report("a", nil, isRunning: false) == nil)
    #expect(report("a", nil) == .indeterminate)
    #expect(report("b", 20) == .fraction(0.2))
    #expect(report("a", 60) == .fraction(0.4))
    #expect(report("b", 100, isRunning: false) == .fraction(0.6))
    #expect(report("a", nil, isRunning: false) == nil)

    #expect(report("c", 10) == .fraction(0.1))
    #expect(try harness.frame(Actions.ClearProgress()).isProgressUpdated)
    #expect(harness.state.progress == nil)
    #expect(harness.apply(Actions.ClearProgress()) == nil)
    harness.expectClean()
  }

  @Test func `a new font replaces the pending one`() throws {
    var harness = ReducerHarness()
    let pending = try font("Menlo", 20)
    let chosen = try font("Menlo", 15)
    harness.apply(Actions.SetFontOnResize(value: pending, outerGridSize: .init(columnsCount: 4, rowsCount: 2)))
    #expect(harness.state.latestFont == pending)

    #expect(try harness.frame(Actions.SetFont(value: chosen)).isFontUpdated)

    #expect(harness.state.font == chosen)
    #expect(harness.state.latestFont == chosen)
    harness.expectClean()
  }

  @Test func `ligatures change for the font shown and the one pending`() throws {
    var harness = ReducerHarness()
    harness.apply(Actions.SetFontOnResize(value: harness.state.font, outerGridSize: .init(columnsCount: 4, rowsCount: 2)))

    #expect(try harness.frame(Actions.SetLigaturesEnabled(value: false)).isFontUpdated)

    #expect(!harness.state.font.isLigaturesEnabled)
    #expect(!harness.state.latestFont.isLigaturesEnabled)
    #expect(harness.apply(Actions.SetLigaturesEnabled(value: false)) == nil)
    harness.expectClean()
  }

  @Test func `thin strokes change for the font shown and the one pending`() throws {
    var harness = ReducerHarness()
    harness.apply(Actions.SetFontOnResize(value: harness.state.font, outerGridSize: .init(columnsCount: 4, rowsCount: 2)))

    #expect(try harness.frame(Actions.SetThinStrokes(value: .always)).isFontUpdated)

    #expect(harness.state.font.thinStrokes == .always)
    #expect(harness.state.latestFont.thinStrokes == .always)
    #expect(harness.apply(Actions.SetThinStrokes(value: .always)) == nil)
    harness.expectClean()
  }

  private func font(_ name: String, _ size: Double) throws -> Font {
    try Font(#require(NSFont(name: name, size: size)))
  }
}
