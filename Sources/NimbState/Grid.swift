// SPDX-License-Identifier: MIT

import NimbCore
import NimbNeovim

public struct Grid: Sendable, Identifiable {
  public enum AssociatedWindow: Sendable {
    case plain(Window)
    case floating(FloatingWindow)
    case external(ExternalWindow)
  }

  public enum Update: Sendable {
    case resize(IntegerSize)
    case scroll(rectangle: IntegerRectangle, offset: IntegerSize)
    case clear
    case cursor(style: CursorStyle, position: IntegerPoint)
    case clearCursor
  }

  /// How far a grid's rows moved over a frame, for renderers that animate it.
  public struct ScrollUpdate: Sendable, Equatable {
    public static let discontinuous = Self(rectangle: nil, rowsCount: 0)

    /// The rectangle that moved, or nil once anything else moved or redrew
    /// the rows, so the motion cannot be followed.
    public var rectangle: IntegerRectangle? = nil
    /// Positive when the text moved up.
    public var rowsCount: Int

    public init(rectangle: IntegerRectangle?, rowsCount: Int) {
      self.rectangle = rectangle
      self.rowsCount = rowsCount
    }

    public mutating func formUnion(_ other: Self) {
      if rectangle != nil, rectangle == other.rectangle {
        rowsCount += other.rowsCount
      } else {
        self = .discontinuous
      }
    }
  }

  public enum UpdateResult: Sendable {
    case dirtyRectangles([IntegerRectangle])
    case needsDisplay

    /// The rectangles, merged. Coalescing lazily rather than in `formUnion`,
    /// since only one caller looks at the list and it accumulates all frame.
    public var coalescedRectangles: [IntegerRectangle] {
      switch self {
      case let .dirtyRectangles(dirtyRectangles):
        Self.coalesce(dirtyRectangles)
      case .needsDisplay:
        []
      }
    }

    public static func coalesced(_ dirtyRectangles: [IntegerRectangle]) -> Self {
      .dirtyRectangles(coalesce(dirtyRectangles))
    }

    private static func coalesce(_ dirtyRectangles: [IntegerRectangle]) -> [IntegerRectangle] {
      guard dirtyRectangles.count > 1 else {
        return dirtyRectangles
      }

      var coalescedRectangles: [IntegerRectangle] = []

      for dirtyRectangle in dirtyRectangles {
        guard dirtyRectangle.size.columnsCount > 0, dirtyRectangle.size.rowsCount > 0 else {
          continue
        }

        var mergedRectangle = dirtyRectangle
        var index = 0
        while index < coalescedRectangles.count {
          if shouldCoalesce(coalescedRectangles[index], with: mergedRectangle) {
            mergedRectangle = union(of: mergedRectangle, and: coalescedRectangles.remove(at: index))
          } else {
            index += 1
          }
        }

        coalescedRectangles.append(mergedRectangle)
      }

      return coalescedRectangles
    }

    private static func shouldCoalesce(
      _ lhs: IntegerRectangle,
      with rhs: IntegerRectangle,
    )
    -> Bool {
      lhs.intersects(with: rhs)
        || (lhs.rows == rhs.rows && rangesTouchOrOverlap(lhs.columns, rhs.columns))
        || (lhs.columns == rhs.columns && rangesTouchOrOverlap(lhs.rows, rhs.rows))
    }

    private static func union(
      of lhs: IntegerRectangle,
      and rhs: IntegerRectangle,
    )
    -> IntegerRectangle {
      let minColumn = min(lhs.minColumn, rhs.minColumn)
      let minRow = min(lhs.minRow, rhs.minRow)
      let maxColumn = max(lhs.maxColumn, rhs.maxColumn)
      let maxRow = max(lhs.maxRow, rhs.maxRow)

      return .init(
        origin: .init(column: minColumn, row: minRow),
        size: .init(
          columnsCount: maxColumn - minColumn,
          rowsCount: maxRow - minRow,
        ),
      )
    }

