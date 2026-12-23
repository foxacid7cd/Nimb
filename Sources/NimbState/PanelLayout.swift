// SPDX-License-Identifier: MIT

import NimbCore

public extension State {
  /// Messages a user is still reading, to dismiss at the next key.
  var hasMessagesAwaitingKey: Bool {
    messages.shown.contains(where: \.awaitsKey)
  }

  /// Changes with every new message.
  var lastMessageNumber: Int {
    messages.lastNumber
  }

  var isQuestionScrollable: Bool {
    commandLine.isQuestionScrollable
  }

  /// What Neovim would show in its last row beside messages, except the mode's
  /// name: keys typed so far, a macro being recorded and the ruler.
  var status: String {
    messages.status
  }
}

extension State {
  mutating func layoutCommandLine(updates: inout Updates) {
    guard let outerSize = outerGrid?.size else {
      return
    }
    let panel = commandLine.isVisible ? commandLine.panel(outerSize: outerSize, appearance: appearance) : nil
    let completionsPanel = panel.flatMap {
      commandLine.completionsPanel(below: $0, outerSize: outerSize, appearance: appearance)
    }
    commandLine.hiddenRowsCount = panel?.hiddenRowsCount ?? 0
    show(panel, inGridWithID: Grid.CommandLineID, compositingIndex: .max - 1, updates: &updates)
    show(completionsPanel, inGridWithID: Grid.CompletionsID, compositingIndex: .max, updates: &updates)

    let panelCursor = panel?.cursor.map { Cursor(gridID: Grid.CommandLineID, position: $0) }
    let cursor = panelCursor ?? neovimCursor.flatMap { grids[$0.gridID] == nil ? nil : $0 }
    if cursor != self.cursor {
      let oldCursor = self.cursor
      self.cursor = cursor
      cursorUpdated(from: oldCursor, updates: &updates)
    }
  }

  mutating func layoutMessages(updates: inout Updates) {
    guard let outerSize = outerGrid?.size else {
      return
    }
    let bottomRow = grids.values.lazy.compactMap { grid -> Int? in
      guard !grid.isHidden, case let .plain(window) = grid.associatedWindow else {
        return nil
      }
      return window.origin.row + window.size.rowsCount
    }.max()
    let panel = messages.panel(
      outerSize: outerSize,
      bottomRow: min(bottomRow ?? .max, outerSize.rowsCount),
      corner: messagesCorner,
      appearance: appearance,
    )
    show(panel, inGridWithID: Grid.MessagesID, compositingIndex: .max - 2, updates: &updates)
  }

  mutating func cursorUpdated(from oldCursor: Cursor? = nil, updates: inout Updates) {
    if let oldCursor {
      apply(.clearCursor, toGridWithID: oldCursor.gridID, updates: &updates)
    }
    if let cursor, let style = currentCursorStyle {
      apply(.cursor(style: style, position: cursor.position), toGridWithID: cursor.gridID, updates: &updates)
    }
    updates.isCursorUpdated = true
    // A moved cursor shows at once, in the same frame as the move.
    if !cursorBlinkingPhase {
      cursorBlinkingPhase = true
      updates.isCursorBlinkingPhaseUpdated = true
    }
  }

  mutating func apply(_ update: Grid.Update, toGridWithID gridID: Grid.ID, updates: inout Updates) {
    let font = font
    let appearance = appearance
    if grids[gridID] == nil {
      // Read inline rather than hoisted: a local would keep a second
      // reference to the cells alive and make the mutation below copy.
      var grid = Grid(
        id: gridID,
        size: outerGrid!.size,
        font: font,
        appearance: appearance,
      )
      grid.isHidden = true
      grids[gridID] = grid
    }

    // Mutated in place through the dictionary's _modify accessor, so the
    // first write inside `apply` does not copy the whole cell buffer.
    let result = grids[gridID]!.apply(
      update: update,
      font: font,
      appearance: appearance,
    )

    if let result {
      updates.merge(result, forGridWithID: gridID)
    }
  }

  private mutating func show(
    _ panel: Panel?,
    inGridWithID gridID: Grid.ID,
    compositingIndex: Int,
    updates: inout Updates,
  ) {
    guard let panel else {
      if grids[gridID]?.isHidden == false {
        grids[gridID]!.isHidden = true
        gridsHierarchy.removeNode(id: gridID)
        updates.isGridsHierarchyUpdated = true
        updates.updatedLayoutGridIDs.insert(gridID)
      }
      return
    }

    let font = font
    let appearance = appearance
    let size = panel.rectangle.size
    if grids[gridID] == nil {
      grids[gridID] = .init(id: gridID, size: size, font: font, appearance: appearance)
      updates.merge(.needsDisplay, forGridWithID: gridID)
    } else if grids[gridID]!.size != size {
      apply(.resize(size), toGridWithID: gridID, updates: &updates)
    }
    let dirtyRectangles = grids[gridID]!.applyLineUpdates(
      panel.rows.enumerated().map { .init(originColumn: 0, cells: $1, row: $0) },
      font: font,
      appearance: appearance,
    )
    if !dirtyRectangles.isEmpty {
      updates.merge(.dirtyRectangles(dirtyRectangles), forGridWithID: gridID)
    }

    grids[gridID]!.associatedWindow = .floating(.init(
      id: .current,
      anchorGridID: Grid.OuterID,
      screenRow: panel.rectangle.minRow,
      screenColumn: panel.rectangle.minColumn,
      isFocusable: false,
      zIndex: compositingIndex,
      compositingIndex: compositingIndex,
    ))
    grids[gridID]!.isHidden = false
    gridsHierarchy.addNode(id: gridID, parent: Grid.OuterID)
    updates.isGridsHierarchyUpdated = true
    updates.updatedLayoutGridIDs.insert(gridID)
  }
}
