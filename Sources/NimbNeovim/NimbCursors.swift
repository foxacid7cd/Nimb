// SPDX-License-Identifier: MIT

import NimbCore

/// The cursors of a multicursor session that are on screen, but for the main one.
public struct NimbCursors: Hashable, Sendable {
  /// In the cells of each window's grid.
  public var positions: [References.Window: [IntegerPoint]]
  public var foreground: Int? = nil
  public var background: Int? = nil

  public init(
    positions: [References.Window: [IntegerPoint]] = [:],
    foreground: Int? = nil,
    background: Int? = nil,
  ) {
    self.positions = positions
    self.foreground = foreground
    self.background = background
  }

  public init(nimbParameters parameters: [Value]) throws {
    guard parameters.count == 3, case let .array(cursors) = parameters[2] else {
      throw Failure("invalid nimb_cursors parameters", parameters)
    }
    foreground = parameters[0].integer
    background = parameters[1].integer
    positions = [:]
    for cursor in cursors {
      guard
        let fields = cursor.array, fields.count == 3,
        let window = fields[0].integer, let row = fields[1].integer, let column = fields[2].integer
      else {
        throw Failure("invalid nimb_cursors cursor", cursor)
      }
      let windowID = References.Window(data: Packer().pack(.integer(window)))
      positions[windowID, default: []].append(.init(column: column, row: row))
    }
  }
}
