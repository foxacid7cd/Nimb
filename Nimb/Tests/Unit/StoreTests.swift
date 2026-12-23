// SPDX-License-Identifier: MIT

import Foundation
import NimbCore
import NimbNeovim
import NimbState
import Testing

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct StoreTests {
  private let channel = FakeChannel()
  private let store: Store

  init() {
    store = Store(api: API(RPC(channel)), initialState: State(font: Font()))
  }

  @Test func `the initial state comes first, then each frame`() async throws {
    var updates = store.updates.makeAsyncIterator()
    #expect(await updates.next()?.state.title == nil)

    channel.receive(
      [2, "redraw", [["set_title", ["half"]]]],
      [2, "redraw", [["set_title", ["whole"]], ["flush", []]]],
    )

    let frame = try #require(await updates.next())
    #expect(frame.state.title == "whole")
    #expect(frame.updates.isTitleUpdated)
  }

  @Test func `a tabline from nimb-gui supersedes the redraw sent before it`() async {
    channel.receive(
      [2, "redraw", [
        ["tabline_update", [Redraw.tabpage(1), [["tab": Redraw.tabpage(1), "name": "redraw"]], Redraw.buffer(1), []]],
        ["flush", []],
      ]],
      [2, "nimb_tabline", [1, [[1, "nimb"]], 1, []]],
    )

    var names = [String?]()
    for await update in store.updates {
      names.append(update.state.tabline?.tabpages.first?.name)
      if names.last == "nimb" {
        break
      }
    }
    #expect(names == [nil, "redraw", "nimb"])
  }

  @Test func `the closed channel is known only after what it sent`() async throws {
    channel.receive([2, "redraw", [["set_title", ["last words"]], ["flush", []]]])
    channel.close()

    let state = try await state { $0.closedChannelNumber != nil }
    #expect(state.closedChannelNumber == 0)
    #expect(state.title == "last words")
  }

  @Test func `a document counts only when it is on this machine`() async throws {
    channel.receive([2, "nimb_document", [.string(#filePath)]], [2, "nimb_vim_entered", []])
    let shown = try await state { $0.isVimEntered }
    #expect(shown.documentURL == URL(filePath: #filePath))
  }

  @Test func `a document on another machine is left out`() async throws {
    channel.receive([2, "nimb_document", ["/not/here.txt"]], [2, "nimb_vim_entered", []])
    let shown = try await state { $0.isVimEntered }
    #expect(shown.documentURL == nil)
  }

  @Test func `requests of nimb-gui reach their own streams`() async {
    channel.receive(
      [2, "nimb_settings", ["startup"]],
      [2, "nimb_new_window", []],
      [2, "nimb_notify", [["Done", 2, [:]]]],
      [2, "nvim_error_event", [0, "went wrong"]],
    )

    var settings = store.settingsRequests.makeAsyncIterator()
    var windows = store.newWindowRequests.makeAsyncIterator()
    var notifies = store.notifies.makeAsyncIterator()
    var alerts = store.alerts.makeAsyncIterator()
    #expect(await settings.next() == "startup")
    #expect(await windows.next() != nil)
    #expect(await notifies.next()?.message == "Done")
    #expect(await alerts.next()?.message.contains("went wrong") == true)
  }

  @Test func `Neovim keeps the tabline while the config draws one`() async throws {
    var written = WrittenMessages(channel)
    channel.receive([2, "nimb_custom_tabline", [true]])
    let request = try await written.nextRequest()
    #expect(request.method == "nvim_ui_set_option")
    #expect(request.parameters == ["ext_tabline", false])
  }

  @Test func `an error while applying is an alert, and the updates go on`() async throws {
    channel.receive([2, "redraw", [["grid_line", [9, 0, 0, [["a", 0]], false]], ["set_title", ["on"]], ["flush", []]]])
    var alerts = store.alerts.makeAsyncIterator()
    #expect(await alerts.next() != nil)
    #expect(try await state { $0.title != nil }.title == "on")
  }

  @Test func `malformed bytes end the updates with an alert`() async {
    channel.receive(raw: Data([0xC1]))
    for await _ in store.updates { }
    var alerts = store.alerts.makeAsyncIterator()
    #expect(await alerts.next()?.message.contains("msgpack") == true)
    // Returns rather than waits for a reducer that is gone.
    await store.dispatchAndWait(Actions.SetVimEntered())
  }

  @Test func `an acknowledged action has been applied`() async {
    await store.dispatchAndWait(Actions.SetVimEntered())
    var updates = store.updates.makeAsyncIterator()
    #expect(await updates.next()?.state.isVimEntered == false)
    #expect(await updates.next()?.state.isVimEntered == true)
  }

  @Test func `an alert shows Neovim's messages rather than the error around them`() async {
    #expect(Alert(NimbNeovimError(errorMessages: ["one", "two"])).message == "one\ntwo")
    #expect(Alert(NeovimError(raw: "E492")).message.contains("E492"))
    store.show(alert: "shown \(1)")
    var alerts = store.alerts.makeAsyncIterator()
    #expect(await alerts.next()?.message == "shown 1")
  }

  private func state(where condition: (State) -> Bool) async throws -> State {
    for await update in store.updates where condition(update.state) {
      return update.state
    }
    throw WrittenMessages.Ended()
  }
}
