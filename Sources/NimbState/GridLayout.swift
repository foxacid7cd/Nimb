// SPDX-License-Identifier: MIT

import AppKit
import NimbCore

public struct GridLayout: Sendable {
  public var cells: TwoDimensionalArray<Cell>
  public var rowLayouts: [RowLayout]

  public var columnsCount: Int {
    cells.columnsCount
  }

  public var rowsCount: Int {
    cells.rowsCount
  }

  public var size: IntegerSize {
    cells.size
  }

  public init(
    cells: TwoDimensionalArray<Cell>,
    rowLayouts: [RowLayout],
  ) {
    self.cells = cells
    self.rowLayouts = rowLayouts
  }

  init(cells: TwoDimensionalArray<Cell>) {
    self.cells = cells
    rowLayouts = cells.rowSlices
      .map(RowLayout.init(rowCells:))
  }
}

public struct RowLayout: Sendable {
  public var parts: [RowPart]

  public init(
    parts: [RowPart],
  ) {
    self.parts = parts
  }

  public init(rowCells: ArraySlice<Cell>) {
    var accumulator = RowPartsAccumulator(startColumn: 0, capacity: rowCells.count)
    for cell in rowCells {
      accumulator.append(cell)
    }
    self.init(parts: accumulator.rowParts)
  }

  /// Re-splits only the parts `columns` touches. `rowCells` is the whole row
  /// after the update, since the rebuilt window reaches past the edit.
  public mutating func replaceCells(
    columns: Range<Int>,
    rowCells: ArraySlice<Cell>,
  ) {
    guard
      !columns.isEmpty,
      let firstChanged = partIndex(containing: columns.lowerBound),
      let lastChanged = partIndex(containing: columns.upperBound - 1)
    else {
      self = .init(rowCells: rowCells)
      return
    }

    // One part either side, because the edited cells can merge into the run
    // next to them. Rebuilding from the neighbour's own start stops the cascade.
    let firstIndex = max(firstChanged - 1, 0)
    let lastIndex = min(lastChanged + 1, parts.count - 1)

    let rebuilt = parts[firstIndex].originColumn
      ..< parts[lastIndex].columnsRange.upperBound

    // Once the window covers the row there is nothing left to reuse, and the
    // straight rebuild is cheaper than splicing.
    guard rebuilt.count < rowCells.count else {
      self = .init(rowCells: rowCells)
      return
    }

    var accumulator = RowPartsAccumulator(startColumn: rebuilt.lowerBound, capacity: rebuilt.count)
    for column in rebuilt {
      accumulator.append(rowCells[rowCells.startIndex + column])
    }

    // The window spans the same columns as the parts it replaces, so every
    // part after it keeps its origin.
    parts.replaceSubrange(firstIndex ... lastIndex, with: accumulator.rowParts)
  }

  /// The part covering `column`. Parts are contiguous and ordered, so this is
  /// a binary search.
  private func partIndex(containing column: Int) -> Int? {
    var low = 0
    var high = parts.count - 1
    while low <= high {
      let middle = (low + high) / 2
      let range = parts[middle].columnsRange
      if column < range.lowerBound {
        high = middle - 1
      } else if column >= range.upperBound {
        low = middle + 1
      } else {
        return middle
      }
    }
    return nil
  }
}

/// Builds every part's text into one UTF-8 buffer and makes each String once,
/// rather than appending to a String per cell.
private struct RowPartsAccumulator {
  private enum Kind {
    case whitespace
    case singleWidth
    case doubleWidth(hasFiller: Bool)
  }

  private struct InternalPart {
    var kind: Kind
    var cellsCount: Int
    /// Where the part's text starts in the buffer; it ends where the next begins.
    var textStart: Int
    var highlightID: Highlight.ID
    var originColumn: Int
  }

  /// The column the first appended cell sits at, so a window rebuilt from
  /// the middle of a row still reports absolute origins.
  private let startColumn: Int
  private var cellsCount = 0
  private var internalParts: [InternalPart] = []
  private var text: [UInt8] = []

