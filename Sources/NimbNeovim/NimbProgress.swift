// SPDX-License-Identifier: MIT

import NimbCore

/// What a Progress event says about one task.
public struct NimbProgress: Hashable, Sendable {
  public var id: String
  public var isRunning: Bool
  public var percent: Int? = nil

  public init(
    id: String,
    isRunning: Bool,
    percent: Int? = nil,
  ) {
    self.id = id
    self.isRunning = isRunning
    self.percent = percent
  }

  public init(nimbParameters parameters: [Value]) throws {
    guard
      parameters.count == 3,
      case let .string(id) = parameters[0],
      case let .boolean(isRunning) = parameters[1]
    else {
      throw Failure("Invalid nimb_progress parameters", parameters)
    }
    self.id = id
    self.isRunning = isRunning
    percent = parameters[2].integer.map { min(max($0, 0), 100) }
  }
}