    private static func rangesTouchOrOverlap<T: Comparable>(
      _ lhs: Range<T>,
      _ rhs: Range<T>,
    )
    -> Bool {
      lhs.lowerBound <= rhs.upperBound && rhs.lowerBound <= lhs.upperBound
    }

    public mutating func formUnion(_ other: Self) {
      switch (self, other) {
      case (
        .dirtyRectangles(var accumulator),
        let .dirtyRectangles(dirtyRectangles),
      ):
        accumulator += dirtyRectangles
        self = .dirtyRectangles(accumulator)

      case (_, .needsDisplay):
        self = .needsDisplay

      default:
        break
      }
    }
  }

  public struct LineUpdatesResult: Sendable {
    public var row: Int
    public var rowCells: [Cell]
    public var rowLayout: RowLayout
    public var rowDrawRun: RowDrawRun
    public var dirtyRectangles: [IntegerRectangle]
    public var shouldUpdateCursorDrawRun: Bool

    public init(
      row: Int,
      rowCells: [Cell],
      rowLayout: RowLayout,
      rowDrawRun: RowDrawRun,
      dirtyRectangles: [IntegerRectangle],
      shouldUpdateCursorDrawRun: Bool,
    ) {
      self.row = row
      self.rowCells = rowCells
      self.rowLayout = rowLayout
      self.rowDrawRun = rowDrawRun
      self.dirtyRectangles = dirtyRectangles
      self.shouldUpdateCursorDrawRun = shouldUpdateCursorDrawRun
    }
  }

  public struct LineUpdate: Sendable {
    public var originColumn: Int
    public var cells: [Cell]
    public var row: Int

    public init(
      originColumn: Int,
      cells: [Cell],
      row: Int,
    ) {
      self.originColumn = originColumn
      self.cells = cells
      self.row = row
    }
  }

  public static let OuterID = 1
  /// Nimb's own grids. Neovim numbers its from 1.
  public static let CommandLineID = -1
  public static let CompletionsID = -2

  public var id: Int
  public var layout: GridLayout
  public var drawRuns: GridDrawRuns
  public var associatedWindow: AssociatedWindow? = nil
  public var isHidden: Bool

  public var size: IntegerSize {
    layout.size
  }

  public var windowSizeOrSize: IntegerSize {
    if case let .plain(window) = associatedWindow {
      window.size
    } else {
      size
    }
  }

  public var rowsCount: Int {
    size.rowsCount
  }

  public var columnsCount: Int {
    size.columnsCount
  }

  public var isFocusable: Bool {
    switch associatedWindow {
    case .plain:
      true
    case let .floating(floatingWindow):
      floatingWindow.isFocusable
    case .external:
      true
    default:
      true
    }
  }

  public init(
    id: Int,
    layout: GridLayout,
    drawRuns: GridDrawRuns,
    associatedWindow: AssociatedWindow? = nil,
    isHidden: Bool,
  ) {
    self.id = id
    self.layout = layout
    self.drawRuns = drawRuns
    self.associatedWindow = associatedWindow
    self.isHidden = isHidden
  }

  public init(
    id: Int,
    size: IntegerSize,
    font: Font,
    appearance: Appearance,
  ) {
    let layout = GridLayout(cells: .init(
      size: size,
      repeatingElement: Cell.whitespace,
    ))

    self.id = id
    self.layout = layout
    drawRuns = .init(
      layout: layout,
      font: font,
      appearance: appearance,
    )
    associatedWindow = nil
    isHidden = false
  }

  private static func sharedShapingColumns(changed columns: Range<Int>, old: RowDrawRun, new: RowDrawRun) -> Range<Int>? {
    let oldColumns = old.sharedShapingColumns(overlapping: columns)
    let newColumns = new.sharedShapingColumns(overlapping: columns)
    if let oldColumns, let newColumns {
      return min(oldColumns.lowerBound, newColumns.lowerBound) ..< max(oldColumns.upperBound, newColumns.upperBound)
    }
    return oldColumns ?? newColumns
  }

