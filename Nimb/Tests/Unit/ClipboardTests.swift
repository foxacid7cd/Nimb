// SPDX-License-Identifier: MIT

@testable import NimbNeovim
import AppKit
import NimbCore
import Testing

@Suite(.serialized)
struct ClipboardTests {
  private let pasteboard = NSPasteboard.withUniqueName()
  private let findPasteboard = NSPasteboard.withUniqueName()

  @Test(arguments: [
    (["one", "two"], "v", "one\ntwo"),
    (["one", "two"], "V", "one\ntwo\n"),
    (["ab", "cd"], "\u{16}2", "ab\ncd"),
  ])
  func `a yank reaches the pasteboard and comes back with its register type`(
    lines: [String],
    regtype: String,
    text: String,
  ) {
    defer { pasteboard.releaseGlobally() }
    let yank = Value.array(lines.map(Value.string))
    #expect(handle("nimb_clipboard_set", [yank, .string(regtype)]) == .success(.nil))
    #expect(pasteboard.string(forType: .string) == text)
    #expect(handle("nimb_clipboard_get") == .success([yank, .string(regtype)]))
  }

  @Test func `text from another app is linewise when it ends with a newline`() {
    defer { pasteboard.releaseGlobally() }
    _ = handle("nimb_clipboard_set", [["yanked"], "\u{16}6"])

    copy("a\nb\n")
    #expect(handle("nimb_clipboard_get") == .success([["a", "b"], "V"]))
    copy("a\nb")
    #expect(handle("nimb_clipboard_get") == .success([["a", "b"], "v"]))
  }

  @Test func `an empty pasteboard gives an empty line`() {
    defer { pasteboard.releaseGlobally() }
    pasteboard.clearContents()
    #expect(handle("nimb_clipboard_get") == .success([[""], "v"]))
  }

  @Test func `a search is shared, and one with no text only tells the change count`() {
    defer {
      pasteboard.releaseGlobally()
      findPasteboard.releaseGlobally()
    }
    let shared = handle("nimb_find_set", ["needle"])
    #expect(shared == .success(.integer(findPasteboard.changeCount)))
    #expect(findPasteboard.string(forType: .string) == "needle")
    #expect(handle("nimb_find_set", [.nil]) == shared)
    #expect(handle("nimb_find_get") == .success([.integer(findPasteboard.changeCount), "needle"]))
    #expect(pasteboard.string(forType: .string) == nil)
  }

  @Test func `a request it cannot read fails`() {
    defer { pasteboard.releaseGlobally() }
    copy("kept")
    for (method, parameters) in [
      ("nimb_clipboard_set", [["a"]]),
      ("nimb_clipboard_set", ["a", "v"]),
      ("nimb_other", []),
    ] as [(String, [Value])] {
      guard case .failure = handle(method, parameters) else {
        Issue.record("\(method) with \(parameters) succeeded")
        continue
      }
    }
    #expect(pasteboard.string(forType: .string) == "kept")
  }

  private func handle(_ method: String, _ parameters: [Value] = []) -> Message.Response.Result {
    Clipboard.handle(
      .init(id: 1, method: method, parameters: parameters),
      pasteboard: pasteboard,
      findPasteboard: findPasteboard,
    )
  }

  private func copy(_ text: String) {
    pasteboard.clearContents()
    pasteboard.setString(text, forType: .string)
  }
}
