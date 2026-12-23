// SPDX-License-Identifier: MIT

import Foundation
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

  /// Every event the bundled Neovim lists, with a value of each parameter's type.
  @Test(.enabled(if: NeovimSession.isAvailable, "run 'make neovim' first"))
  func `every event of the bundled Neovim decodes`() async throws {
    let process = Process()
    process.executableURL = NeovimSession.executableURL
    process.arguments = ["--api-info"]
    let info = try #require(await Unpacker().unpack(process.runForOutput()).first?.dictionary)
    let events = try #require(info["ui_events"]?.array).compactMap(\.dictionary)
    #expect(events.count > 50)

    let samples: [String: Value] = [
      "Array": [], "Boolean": true, "Buffer": Redraw.buffer(1), "Dict": [:], "Dictionary": [:], "Float": .float(0.5),
      "Integer": 7, "Object": "any", "String": "text", "Tabpage": Redraw.tabpage(1), "Window": Redraw.window(1),
    ]
    for event in events {
      let name = try #require(event["name"]?.string)
      let parameters = try #require(event["parameters"]?.array).map { parameter in
        let type = try #require(parameter.array?.first?.string)
        return try #require(samples[type], "\(name) has a parameter of type \(type)")
      }
      #expect(try Redraw.events([.array([.string(name), .array(parameters)])]).count == 1, "\(name) is skipped")
      if !parameters.isEmpty {
        #expect(throws: Failure.self, "\(name) without its last parameter") {
          try Redraw.events([.array([.string(name), .array(parameters.dropLast())])])
        }
        #expect(throws: Failure.self, "\(name) without a list of parameters") {
          try Redraw.events([.array([.string(name), 1])])
        }
      }
    }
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
    #expect(throws: Failure.self) { try Redraw.events([Redraw.call("grid_resize", [1, 80])]) }
    #expect(throws: Failure.self) { try Redraw.events([Redraw.call("grid_resize", [1, "80", 24])]) }
  }

  @Test func `a failure names the event and shows only its parameters`() throws {
    let failure = try #require(#expect(throws: Failure.self) {
      try Redraw.events([
        Redraw.call("grid_line", [1, 0, 0, Redraw.cells("unrelated"), false]),
        Redraw.call("grid_resize", [1, 80, 24], [2, "80", 24]),
        Redraw.flush,
      ])
    })
    #expect(failure.message.hasPrefix("invalid grid_resize event\n"))
    #expect(failure.message.contains("\"80\""))
    #expect(!failure.message.contains("unrelated"))
  }
}
