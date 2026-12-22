// SPDX-License-Identifier: MIT

import Foundation
import NimbCore

extension UIEvent.TablineUpdate {
  /// nimb-gui's lists, with the plain numbers Lua has for handles.
  init(nimbParameters parameters: [Value]) throws {
    func handle(_ number: Int) -> Data {
      Packer().pack(.integer(number))
    }
    func items(_ value: Value, key: String, type: Int8) throws -> [Value] {
      guard case let .array(items) = value else {
        throw Failure("invalid nimb_tabline list", value)
      }
      return try items.map { item in
        guard case let .array(fields) = item, fields.count == 2, case let .integer(number) = fields[0] else {
          throw Failure("invalid nimb_tabline item", item)
        }
        return .dictionary([.string(key): .ext(type: type, data: handle(number)), "name": fields[1]])
      }
    }
    guard
      parameters.count == 4,
      case let .integer(tabpage) = parameters[0],
      case let .integer(buffer) = parameters[2]
    else {
      throw Failure("invalid nimb_tabline parameters", parameters)
    }
    try self.init(
      tabpageID: .init(data: handle(tabpage)),
      tabs: items(parameters[1], key: "tab", type: References.Tabpage.type),
      bufferID: .init(data: handle(buffer)),
      buffers: items(parameters[3], key: "buffer", type: References.Buffer.type),
    )
  }
}
