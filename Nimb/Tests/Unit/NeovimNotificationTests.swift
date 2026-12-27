// SPDX-License-Identifier: MIT

import Foundation
import NimbCore
import NimbNeovim
import Testing

@Suite(.timeLimit(.minutes(1)))
struct NeovimNotificationTests {
  @Test(arguments: [
    ("redraw", [["flush", []]], .redraw([.flush])),
    ("nvim_error_event", [1, "Invalid"], .nvimErrorEvent(.init(error: .validation, message: "Invalid"))),
    ("nimb_document", ["/a.txt"], .document("/a.txt")),
    ("nimb_document", [.nil], .document(nil)),
    ("nimb_custom_tabline", [true], .customTabline(true)),
    ("nimb_custom_tabline", [false], .customTabline(false)),
    ("nimb_modified", [true], .modified(true)),
    ("nimb_modified", [false], .modified(false)),
    ("nimb_progress", ["1", true, 40], .progress(.init(id: "1", isRunning: true, percent: 40))),
    ("nimb_progress", ["1", true, 140], .progress(.init(id: "1", isRunning: true, percent: 100))),
    ("nimb_progress", ["a.b", false, .nil], .progress(.init(id: "a.b", isRunning: false))),
    (
      "nimb_image",
      [9, 2, 3, 40, .nil, .nil, 5, "UE5H"],
      .image(.init(id: 9, placement: .init(row: 1, column: 2, columnsCount: 40, windowID: .init(data: Data([5]))), data: Data("PNG".utf8))),
    ),
    ("nimb_image", [9, .nil, .nil, .nil, 5, 6, .nil, .nil], .image(.init(id: 9, placement: .init(rowsCount: 5, zIndex: 6)))),
    ("nimb_image_removed", [9], .imageRemoved(9)),
    (
      "nimb_cursors",
      [0x112233, .nil, [[5, 1, 2], [5, 3, 4]]],
      .cursors(.init(
        positions: [.init(data: Data([5])): [.init(column: 2, row: 1), .init(column: 4, row: 3)]],
        foreground: 0x112233,
      )),
    ),
    ("nimb_language_mapping", [true], .languageMapping(true)),
    ("nimb_language_mapping", [false], .languageMapping(false)),
    ("nimb_image_removed", [.nil], .imageRemoved(nil)),
    ("nimb_vim_entered", [], .vimEntered),
    ("nimb_settings", ["startup"], .settings("startup")),
    ("nimb_settings", [""], .settings(nil)),
    ("nimb_new_window", [], .newWindow),
  ] as [(String, [Value], NeovimNotification)])
  func `each notification decodes`(method: String, parameters: [Value], expected: NeovimNotification) async throws {
    #expect(try await decoded([2, .string(method), .array(parameters)]) == [expected])
  }

  @Test func `a notification carries its title`() async throws {
    let notifications = try await decoded(
      [2, "nimb_notify", [["Done", 2, ["title": "Build"]], ["Plain", 3, [:]]]],
    )
    guard case let .nimbNotify(values) = notifications.first else {
      Issue.record("Expected nimb_notify, got \(notifications)")
      return
    }
    #expect(values.map(\.message) == ["Done", "Plain"])
    #expect(values.map(\.level) == [2, 3])
    #expect(values.map(\.title) == ["Build", nil])
  }

  @Test func `nimb_tabline reads like tabline_update`() async throws {
    let notifications = try await decoded([2, "nimb_tabline", [3, [[3, "a"]], 300, [[300, "b"]]]])
    guard case let .tabline(update) = notifications.first else {
      Issue.record("Expected nimb_tabline, got \(notifications)")
      return
    }
    let tabpage = Packer().pack(3)
    let buffer = Packer().pack(300)
    #expect(update.tabpageID == .init(data: tabpage))
    #expect(update.bufferID == .init(data: buffer))
    #expect(update.tabs == [["tab": .ext(type: References.Tabpage.type, data: tabpage), "name": "a"]])
    #expect(update.buffers == [["buffer": .ext(type: References.Buffer.type, data: buffer), "name": "b"]])
  }

  @Test func `a notification of a newer nimb-gui is skipped`() async throws {
    #expect(try await decoded([2, "nimb_future", [1]], [2, "nimb_new_window", []]) == [.newWindow])
  }

  @Test(arguments: [
    [2, "nvim_error_event", [9, "unknown type"]],
    [2, "nimb_notify", [["no level"]]],
    [2, "nimb_tabline", [1, [["no handle"]], 1, []]],
    [2, "nimb_tabline", [1, "no list", 1, []]],
    [2, "nimb_tabline", []],
    [2, "nimb_progress", ["1"]],
    [2, "nimb_image", [1]],
    [2, "nimb_cursors", [.nil, .nil]],
    [2, "nimb_cursors", [.nil, .nil, [[5, 1]]]],
  ] as [Value])
  func `a malformed notification ends the stream with an error`(message: Value) async {
    await #expect(throws: Failure.self) { try await decoded(message) }
  }

  @discardableResult
  private func decoded(_ messages: Value...) async throws -> [NeovimNotification] {
    let channel = FakeChannel()
    let api = API(RPC(channel))
    var iterator = api.neovimNotifications.makeAsyncIterator()
    channel.receive(raw: messages.reduce(into: Data()) { $0.append(Packer().pack($1)) })
    return try await iterator.next() ?? []
  }
}
