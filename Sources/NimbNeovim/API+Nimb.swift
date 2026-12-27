// SPDX-License-Identifier: MIT

import Foundation
import NimbCore
import Synchronization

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

  /// Waits for the visual selection, which Services need there and then.
  func selectedText(timeout: DispatchTimeInterval = .seconds(1)) -> String? {
    final class Reply: Sendable {
      let text = Mutex<String?>(nil)
      let isReceived = DispatchSemaphore(value: 0)
    }

    let reply = Reply()
    Task.detached(priority: .userInitiated) {
      let value = try? await self.nimb(method: "selected_text")
      reply.text.withLock { $0 = value?.string }
      reply.isReceived.signal()
    }
    guard reply.isReceived.wait(timeout: .now() + timeout) == .success else {
      return nil
    }
    return reply.text.withLock { $0 }
  }

  func paste(_ text: String) {
    fastCall(APIFunctions.NvimPaste(data: text, crlf: false, phase: -1))
  }

  func helpTags(matching query: String, limit: Int) async throws -> [String] {
    try await nimb(method: "help_tags", parameters: [.string(query), .integer(limit)])?
      .array?.compactMap(\.string) ?? []
  }

  func textOffset(of windowID: References.Window) async throws -> Int? {
    try await nimb(
      method: "text_offset",
      parameters: [.ext(type: References.Window.type, data: windowID.data)],
    )?.integer
  }

  func windowKind(of windowID: References.Window) async throws -> String? {
    try await nimb(
      method: "window_kind",
      parameters: [.ext(type: References.Window.type, data: windowID.data)],
    )?.string
  }

  /// The menus :menu made for the menu bar.
  func menus() async throws -> [NimbMenu] {
    try await nimb(method: "menus")?.array?.map(NimbMenu.init) ?? []
  }

  /// `path` is the names of the menus down to the item, and its own.
  func runMenu(path: [String]) {
    nimbFast(method: "run_menu", parameters: [.array(path.map(Value.string))])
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

  func open(_ request: OpenRequest) {
    guard !request.targets.isEmpty || !request.commands.isEmpty else {
      return
    }
    nimbFast(
      method: "open_paths",
      parameters: [
        .array(request.targets),
        ["diff": .boolean(request.isDiff), "commands": .array(request.commands.map(Value.string))],
      ],
    )
  }

  func setBackground(_ background: Neovim.Background) {
    nimbFast(method: "set_background", parameters: [.string(background.rawValue)])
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

  func insertPaths(_ paths: [String], in windowID: References.Window?) {
    nimbFast(
      method: "insert_paths",
      parameters: [
        windowID.map { .ext(type: References.Window.type, data: $0.data) } ?? .nil,
        .array(paths.map(Value.string)),
      ],
    )
  }

  func closeWindow(_ windowID: References.Window) {
    nimbFast(method: "close", parameters: [.ext(type: References.Window.type, data: windowID.data)])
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

  /// Whether Neovim leaves the tabline to Nimb. Setting 'showtabline' again makes
  /// it lay out the windows anew, which changing ext_tabline alone does not.
  func setTablineExternal(_ isExternal: Bool) {
    fastCallsTransaction(with: [
      APIFunctions.NvimUISetOption(name: UIOption.extTabline.rawValue, value: .boolean(isExternal)),
      APIFunctions.NvimCommand(cmd: "noautocmd let &showtabline = &showtabline"),
    ] as [any APIFunction])
  }

  /// Leaves unsaved changes to Neovim's own prompt.
  func closeTabpage(_ id: References.Tabpage) {
    fastCall(APIFunctions.NvimExecLua(
      code: """
      local tabpage = ...
      if vim.api.nvim_tabpage_is_valid(tabpage) and #vim.api.nvim_list_tabpages() > 1 then
        vim.cmd("confirm tabclose " .. vim.api.nvim_tabpage_get_number(tabpage))
      end
      """,
      args: [.ext(type: References.Tabpage.type, data: id.data)],
    ))
  }

  /// Whether Nimb may draw the command line and messages, which a plugin may do
  /// instead.
  func allowsExternalCommandLine() async throws -> Bool {
    try await nimb(method: "allows_external_cmdline") == .boolean(true)
  }

  /// Hands the command line, its completions and messages to Nimb, or back to
  /// Neovim. Messages need the command line, so they come last and go first.
  func setCommandLineExternal(_ isExternal: Bool) {
    let options = [UIOption.extCmdline, .extWildmenu, .extMessages]
    fastCallsTransaction(with: (isExternal ? options : options.reversed()).map { option in
      APIFunctions.NvimUISetOption(name: option.rawValue, value: .boolean(isExternal))
    } as [any APIFunction])
  }

  /// Opens the messages `:messages` or `g<` listed in a window of Neovim's own.
  func showMessageHistory(_ history: UIEvent.MsgHistoryShow) {
    nimbFast(method: "show_messages", parameters: [.array(history.entries), .boolean(history.prevCmd)])
  }

  /// nil once Neovim draws the command line again.
  func setCommandLinePosition(_ position: IntegerPoint?) {
    nimbFast(
      method: "set_cmdline_position",
      parameters: position.map { [.integer($0.row), .integer($0.column)] } ?? [],
    )
  }
}

public struct NimbNeovimError: Error, Sendable {
  public var errorMessages: [String]

  public init(
    errorMessages: [String],
  ) {
    self.errorMessages = errorMessages
  }
}