  public mutating func apply(
    update: Update,
    font: Font,
    appearance: Appearance,
  )
    -> UpdateResult?
  {
    switch update {
    case let .resize(integerSize):
      let copyColumnsCount = min(layout.columnsCount, integerSize.columnsCount)
      let copyColumnsRange = 0 ..< copyColumnsCount
      let copyRowsCount = min(layout.rowsCount, integerSize.rowsCount)
      var cells = TwoDimensionalArray<Cell>(
        size: integerSize,
        repeatingElement: .whitespace,
      )
      for row in 0 ..< copyRowsCount {
        cells.replaceRow(
          row,
          columns: copyColumnsRange,
          with: layout.cells.rowSlice(row, columns: copyColumnsRange),
        )
      }
      layout = .init(cells: cells)

      // Reshaped in place, since rows keep their index across a resize and
      // index-aligned reuse can keep whatever survived. The font is unchanged.
      drawRuns.renderDrawRuns(for: layout, font: font, appearance: appearance)

      // Kept rather than cleared and restored; dropped only when the new size
      // no longer contains it.
      if
        let cursorDrawRun = drawRuns.cursorDrawRun,
        cursorDrawRun.origin.column >= integerSize.columnsCount
        || cursorDrawRun.origin.row >= integerSize.rowsCount
      {
        drawRuns.cursorDrawRun = nil
      }
      _ = rebuildCursorDrawRun(font: font, appearance: appearance)

      return .needsDisplay

    case let .scroll(rectangle, offset):
      if offset.columnsCount != 0 {
        logger.error("horizontal scroll not supported!!!")
      }

      let toRectangle = rectangle
        .applying(offset: -offset)
        .intersection(with: rectangle)

      let isFullWidth = rectangle.size.columnsCount == size.columnsCount
      // Only the narrower case reads the old cells; binding them otherwise
      // would make the first write copy the whole grid.
      let cellsCopy = isFullWidth ? nil : layout.cells

      // A full-width scroll only changes which row is where, so renumber them
      // and leave every cell put. Disturbed rows are destinations and sources.
      // Layouts and draw runs rotate too: recycled rows must match their cells,
      // which a line update equal to them leaves untouched.
      var disturbedRows = toRectangle.rows
      if isFullWidth {
        let lower = min(
          toRectangle.rows.lowerBound,
          toRectangle.rows.lowerBound + offset.rowsCount,
        )
        let upper = max(
          toRectangle.rows.upperBound,
          toRectangle.rows.upperBound + offset.rowsCount,
        )
        layout.cells.rotateRows(lower ..< upper, by: offset.rowsCount)
        layout.rowLayouts.rotate(lower ..< upper, by: offset.rowsCount)
        drawRuns.rowDrawRuns.rotate(lower ..< upper, by: offset.rowsCount)
        disturbedRows = lower ..< upper
      }

      var dirtyColumns = toRectangle.columns
      for toRow in toRectangle.rows {
        let fromRow = toRow + offset.rowsCount

        if !isFullWidth {
          let oldRow = drawRuns.rowDrawRuns[toRow]
          layout.cells.replaceRow(
            toRow,
            columns: rectangle.columns,
            with: cellsCopy!.rowSlice(fromRow, columns: rectangle.columns),
          )
          layout.rowLayouts[toRow] = .init(rowCells: layout.cells.rowSlice(toRow))
          let newRow = RowDrawRun(
            row: toRow,
            layout: layout.rowLayouts[toRow],
            font: font,
            appearance: appearance,
            old: oldRow,
          )
          drawRuns.rowDrawRuns[toRow] = newRow
          if let sharedColumns = Self.sharedShapingColumns(changed: toRectangle.columns, old: oldRow, new: newRow) {
            dirtyColumns = min(dirtyColumns.lowerBound, sharedColumns.lowerBound)
              ..< max(dirtyColumns.upperBound, sharedColumns.upperBound)
          }
        }
      }

      if
        let cursorDrawRun = drawRuns.cursorDrawRun,
        disturbedRows.contains(cursorDrawRun.origin.row)
      {
        _ = rebuildCursorDrawRun(font: font, appearance: appearance)
      }

      if isFullWidth {
        return .dirtyRectangles([rectangle])
      }
      return .dirtyRectangles([.init(
        origin: .init(column: dirtyColumns.lowerBound, row: toRectangle.minRow),
        size: .init(columnsCount: dirtyColumns.count, rowsCount: toRectangle.size.rowsCount),
      )])

    case .clear:
      layout.cells = .init(size: layout.cells.size, repeatingElement: .whitespace)
      layout.rowLayouts = layout.cells.rowSlices
        .map(RowLayout.init(rowCells:))
      drawRuns.renderDrawRuns(for: layout, font: font, appearance: appearance)
      _ = rebuildCursorDrawRun(font: font, appearance: appearance)
      return .needsDisplay

    case let .cursor(style, position):
      let columnsCount =
        if position.row < layout.rowsCount, position.column < layout.columnsCount {
          layout.cells[position].isDoubleWidth ? 2 : 1
        } else {
          1
        }
      drawRuns.cursorDrawRun = .init(
        layout: layout,
        rowDrawRuns: drawRuns.rowDrawRuns,
        origin: position,
        columnsCount: columnsCount,
        style: style,
        font: font,
        appearance: appearance,
      )
      return .dirtyRectangles(
        [
          .init(
            origin: position,
            size: .init(columnsCount: columnsCount, rowsCount: 1),
          ),
        ],
      )

    case .clearCursor:
      guard let cursorDrawRun = drawRuns.cursorDrawRun else {
        return nil
      }
      drawRuns.cursorDrawRun = nil
      return .dirtyRectangles([cursorDrawRun.rectangle])
    }
  }

