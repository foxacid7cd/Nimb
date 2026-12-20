// SPDX-License-Identifier: MIT

import NimbCore

public protocol APIFunction: Sendable {
  associatedtype Success
  static var method: String { get }
  var parameters: [Value] { get }
  static func decodeSuccess(from raw: Value) throws -> Success
}

public extension APIFunction where Success == Void {
  static func decodeSuccess(from _: Value) throws { }
}

public extension APIFunction where Success == Value {
  static func decodeSuccess(from raw: Value) throws -> Value {
    raw
  }
}
