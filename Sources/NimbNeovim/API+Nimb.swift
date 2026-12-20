// SPDX-License-Identifier: MIT

import NimbCore

public extension API {
  @discardableResult
  func nimb(method: String, parameters: [Value] = []) async throws -> Value? {
    let rawResult = try await nvimExecLua(
      code: "return require('nimb-gui').\(method)(\(parameters.isEmpty ? "" : "..."))",
      args: parameters,
    )
    switch rawResult {
    case let .dictionary(dictionary):
      if
        let rawFailure = dictionary["failure"],
        case let .array(rawErrorMessages) = rawFailure
      {
        throw NimbNeovimError(
          errorMessages: rawErrorMessages.compactMap(\.string),
        )
      } else if let rawSuccess = dictionary["success"] {
        return rawSuccess
      }

    default:
      break
    }
    return nil
  }

  func nimbFast(method: String, parameters: [Value] = []) {
    fastCall(APIFunctions.NvimExecLua(
      code: "return require('nimb-gui').\(method)(\(parameters.isEmpty ? "" : "..."))",
      args: parameters,
    ))
  }

  func handleRequests(with handler: @escaping RPC.RequestHandler) {
    rpc.handleRequests(with: handler)
  }

  func keyPressed(_ keyPress: KeyPress) {
    fastCall(APIFunctions.NvimInput(keys: keyPress.makeNvimKeyCode()))
  }

  func input(text: String) {
    fastCall(APIFunctions.NvimInput(keys: text.replacingOccurrences(of: "<", with: "<lt>")))
  }

  func textOffset(of windowID: References.Window) async throws -> Int? {
    try await nimb(
      method: "text_offset",
      parameters: [.ext(type: References.Window.type, data: windowID.data)],
    )?.integer
  }

  func resolvePath(_ path: String, in windowID: References.Window) async throws -> String? {
    try await nimb(
      method: "resolve_path",
      parameters: [.ext(type: References.Window.type, data: windowID.data), .string(path)],
    )?.string
  }

  func openPath(_ path: String, line: Int?, column: Int?, in windowID: References.Window) {
    nimbFast(
      method: "open_path",
      parameters: [
        .ext(type: References.Window.type, data: windowID.data),
        .string(path),
        line.map(Value.integer) ?? .nil,
        column.map(Value.integer) ?? .nil,
      ],
    )
  }

  func dropPaths(_ paths: [String], on windowID: References.Window?) {
    nimbFast(
      method: "drop_paths",
      parameters: [
        windowID.map { .ext(type: References.Window.type, data: $0.data) } ?? .nil,
        .array(paths.map(Value.string)),
      ],
    )
  }

  func scroll(
    window windowID: References.Window?,
    gridID: Int,
    row: Int,
    column: Int,
    lines: Int,
    columns: Int,
    modifier: String,
    isPrecise: Bool,
  ) async throws {
    try await nimb(
      method: "scroll",
      parameters: [
        windowID.map { .ext(type: References.Window.type, data: $0.data) } ?? .nil,
        .integer(gridID),
        .integer(row),
        .integer(column),
        .integer(lines),
        .integer(columns),
        .string(modifier),
        .boolean(isPrecise),
      ],
    )
  }

  func scrollWindow(_ windowID: References.Window, toTopLine topLine: Int) {
    nimbFast(
      method: "scroll_window",
      parameters: [
        .ext(type: References.Window.type, data: windowID.data),
        .integer(topLine),
      ],
    )
  }
}

@PublicInit
public struct NimbNeovimError: Error, Sendable {
  public var errorMessages: [String]
}
