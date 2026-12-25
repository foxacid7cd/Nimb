// SPDX-License-Identifier: MIT

import NimbCore
import NimbNeovim

/// What lies between windows, on the outer grid.
public enum WindowEdge: Sendable {
  case separator
  case statusLine
}

public extension Grid {
  /// The window whose text the grid shows. The popup menu has none.
  var textWindowID: References.Window? {
    switch associatedWindow {
    case let .plain(window):
      window.id
    case let .floating(window) where !window.isPopupMenu:
      window.id
    default:
      nil
    }
  }
}

public extension State {
  /// The window whose text is in a cell, unless that is its gutter, winbar or
  /// border. `textOffset` is how many columns the gutter takes.
  func windowOfText(
    at cell: IntegerPoint,
    inGridWithID gridID: Grid.ID,
    textOffset: (References.Window) -> Int?,
  )
  -> References.Window? {
    guard let grid = grids[gridID], let windowID = grid.textWindowID else {
      return nil
    }
    let margins = viewportMargins[gridID]
    let size = grid.windowSizeOrSize
    guard
      cell.row >= margins?.top ?? 0,
      cell.row < size.rowsCount - (margins?.bottom ?? 0),
      cell.column >= (margins?.left ?? 0) + (textOffset(windowID) ?? 0),
      cell.column < size.columnsCount - (margins?.right ?? 0)
    else {
      return nil
    }
    return windowID
  }

  /// A separator is in the column after a window, its status line in the row
  /// below it.
  func windowEdge(at cell: IntegerPoint) -> WindowEdge? {
    for grid in grids.values where !grid.isHidden {
      guard case let .plain(window) = grid.associatedWindow else {
        continue
      }
      let rows = window.origin.row ..< window.origin.row + window.size.rowsCount
      let columns = window.origin.column ..< window.origin.column + window.size.columnsCount
      if rows.contains(cell.row), cell.column == columns.upperBound {
        return .separator
      }
      if columns.contains(cell.column), cell.row == rows.upperBound {
        return .statusLine
      }
    }
    return nil
  }
}
