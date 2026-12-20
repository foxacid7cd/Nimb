// SPDX-License-Identifier: MIT

import NimbCore
import NimbNeovim
import Testing

struct UIEventDecodingTests {
  @Test func `events of a newer Neovim are skipped`() throws {
    let events = try Redraw.events([
      Redraw.call("future_event", [1, "anything"]),
      Redraw.call("grid_resize", [1, 80, 24]),
      Redraw.flush,
    ])
    #expect(events == [.gridResize([.init(grid: 1, width: 80, height: 24)]), .flush])
  }

  @Test func `parameters a newer Neovim appends are ignored`() throws {
    let events = try Redraw.events([
      Redraw.call("grid_resize", [1, 80, 24, "appended"], [2, 10, 5]),
      Redraw.call("flush", ["appended"]),
    ])
    #expect(events == [
      .gridResize([.init(grid: 1, width: 80, height: 24), .init(grid: 2, width: 10, height: 5)]),
      .flush,
    ])
  }

  @Test func `missing or mistyped parameters still fail`() {
    #expect(throws: (any Error).self) { try Redraw.events([Redraw.call("grid_resize", [1, 80])]) }
    #expect(throws: (any Error).self) { try Redraw.events([Redraw.call("grid_resize", [1, "80", 24])]) }
  }
}
