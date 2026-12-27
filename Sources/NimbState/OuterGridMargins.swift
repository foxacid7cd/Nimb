// SPDX-License-Identifier: MIT

import NimbCore

/// What the outer grid's edges go on with past the grid, so a status line
/// reaches the edges of the window. Windows end where their text does.
public struct OuterGridMargins: Equatable, Sendable {
  public struct Band: Equatable, Sendable {
    /// Rows at the sides, columns at the bottom.
    public var range: Range<Int>
    public var color: Color

    public init(range: Range<Int>, color: Color) {
      self.range = range
      self.color = color
    }
  }

  public private(set) var left = [Band]()
  public private(set) var right = [Band]()
  public private(set) var bottom = [Band]()

  public init(state: State) {
    guard let grid = state.outerGrid, grid.rowsCount > 0, grid.columnsCount > 0 else {
      return
    }
    let windows = state.grids.values.compactMap { grid -> IntegerRectangle? in
      guard !grid.isHidden, case let .plain(window) = grid.associatedWindow else {
        return nil
      }
      return .init(origin: window.origin, size: window.size)
    }
    let defaultColor = state.appearance.defaultBackgroundColor
    func color(column: Int, row: Int) -> Color? {
      guard !windows.contains(where: { $0.columns.contains(column) && $0.rows.contains(row) }) else {
        return nil
      }
      let color = state.appearance.backgroundColor(for: grid.layout.cells[.init(column: column, row: row)].highlightID)
      return color == defaultColor ? nil : color
    }
    left = Self.bands(grid.rowsCount) { color(column: 0, row: $0) }
    right = Self.bands(grid.rowsCount) { color(column: grid.columnsCount - 1, row: $0) }
    bottom = Self.bands(grid.columnsCount) { color(column: $0, row: grid.rowsCount - 1) }
  }

  private static func bands(_ count: Int, color: (Int) -> Color?) -> [Band] {
    var bands = [Band]()
    for index in 0 ..< count {
      guard let color = color(index) else {
        continue
      }
      if let last = bands.last, last.color == color, last.range.upperBound == index {
        bands[bands.count - 1].range = last.range.lowerBound ..< index + 1
      } else {
        bands.append(.init(range: index ..< index + 1, color: color))
      }
    }
    return bands
  }
}
