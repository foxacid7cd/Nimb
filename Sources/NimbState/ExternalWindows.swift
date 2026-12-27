// SPDX-License-Identifier: MIT

import NimbCore
import NimbNeovim

public extension State {
  /// The grids that windows of their own show, oldest first.
  var externalGridIDs: [Grid.ID] {
    grids.values
      .filter { grid in
        if case .external = grid.associatedWindow {
          return !grid.isHidden
        }
        return false
      }
      .map(\.id)
      .sorted()
  }

  /// The grid of the window the cursor is in, nil while it is in the command
  /// line or a message.
  var cursorWindowGridID: Grid.ID? {
    guard let cursor, let windowID = grids[cursor.gridID]?.textWindowID, windowID != .current else {
      return nil
    }
    return cursor.gridID
  }

  /// The window to go back to from an external one: the last one, if it still
  /// shows, or else the first split.
  func gridToFocus(preferring lastGridID: Grid.ID?) -> Grid.ID? {
    if let lastGridID, let grid = grids[lastGridID], !grid.isHidden, grid.textWindowID != nil {
      return lastGridID
    }
    return grids.values
      .filter { grid in
        if case .plain = grid.associatedWindow {
          return !grid.isHidden
        }
        return false
      }
      .map(\.id)
      .min()
  }

  /// The floats of an external window that reach past its edge, back to front.
  func detachedGridIDs(ofWindowWithGridID windowGridID: Grid.ID) -> [Grid.ID] {
    grids.values
      .compactMap { grid -> (id: Grid.ID, index: Int)? in
        guard
          !grid.isHidden,
          case let .floating(float) = grid.associatedWindow,
          self.windowGridID(of: grid.id) == windowGridID,
          isDetached(grid.id)
        else {
          return nil
        }
        return (grid.id, float.compositingIndex)
      }
      .sorted { ($0.index, $0.id) < ($1.index, $1.id) }
      .map(\.id)
  }

  /// Whether a grid is shown by a view of its own: a float that reaches past the
  /// edge of the external window it is in, or the command line on its panel.
  func isDetached(_ gridID: Grid.ID) -> Bool {
    if gridID == Grid.CommandLineID {
      return true
    }
    let windowGridID = windowGridID(of: gridID)
    guard
      windowGridID != Grid.OuterID,
      let grid = grids[gridID],
      case let .floating(float) = grid.associatedWindow,
      let window = grids[windowGridID]
    else {
      return false
    }
    return float.screenRow < 0
      || float.screenColumn < 0
      || float.screenRow + grid.rowsCount > window.rowsCount
      || float.screenColumn + grid.columnsCount > window.columnsCount
  }

  /// The grid at the root of the view that shows a grid: its own if it is
  /// detached, or else its window's.
  func rootGridID(of gridID: Grid.ID) -> Grid.ID {
    isDetached(gridID) ? gridID : windowGridID(of: gridID)
  }

  /// The external window's grid that a grid belongs to, itself included, or
  /// else the outer grid.
  func windowGridID(of gridID: Grid.ID) -> Grid.ID {
    var id = gridID
    for _ in 0 ... grids.count {
      if case .external = grids[id]?.associatedWindow {
        return id
      }
      guard id != Grid.OuterID, let parent = gridsHierarchy.allNodes[id]?.parent else {
        break
      }
      id = parent
    }
    return Grid.OuterID
  }
}

public extension State.Updates {
  /// For a view that has shown nothing of the state yet.
  static func everything(in state: State) -> Self {
    .init(
      needFlush: true,
      isTitleUpdated: true,
      isFontUpdated: true,
      isAppearanceUpdated: true,
      isHighlightsUpdated: true,
      isCursorUpdated: true,
      updatedLayoutGridIDs: Set(state.grids.keys),
      isGridsHierarchyUpdated: true,
      isBusyUpdated: true,
      isMouseOnUpdated: true,
      isWindowKeyUpdated: true,
    )
  }
}
