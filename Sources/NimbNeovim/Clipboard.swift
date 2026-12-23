// SPDX-License-Identifier: MIT

import AppKit
import NimbCore
import Synchronization

/// Neovim's clipboard provider, so yanks reach this Mac's pasteboard even
/// from a server on another machine. Called on the RPC reader.
public enum Clipboard {
  /// What Nimb last wrote, to hand back the register type the pasteboard
  /// cannot carry.
  private static let lastWrite = Mutex<(text: String, regtype: String)?>(nil)

  public static func handle(_ request: Message.Request) -> Message.Response.Result {
    handle(request, pasteboard: .general)
  }

  static func handle(_ request: Message.Request, pasteboard: NSPasteboard) -> Message.Response.Result {
    switch request.method {
    case "nimb_clipboard_set":
      guard
        request.parameters.count == 2,
        let lines = request.parameters[0].array?.compactMap(\.string),
        let regtype = request.parameters[1].string
      else {
        return .failure(.string("Invalid nimb_clipboard_set parameters"))
      }
      write(lines: lines, regtype: regtype, to: pasteboard)
      return .success(.nil)

    case "nimb_clipboard_get":
      return .success(read(from: pasteboard))

    default:
      return .failure(.string("Nimb does not handle \(request.method)"))
    }
  }

  private static func write(lines: [String], regtype: String, to pasteboard: NSPasteboard) {
    let text = lines.joined(separator: "\n") + (regtype == "V" ? "\n" : "")
    pasteboard.clearContents()
    pasteboard.setString(text, forType: .string)
    lastWrite.withLock { $0 = (text, regtype) }
  }

  private static func read(from pasteboard: NSPasteboard) -> Value {
    let text = pasteboard.string(forType: .string) ?? ""
    let remembered = lastWrite.withLock { $0 }
    let regtype = remembered?.text == text ? remembered!.regtype : (text.hasSuffix("\n") ? "V" : "v")
    var lines = text.components(separatedBy: "\n")
    if regtype == "V", lines.last == "" {
      lines.removeLast()
    }
    return .array([.array(lines.map(Value.string)), .string(regtype)])
  }
}
