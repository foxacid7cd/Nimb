// SPDX-License-Identifier: MIT

import NimbCore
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

  @Test func `redraw batch without flush waits for the one with it`() throws {
    var harness = ReducerHarness()

    #expect(try harness.redraw(Redraw.call("grid_resize", [1, 4, 2])) == nil)
    let frame = try harness.frame(Redraw.line(row: 0, "ab"), Redraw.flush)

    #expect(frame.needFlush)
    #expect(frame.updatedLayoutGridIDs == [1])
    #expect(frame.gridUpdates[1] != nil)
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