  var rowParts: [RowPart] {
    var parts = [RowPart]()
    parts.reserveCapacity(internalParts.count)
    text.withUnsafeBufferPointer { text in
      for index in internalParts.indices {
        let part = internalParts[index]
        let textEnd = index + 1 < internalParts.count ? internalParts[index + 1].textStart : text.count
        let partText = UnsafeBufferPointer(rebasing: text[part.textStart ..< textEnd])
        let content: RowPartContent =
          switch part.kind {
          case .whitespace:
            .whitespace(columnsCount: part.cellsCount)

          case .singleWidth:
            .text(String(decoding: partText, as: UTF8.self), cellsCount: part.cellsCount, isDoubleWidth: false)

          case let .doubleWidth(hasFiller):
            .text(
              String(decoding: partText, as: UTF8.self) + (hasFiller ? " " : ""),
              cellsCount: part.cellsCount,
              isDoubleWidth: true,
            )
          }
        parts.append(.init(content: content, highlightID: part.highlightID, originColumn: part.originColumn))
      }
    }
    return parts
  }

  init(startColumn: Int, capacity: Int) {
    self.startColumn = startColumn
    text.reserveCapacity(capacity)
  }

  mutating func append(_ cell: Cell) {
    defer { cellsCount += 1 }

    let isMissing = !cell.hasCharacter
    let isWhitespace = !isMissing && cell.isWhitespace

    if let last = internalParts.indices.last, internalParts[last].highlightID == cell.highlightID {
      switch internalParts[last].kind {
      case .whitespace where isWhitespace:
        internalParts[last].cellsCount += 1
        return

      case .doubleWidth(hasFiller: false) where isMissing:
        internalParts[last].kind = .doubleWidth(hasFiller: true)
        internalParts[last].cellsCount += 1
        return

      case .singleWidth where !isMissing && !isWhitespace && !cell.isDoubleWidth:
        cell.appendUTF8(to: &text)
        internalParts[last].cellsCount += 1
        return

      default:
        break
      }
    }

    let kind: Kind =
      if isMissing || isWhitespace {
        .whitespace
      } else if cell.isDoubleWidth {
        .doubleWidth(hasFiller: false)
      } else {
        .singleWidth
      }
    let textStart = text.count
    if !isMissing, !isWhitespace {
      cell.appendUTF8(to: &text)
    }
    internalParts.append(.init(
      kind: kind,
      cellsCount: 1,
      textStart: textStart,
      highlightID: cell.highlightID,
      originColumn: startColumn + cellsCount,
    ))
  }
}

public enum RowPartContent: Sendable, Hashable {
  /// The part's text and how many grid cells it covers. Text rather than
  /// per-cell characters, because CoreText and the draw run cache both want it.
  case text(String, cellsCount: Int, isDoubleWidth: Bool)
  case whitespace(columnsCount: Int)

  public var columnsCount: Int {
    switch self {
    case let .text(_, cellsCount, _):
      cellsCount
    case let .whitespace(columnsCount):
      columnsCount
    }
  }

  public var isWhitespace: Bool {
    switch self {
    case .whitespace:
      true
    default:
      false
    }
  }

  /// FNV-1a over the UTF-8, cheaper than Hasher for short text.
  var fnv1aHash: UInt64 {
    var hash: UInt64 = 0xCBF2_9CE4_8422_2325
    func mix(_ byte: UInt8) {
      hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01B3
    }
    switch self {
    case let .text(text, cellsCount, isDoubleWidth):
      for byte in text.utf8 {
        mix(byte)
      }
      mix(UInt8(truncatingIfNeeded: cellsCount))
      mix(isDoubleWidth ? 1 : 0)

    case let .whitespace(columnsCount):
      mix(0xFF)
      mix(UInt8(truncatingIfNeeded: columnsCount))
    }
    return hash
  }

  /// Byte-wise, unlike String's ==, which normalises; pairs with fnv1aHash.
  func isIdentical(to other: Self) -> Bool {
    switch (self, other) {
    case let (.text(text, cellsCount, isDoubleWidth), .text(otherText, otherCellsCount, otherIsDoubleWidth)):
      cellsCount == otherCellsCount && isDoubleWidth == otherIsDoubleWidth && text.utf8.elementsEqual(otherText.utf8)
    case let (.whitespace(columnsCount), .whitespace(otherColumnsCount)):
      columnsCount == otherColumnsCount
    default:
      false
    }
  }
}

public struct RowPart: Sendable, Hashable {
  public var content: RowPartContent
  public var highlightID: Highlight.ID
  public var originColumn: Int

  public var columnsCount: Int {
    content.columnsCount
  }

  public var columnsRange: Range<Int> {
    originColumn ..< originColumn + columnsCount
  }

  public init(
    content: RowPartContent,
    highlightID: Highlight.ID,
    originColumn: Int,
  ) {
    self.content = content
    self.highlightID = highlightID
    self.originColumn = originColumn
  }
}
