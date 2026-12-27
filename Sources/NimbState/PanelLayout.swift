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
  mutating func layoutPanels(updates: inout Updates) {
    if commandLine.isVisible {
      layoutCommandLine(updates: &updates)
    }
    layoutMessages(updates: &updates)
  }

  mutating func layoutCommandLine(updates: inout Updates) {
    guard let metrics = panelMetrics else {
      return
    }
    var panel = commandLine.isVisible ? CommandLinePanel() : nil
    var rows: PanelRows? = nil
    if panel != nil, let question = commandLine.question(metrics: metrics, appearance: appearance) {
      panel!.question = question.content
      commandLine.hiddenRowsCount = question.rows.hiddenRowsCount
      commandLine.shownRowsCount = question.rows.rows.count
    } else if panel != nil {
      let text = commandLine.text(metrics: metrics, appearance: appearance)
      panel!.completions = commandLine.shownCompletions(belowRowsCount: text.rows.count, metrics: metrics)
      commandLine.hiddenRowsCount = text.hiddenRowsCount
      commandLine.shownRowsCount = text.rows.count
      rows = text
    }
    if panel != commandLinePanel {
      commandLinePanel = panel
      updates.isCommandLinePanelUpdated = true
    }
    showCommandLine(rows, columnsCount: metrics.commandLineColumnsCount, updates: &updates)

    let panelCursor = rows?.cursor.map { Cursor(gridID: Grid.CommandLineID, position: $0) }
    let cursor = panelCursor ?? neovimCursor.flatMap { grids[$0.gridID] == nil ? nil : $0 }
    if cursor != self.cursor {
      let oldCursor = self.cursor
      self.cursor = cursor
      cursorUpdated(from: oldCursor, updates: &updates)
    }
  }

  mutating func layoutMessages(updates: inout Updates) {
    guard let metrics = panelMetrics else {
      return
    }
    let lastRow = grids.values.lazy.compactMap { grid -> Int? in
      guard !grid.isHidden, case let .plain(window) = grid.associatedWindow else {
        return nil
      }
      return window.origin.row + window.size.rowsCount
    }.max()
    let bottomRow = min(lastRow ?? .max, metrics.gridSize.rowsCount)
    let cards = messages.cards(metrics: metrics, bottomRow: bottomRow, appearance: appearance)
    let messageCards = cards.isEmpty ? nil : MessageCards(cards: cards, bottomRow: bottomRow, corner: messagesCorner)
    if messageCards != self.messageCards {
      self.messageCards = messageCards
      updates.isMessageCardsUpdated = true
    }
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

  private mutating func showCommandLine(_ rows: PanelRows?, columnsCount: Int, updates: inout Updates) {
    let gridID = Grid.CommandLineID
    guard let rows else {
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
    let size = IntegerSize(columnsCount: columnsCount, rowsCount: rows.rows.count)
    let isPlaced = grids[gridID].map { !$0.isHidden && $0.size == size } ?? false
    if grids[gridID] == nil {
      grids[gridID] = .init(id: gridID, size: size, font: font, appearance: appearance)
      updates.merge(.needsDisplay, forGridWithID: gridID)
    } else if grids[gridID]!.size != size {
      apply(.resize(size), toGridWithID: gridID, updates: &updates)
    }
    let blank = Cell(character: " ", isDoubleWidth: false, highlightID: appearance.panelHighlightID(for: Highlight.defaultID))
    let dirtyRectangles = grids[gridID]!.applyLineUpdates(
      rows.rows.enumerated().map { row, cells in
        .init(originColumn: 0, cells: cells + [Cell](repeating: blank, count: columnsCount - cells.count), row: row)
      },
      font: font,
      appearance: appearance,
    )
    if !dirtyRectangles.isEmpty {
      updates.merge(.dirtyRectangles(dirtyRectangles), forGridWithID: gridID)
    }

    guard !isPlaced else {
      return
    }
    grids[gridID]!.associatedWindow = .floating(.init(
      id: .current,
      anchorGridID: Grid.OuterID,
      screenRow: 0,
      screenColumn: 0,
      isFocusable: false,
      zIndex: .max,
      compositingIndex: .max,
    ))
    grids[gridID]!.isHidden = false
    gridsHierarchy.addNode(id: gridID, parent: Grid.OuterID)
    updates.isGridsHierarchyUpdated = true
    updates.updatedLayoutGridIDs.insert(gridID)
  }
}
