// SPDX-License-Identifier: MIT

import NimbCore
import NimbNeovim
import OSLog

/// What Neovim says about its grids and the windows they show.
extension State {
  /// Whether the outer grid changed size.
  mutating func resizeGrids(_ batch: [UIEvent.GridResize], updates: inout Updates) -> Bool {
    var isOuterGridResized = false
    for params in batch {
      let size = IntegerSize(
        columnsCount: params.width,
        rowsCount: params.height,
      )
      if params.grid == Grid.OuterID, applyPendingFont(where: { $0.outerGridSize == size }) {
        updates.isFontUpdated = true
      }
      if grids[params.grid]?.size != size {
        if grids[params.grid] == nil {
          let cells = TwoDimensionalArray(
            size: size,
            repeatingElement: Cell.whitespace,
          )
          let layout = GridLayout(cells: cells)
          grids[params.grid] = .init(
            id: params.grid,
            layout: layout,
            drawRuns: .init(
              layout: layout,
              font: font,
              appearance: appearance,
            ),
            associatedWindow: nil,
            isHidden: false,
          )
        }

        func isCutOff(_ cursor: Cursor) -> Bool {
          cursor.gridID == params.grid
            && (cursor.position.column >= size.columnsCount || cursor.position.row >= size.rowsCount)
        }
        if let neovimCursor, isCutOff(neovimCursor) {
          self.neovimCursor = nil
        }
        if let oldCursor = cursor, isCutOff(oldCursor) {
          cursor = nil

          cursorUpdated(from: oldCursor, updates: &updates)
        }
        if params.grid == Grid.OuterID {
          isOuterGridResized = true
        }

        updates.updatedLayoutGridIDs.insert(params.grid)
        apply(.resize(size), toGridWithID: params.grid, updates: &updates)
        updates.gridScrolls.formUnion([params.grid: .discontinuous])
      }

      let parent = gridsHierarchy.allNodes[params.grid]?.parent ?? Grid.OuterID
      gridsHierarchy.addNode(id: params.grid, parent: parent)
    }
    updates.isGridsHierarchyUpdated = true
    return isOuterGridResized
  }

  mutating func scrollGrids(_ batch: [UIEvent.GridScroll], updates: inout Updates) {
    for params in batch {
      let rectangle = IntegerRectangle(
        origin: .init(column: params.left, row: params.top),
        size: .init(columnsCount: params.right - params.left, rowsCount: params.bot - params.top),
      )
      let offset = IntegerSize(
        columnsCount: params.cols,
        rowsCount: params.rows,
      )

      apply(.scroll(rectangle: rectangle, offset: offset), toGridWithID: params.grid, updates: &updates)
      updates.gridScrolls.formUnion([
        params.grid: params.cols == 0 ? .init(rectangle: rectangle, rowsCount: params.rows) : .discontinuous,
      ])
    }
  }

  mutating func clearGrids(_ batch: [UIEvent.GridClear], updates: inout Updates) {
    for params in batch {
      apply(.clear, toGridWithID: params.grid, updates: &updates)
      updates.gridScrolls.formUnion([params.grid: .discontinuous])
    }
  }

  mutating func destroyGrids(_ batch: [UIEvent.GridDestroy], updates: inout Updates) {
    for params in batch {
      if grids.removeValue(forKey: params.grid) != nil {
        updates.destroyedGridIDs.insert(params.grid)
      }
      viewports.removeValue(forKey: params.grid)
      viewportMargins.removeValue(forKey: params.grid)
      updates.updatedViewportGridIDs.insert(params.grid)

      gridsHierarchy.removeNode(id: params.grid)
    }
    updates.isGridsHierarchyUpdated = true
  }

  mutating func moveCursor(_ batch: [UIEvent.GridCursorGoto], updates: inout Updates) {
    for params in batch {
      let oldCursor = cursor
      let newCursor = Cursor(
        gridID: params.grid,
        position: .init(column: params.col, row: params.row),
      )
      neovimCursor = newCursor
      guard !commandLine.isVisible else {
        continue
      }
      cursor = newCursor

      cursorUpdated(from: oldCursor, updates: &updates)
    }
  }

  mutating func placeWindows(_ batch: [UIEvent.WinPos], updates: inout Updates) {
    for params in batch {
      guard grids[params.grid] != nil else {
        logger.error("winPos UI event: Grid \(params.grid) doesn't exist or destroyed")
        continue
      }

      grids[params.grid]?.associatedWindow = .plain(
        .init(
          id: params.windowID,
          origin: .init(column: params.startcol, row: params.startrow),
          size: .init(columnsCount: params.width, rowsCount: params.height),
        ),
      )
      grids[params.grid]?.isHidden = false

      gridsHierarchy.addNode(id: params.grid, parent: Grid.OuterID)

      updates.updatedLayoutGridIDs.insert(params.grid)
    }
    updates.isGridsHierarchyUpdated = true
  }

