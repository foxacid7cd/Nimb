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

  /// The external window's grid that a grid shows in, itself included, or else
  /// the outer grid.
  func rootGridID(of gridID: Grid.ID) -> Grid.ID {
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