  public mutating func applyLineUpdate(
    originColumn: Int,
    cells: [Cell],
    row: Int,
    font: Font,
    appearance: Appearance,
  )
  -> IntegerRectangle {
    applyLineUpdates(
      [.init(originColumn: originColumn, cells: cells, row: row)],
      font: font,
      appearance: appearance,
    )[0]
  }

  public mutating func applyLineUpdates(
    _ lineUpdates: some Sequence<LineUpdate>,
    font: Font,
    appearance: Appearance,
  )
  -> [IntegerRectangle] {
    var changedColumnsByRow = [Int: Range<Int>]()
    var changedRows = [Int]()
    var dirtyRectangles = [IntegerRectangle]()

    for update in lineUpdates {
      let columns = update.originColumn ..< update.originColumn + update.cells.count
      if layout.cells.rowSlice(update.row, columns: columns).elementsEqual(update.cells) {
        renderStats.count(.unchangedCells, by: update.cells.count)
        continue
      }
      layout.cells.replaceRow(update.row, columns: columns, with: update.cells)

      if let existing = changedColumnsByRow[update.row] {
        changedColumnsByRow[update.row] = min(existing.lowerBound, columns.lowerBound)
          ..< max(existing.upperBound, columns.upperBound)
      } else {
        changedColumnsByRow[update.row] = columns
        changedRows.append(update.row)
      }

      dirtyRectangles.append(.init(
        origin: .init(column: update.originColumn, row: update.row),
        size: .init(columnsCount: update.cells.count, rowsCount: 1),
      ))
    }

    var sharedDirtyColumnsByRow: [Int: Range<Int>] = [:]
    for row in changedRows {
      let columns = changedColumnsByRow[row]!
      let oldRow = drawRuns.rowDrawRuns[row]
      layout.rowLayouts[row].replaceCells(
        columns: columns,
        rowCells: layout.cells.rowSlice(row),
      )
      let newRow = RowDrawRun(
        row: row,
        layout: layout.rowLayouts[row],
        font: font,
        appearance: appearance,
        old: oldRow,
      )
      drawRuns.rowDrawRuns[row] = newRow
      sharedDirtyColumnsByRow[row] = Self.sharedShapingColumns(changed: columns, old: oldRow, new: newRow)
    }
    if !sharedDirtyColumnsByRow.isEmpty {
      for index in dirtyRectangles.indices {
        let rect = dirtyRectangles[index]
        if let columns = sharedDirtyColumnsByRow[rect.minRow] {
          let start = min(rect.minColumn, columns.lowerBound)
          let end = max(rect.maxColumn, columns.upperBound)
          dirtyRectangles[index] = .init(
            origin: .init(column: start, row: rect.minRow),
            size: .init(columnsCount: end - start, rowsCount: 1),
          )
        }
      }
    }

    if
      let cursorRow = drawRuns.cursorDrawRun?.origin.row,
      changedColumnsByRow[cursorRow] != nil,
      let cursorRectangle = rebuildCursorDrawRun(font: font, appearance: appearance)
    {
      dirtyRectangles.append(cursorRectangle)
    }

    return dirtyRectangles
  }

