// SPDX-License-Identifier: MIT

import NimbCore
import NimbNeovim

public extension Actions {
  struct SetExtraCursors: Action {
    public var value: NimbCursors

    public init(value: NimbCursors) {
      self.value = value
    }

    public func apply(to state: inout State, handleError: @Sendable (Error) -> Void) -> State.Updates {
      guard value != state.extraCursors else {
        return .init()
      }
      state.extraCursors = value
      var updates = State.Updates(needFlush: true)
      state.layoutExtraCursors(isForced: true, updates: &updates)
      return updates
    }
  }

  struct SetLanguageMapping: Action {
    public var isOn: Bool

    public init(isOn: Bool) {
      self.isOn = isOn
    }

    public func apply(to state: inout State, handleError: @Sendable (Error) -> Void) -> State.Updates {
      guard isOn != state.isLanguageMappingOn else {
        return .init()
      }
      state.isLanguageMappingOn = isOn
      var updates = State.Updates(needFlush: true)
      state.cursorUpdated(updates: &updates)
      state.layoutExtraCursors(updates: &updates)
      return updates
    }
  }
}

extension State {
  /// Neovim sends where they are ahead of the text there, so any change to a
  /// grid, or to the shape of the cursor, builds them anew.
  mutating func layoutExtraCursors(isForced: Bool = false, updates: inout Updates) {
    let isForced = isForced || updates.isCursorUpdated || updates.isGridsHierarchyUpdated
    let colors = extraCursors.background.map { background in
      CursorDrawRun.Colors(
        foreground: extraCursors.foreground.map { .init(rgb: $0) } ?? appearance.defaultBackgroundColor,
        background: .init(rgb: background),
      )
    }
    for gridID in Array(grids.keys) where isForced || updates.gridUpdates[gridID] != nil {
      let positions = grids[gridID]!.textWindowID.flatMap { extraCursors.positions[$0] } ?? []
      let rectangles = grids[gridID]!.setExtraCursors(
        at: positions,
        style: currentCursorStyle,
        colors: colors,
        font: font,
        appearance: appearance,
      )
      if !rectangles.isEmpty {
        updates.merge(.dirtyRectangles(rectangles), forGridWithID: gridID)
      }
    }
  }
}

extension Grid {
  /// Returns the area of the ones there were and the ones there are.
  mutating func setExtraCursors(
    at positions: [IntegerPoint],
    style: CursorStyle?,
    colors: CursorDrawRun.Colors?,
    font: Font,
    appearance: Appearance,
  )
  -> [IntegerRectangle] {
    let previous = drawRuns.extraCursorDrawRuns
    guard !positions.isEmpty || !previous.isEmpty else {
      return []
    }
    let bounds = IntegerRectangle(size: size)
    drawRuns.extraCursorDrawRuns = positions.compactMap { position in
      guard let style, style.cursorShape != nil, bounds.contains(position) else {
        return nil
      }
      var drawRun = CursorDrawRun(
        layout: layout,
        rowDrawRuns: drawRuns.rowDrawRuns,
        origin: position,
        columnsCount: layout.cells[position].isDoubleWidth ? 2 : 1,
        style: style,
        font: font,
        appearance: appearance,
      )
      drawRun?.ownColors = colors
      return drawRun
    }
    return (previous + drawRuns.extraCursorDrawRuns).map(\.rectangle)
  }
}
