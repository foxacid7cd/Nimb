// SPDX-License-Identifier: MIT

import Foundation
import NimbCore

/// An image vim.ui.img shows over the grid.
public struct NimbImage: Hashable, Sendable {
  /// In cells, from the top left one.
  public struct Placement: Hashable, Sendable {
    public var row: Int
    public var column: Int
    public var columnsCount: Int? = nil
    public var rowsCount: Int? = nil
    public var zIndex: Int
    /// The float it is in, if any.
    public var windowID: References.Window? = nil

    public init(
      row: Int = 0,
      column: Int = 0,
      columnsCount: Int? = nil,
      rowsCount: Int? = nil,
      zIndex: Int = 0,
      windowID: References.Window? = nil,
    ) {
      self.row = row
      self.column = column
      self.columnsCount = columnsCount
      self.rowsCount = rowsCount
      self.zIndex = zIndex
      self.windowID = windowID
    }
  }

  public var id: Int
  public var placement: Placement
  /// The file, nil when only its placement changed.
  public var data: Data? = nil

  public init(
    id: Int,
    placement: Placement,
    data: Data? = nil,
  ) {
    self.id = id
    self.placement = placement
    self.data = data
  }

  /// Neovim counts rows and columns from one.
  public init(nimbParameters parameters: [Value]) throws {
    guard parameters.count == 8, case let .integer(id) = parameters[0] else {
      throw Failure("Invalid nimb_image parameters", parameters.first ?? .nil)
    }
    self.id = id
    placement = .init(
      row: (parameters[1].integer ?? 1) - 1,
      column: (parameters[2].integer ?? 1) - 1,
      columnsCount: parameters[3].integer,
      rowsCount: parameters[4].integer,
      zIndex: parameters[5].integer ?? 0,
      windowID: parameters[6].integer.map { .init(data: Packer().pack(.integer($0))) },
    )
    data = parameters[7].string.flatMap { Data(base64Encoded: $0) }
  }
}
