// SPDX-License-Identifier: MIT

import Foundation
import NimbCore

public struct NimbNotify: Hashable, Sendable {
  public var message: String
  public var level: Int
  public var options: Value

  public var title: String? {
    options.dictionary?["title"]?.string
  }

  public init(
    message: String,
    level: Int,
    options: Value,
  ) {
    self.message = message
    self.level = level
    self.options = options
  }

  public init(_ value: Value) throws {
    guard
      case let .array(params) = value,
      params.count == 3, case let .string(message) = params[0],
      case let .integer(level) = params[1]
    else {
      throw Failure("Invalid NimbNotifyParams raw value \(value)")
    }
    self.message = message
    self.level = level
    options = params[2]
  }
}
