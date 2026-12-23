// SPDX-License-Identifier: MIT

import Carbon
import Foundation
import NimbCore
import NimbNeovim
import Testing

/// What the calls that wait for no answer send to Neovim.
@Suite(.timeLimit(.minutes(1)))
struct APICommandsTests {
  private static let window = References.Window(data: Data([5]))

  @Test func `typed text has its angle brackets escaped`() async throws {
    let requests = try await sent(1) { api in
      api.input(text: "a<b")
    }
    #expect(requests == [["nvim_input", "a<lt>b"]])
  }

  @Test func `a key press goes out in key notation`() async throws {
    let requests = try await sent(1) { api in
      api.keyPressed(.init(keyCode: kVK_ANSI_A, characters: "a", modifierFlags: .control))
    }
    #expect(requests == [["nvim_input", "<C-a>"]])
  }

  @Test func `nimb-gui functions get their arguments, nil included`() async throws {
    let entries: [Value] = [["echo", [[0, "a", 0]], false]]
    let requests = try await sent(9) { api in
      api.setBackground(.light)
      api.scrollWindow(Self.window, toTopLine: 40)
      api.openPath("/a b", line: 3, column: nil, in: Self.window)
      api.dropPaths(["/a", "/b"], on: nil)
      api.dropPaths(["/a"], on: Self.window)
      api.insertPaths(["/a", "/b"], in: Self.window)
      api.setCommandLinePosition(.init(column: 2, row: 7))
      api.setCommandLinePosition(nil)
      api.showMessageHistory(.init(entries: entries, prevCmd: true))
    }
    let window = Redraw.window(5)
    #expect(requests == [
      lua("set_background(...)", ["light"]),
      lua("scroll_window(...)", [window, 40]),
      lua("open_path(...)", [window, "/a b", 3, .nil]),
      lua("drop_paths(...)", [.nil, ["/a", "/b"]]),
      lua("drop_paths(...)", [window, ["/a"]]),
      lua("insert_paths(...)", [window, ["/a", "/b"]]),
      lua("set_cmdline_position(...)", [7, 2]),
      lua("set_cmdline_position()", []),
      lua("show_messages(...)", [.array(entries), true]),
    ])
  }

  @Test func `handing the tabline over lays the windows out again`() async throws {
    let requests = try await sent(2) { api in
      api.setTablineExternal(false)
    }
    #expect(requests == [
      ["nvim_ui_set_option", "ext_tabline", false],
      ["nvim_command", "noautocmd let &showtabline = &showtabline"],
    ])
  }

  @Test func `messages are handed over with the command line, never without it`() async throws {
    let requests = try await sent(6) { api in
      api.setCommandLineExternal(true)
      api.setCommandLineExternal(false)
    }
    #expect(requests == [
      ["nvim_ui_set_option", "ext_cmdline", true],
      ["nvim_ui_set_option", "ext_wildmenu", true],
      ["nvim_ui_set_option", "ext_messages", true],
      ["nvim_ui_set_option", "ext_messages", false],
      ["nvim_ui_set_option", "ext_wildmenu", false],
      ["nvim_ui_set_option", "ext_cmdline", false],
    ])
  }

  @Test func `an error from Neovim or nimb-gui is thrown`() async throws {
    let channel = FakeChannel()
    let api = API(RPC(channel))
    var written = WrittenMessages(channel)

    let command = Task { try await api.nvimCommand(cmd: "bogus") }
    var request = try await written.nextRequest()
    channel.receive([1, .integer(request.id), [0, "E492"], nil])
    let neovimError = await #expect(throws: NeovimError.self) { try await command.value }
    #expect(neovimError?.raw == [0, "E492"])

    let edit = Task { try await api.nimb(method: "edit", parameters: ["/a"]) }
    request = try await written.nextRequest()
    channel.receive([1, .integer(request.id), nil, ["failure": ["one", "two"]]])
    let nimbError = await #expect(throws: NimbNeovimError.self) { try await edit.value }
    #expect(nimbError?.errorMessages == ["one", "two"])
  }

  @Test func `answers of nimb-gui are unwrapped`() async throws {
    let channel = FakeChannel()
    let api = API(RPC(channel))
    var written = WrittenMessages(channel)

    async let offset = api.textOffset(of: Self.window)
    var request = try await written.nextRequest()
    #expect(request.parameters == ["return require('nimb-gui').text_offset(...)", [Redraw.window(5)]])
    channel.receive([1, .integer(request.id), nil, ["success": 4]])
    #expect(try await offset == 4)

    async let path = api.resolvePath("a.c", in: Self.window)
    request = try await written.nextRequest()
    #expect(request.parameters.last == [Redraw.window(5), "a.c"])
    channel.receive([1, .integer(request.id), nil, nil])
    #expect(try await path == nil)
  }

  @Test func `mousescroll is set in one go with a scroll, and only when it changes`() async throws {
    let channel = FakeChannel()
    var written = WrittenMessages(channel)
    let sender = ScrollSender(api: API(RPC(channel)))
    sender.send(step(lines: -3, columns: 0))
    sender.send(step(lines: 3, columns: 0))
    sender.send(step(lines: 1, columns: 2))
    sender.reset()
    sender.send(step(lines: 1, columns: -2))
    sender.send(step(lines: 0, columns: 0))

    var steps = [Value]()
    var modeRequests = 0
    while steps.count < 4 || modeRequests < 4 {
      let request = try await written.nextRequest()
      if request.method == "nvim_get_mode" {
        modeRequests += 1
        channel.receive([1, .integer(request.id), nil, ["mode": "n", "blocking": false]])
      } else {
        #expect(request.method == "nvim_call_atomic")
        steps += request.parameters
      }
    }
    func wheel(_ action: Value) -> Value {
      ["nvim_input_mouse", ["wheel", action, "S", 2, 4, 6]]
    }
    func mousescroll(_ value: Value) -> Value {
      ["nvim_set_option_value", ["mousescroll", value, [:]]]
    }
    #expect(steps == [
      [mousescroll("ver:3,hor:1"), wheel("up")],
      [wheel("down")],
      [mousescroll("ver:1,hor:2"), wheel("right"), wheel("down")],
      [mousescroll("ver:1,hor:2"), wheel("left"), wheel("down")],
    ])
  }

  @Test func `a command waiting for its key gets a wheel event of its own`() async throws {
    let channel = FakeChannel()
    var written = WrittenMessages(channel)
    let sender = ScrollSender(api: API(RPC(channel)))
    sender.send(step(lines: 2, columns: 0))
    #expect(try await written.nextRequest().method == "nvim_call_atomic")
    let mode = try await written.nextRequest()
    #expect(mode.method == "nvim_get_mode")
    channel.receive([1, .integer(mode.id), nil, ["mode": "n", "blocking": true]])
    let wheel = try await written.nextRequest()
    #expect(wheel.method == "nvim_input_mouse")
    #expect(wheel.parameters == ["wheel", "down", "S", 2, 4, 6])
  }

  private func step(lines: Int, columns: Int) -> ScrollSender.Step {
    .init(lines: lines, columns: columns, gridID: 2, row: 4, column: 6, modifier: "S")
  }

  private func lua(_ call: String, _ arguments: Value) -> Value {
    ["nvim_exec_lua", .string("return require('nimb-gui').\(call)"), arguments]
  }

  /// The first `count` requests `body` makes, each as its method and parameters.
  private func sent(_ count: Int, _ body: (API) -> Void) async throws -> [Value] {
    let channel = FakeChannel()
    let api = API(RPC(channel))
    var written = WrittenMessages(channel)
    body(api)
    var requests = [Value]()
    for _ in 0 ..< count {
      let request = try await written.nextRequest()
      requests.append(.array([.string(request.method)] + request.parameters))
    }
    return requests
  }
}