  public mutating func flushDrawRuns(font: Font, appearance: Appearance) {
    // Says outright that nothing may be reused, rather than disabling reuse
    // indirectly by emptying each row's cache.
    drawRuns.renderDrawRuns(for: layout, font: font, appearance: appearance, reusingOld: false)
    if let cursorDrawRun = drawRuns.cursorDrawRun {
      drawRuns.cursorDrawRun = .init(
        layout: layout,
        rowDrawRuns: drawRuns.rowDrawRuns,
        origin: cursorDrawRun.origin,
        columnsCount: cursorDrawRun.columnsCount,
        style: cursorDrawRun.style,
        font: font,
        appearance: appearance,
      )
    }
  }

  public mutating func refreshDrawRuns(
    forHighlightIDs highlightIDs: Set<Highlight.ID>,
    font: Font,
    appearance: Appearance,
  )
  -> Bool {
    var didRefresh = false
    for row in layout.rowLayouts.indices where layout.rowLayouts[row].parts.contains(where: {
      highlightIDs.contains($0.highlightID)
    }) {
      drawRuns.rowDrawRuns[row] = RowDrawRun(
        row: row,
        layout: layout.rowLayouts[row],
        font: font,
        appearance: appearance,
        old: drawRuns.rowDrawRuns[row],
      )
      didRefresh = true
    }

    if didRefresh, drawRuns.cursorDrawRun != nil {
      drawRuns.cursorDrawRun!.updateParent(
        with: layout,
        rowDrawRuns: drawRuns.rowDrawRuns,
        font: font,
      )
    }
    return didRefresh
  }

  /// Neovim sends the cursor only when it moves, so one over cells that changed
  /// is rebuilt here; otherwise it keeps showing the old text. Returns its area.
  private mutating func rebuildCursorDrawRun(font: Font, appearance: Appearance) -> IntegerRectangle? {
    guard let cursorDrawRun = drawRuns.cursorDrawRun else {
      return nil
    }
    _ = apply(
      update: .cursor(style: cursorDrawRun.style, position: cursorDrawRun.origin),
      font: font,
      appearance: appearance,
    )
    return drawRuns.cursorDrawRun?.rectangle ?? cursorDrawRun.rectangle
  }
}

public extension [Grid.ID: Grid.ScrollUpdate] {
  mutating func formUnion(_ other: Self) {
    for (gridID, scroll) in other {
      if var accumulator = self[gridID] {
        accumulator.formUnion(scroll)
        self[gridID] = accumulator
      } else {
        self[gridID] = scroll
      }
    }
  }
}

public extension [Grid.ID: Grid.UpdateResult] {
  mutating func formUnion(_ other: Self) {
    for (gridID, gridUpdate) in other {
      if var accumulator = self[gridID] {
        accumulator.formUnion(gridUpdate)
        self[gridID] = accumulator
      } else {
        self[gridID] = gridUpdate
      }
    }
  }
}