  mutating func placeFloats(_ batch: [UIEvent.WinFloatPos], updates: inout Updates) {
    for params in batch {
      guard grids[params.grid] != nil else {
        logger.error("winFloatPos UI event: Grid \(params.grid) doesn't exist or destroyed")
        continue
      }

      grids[params.grid]?.associatedWindow = .floating(
        .init(
          id: params.windowID,
          anchorGridID: params.anchorGrid,
          screenRow: params.screenRow,
          screenColumn: params.screenCol,
          isFocusable: params.mouseEnabled,
          zIndex: params.zindex,
          compositingIndex: params.compindex,
        ),
      )
      grids[params.grid]?.isHidden = false

      gridsHierarchy.addNode(id: params.grid, parent: params.anchorGrid)

      updates.updatedLayoutGridIDs.insert(params.grid)
    }
    updates.isGridsHierarchyUpdated = true
  }

  mutating func placeExternalWindows(_ batch: [UIEvent.WinExternalPos], updates: inout Updates) {
    for params in batch {
      guard grids[params.grid] != nil else {
        logger.error("winExternalPos UI event: Grid \(params.grid) doesn't exist or destroyed")
        continue
      }

      grids[params.grid]?.associatedWindow = .external(.init(id: params.windowID))
      grids[params.grid]?.isHidden = false

      gridsHierarchy.addNode(id: params.grid, parent: Grid.OuterID)

      updates.updatedLayoutGridIDs.insert(params.grid)
    }
    updates.isGridsHierarchyUpdated = true
  }

  mutating func hideWindows(_ batch: [UIEvent.WinHide], updates: inout Updates) {
    for params in batch {
      guard grids[params.grid] != nil else {
        logger.error("winHide UI event: grid \(params.grid) doesn't exist or destroyed")
        continue
      }

      grids[params.grid]?.isHidden = true

      gridsHierarchy.removeNode(id: params.grid)

      updates.updatedLayoutGridIDs.insert(params.grid)
    }
    updates.isGridsHierarchyUpdated = true
  }

  mutating func closeWindows(_ batch: [UIEvent.WinClose], updates: inout Updates) {
    for params in batch {
      guard grids[params.grid] != nil else {
        logger.error("winClose UI event: Grid \(params.grid) doesn't exist or destroyed")
        continue
      }
      grids[params.grid]?.associatedWindow = nil
      viewports.removeValue(forKey: params.grid)
      viewportMargins.removeValue(forKey: params.grid)

      gridsHierarchy.removeNode(id: params.grid)

      updates.updatedLayoutGridIDs.insert(params.grid)
      updates.updatedViewportGridIDs.insert(params.grid)
    }
    updates.isGridsHierarchyUpdated = true
  }

  mutating func placeMessageGrid(_ batch: [UIEvent.MsgSetPos], updates: inout Updates) {
    for params in batch {
      guard grids[params.grid] != nil else {
        logger.error("msgSetPos UI event: Grid \(params.grid) doesn't exist or destroyed")
        continue
      }

      // Nvim hides the message grid by repositioning it at or past the
      // last screen row rather than sending a dedicated hide event.
      if params.row >= (outerGrid?.rowsCount ?? 0) {
        grids[params.grid]?.isHidden = true

        gridsHierarchy.removeNode(id: params.grid)
      } else {
        // No real window backs the message grid, so borrow the "current
        // window" reference; nothing reads FloatingWindow.id for it.
        grids[params.grid]?.associatedWindow = .floating(
          .init(
            id: .current,
            anchorGridID: Grid.OuterID,
            screenRow: params.row,
            screenColumn: 0,
            isFocusable: false,
            zIndex: params.zindex,
            compositingIndex: params.compindex,
            messageSeparator: params.scrolled && params.row > 0 ? params.sepChar : nil,
          ),
        )
        grids[params.grid]?.isHidden = false

        gridsHierarchy.addNode(id: params.grid, parent: Grid.OuterID)
      }

      updates.updatedLayoutGridIDs.insert(params.grid)
    }
    updates.isGridsHierarchyUpdated = true
  }

  mutating func updateViewports(_ batch: [UIEvent.WinViewport], updates: inout Updates) {
    for params in batch {
      // Another line count means an edit or another buffer, not a scroll.
      if
        params.scrollDelta != 0,
        let previous = viewports[params.grid],
        previous.windowID == params.windowID,
        previous.lineCount == params.lineCount
      {
        updates.viewportScrolls[params.grid, default: 0] += params.scrollDelta
      }
      viewports[params.grid] = .init(
        windowID: params.windowID,
        topLine: params.topline,
        bottomLine: params.botline,
        cursorLine: params.curline,
        cursorColumn: params.curcol,
        lineCount: params.lineCount,
        scrollDelta: params.scrollDelta,
      )
      updates.updatedViewportGridIDs.insert(params.grid)
    }
  }

  mutating func updateViewportMargins(_ batch: [UIEvent.WinViewportMargins], updates: inout Updates) {
    for params in batch {
      viewportMargins[params.grid] = .init(
        windowID: params.windowID,
        top: params.top,
        bottom: params.bottom,
        left: params.left,
        right: params.right,
      )
      updates.updatedViewportGridIDs.insert(params.grid)
    }
  }
}
