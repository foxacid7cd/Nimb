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
    self.init(parts: RowPart.split(rowCells, startColumn: 0))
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

    let window = rowCells[rowCells.startIndex + rebuilt.lowerBound ..< rowCells.startIndex + rebuilt.upperBound]

    // The window spans the same columns as the parts it replaces, so every
    // part after it keeps its origin.
    parts.replaceSubrange(firstIndex ... lastIndex, with: RowPart.split(window, startColumn: rebuilt.lowerBound))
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

public enum RowPartContent: Sendable, Hashable {
  /// The part's text and how many grid cells it covers. Text rather than
  /// per-cell characters, because CoreText and the draw run cache both want it.
  case text(String, cellsCount: Int, isDoubleWidth: Bool)
  case whitespace(columnsCount: Int)

  static let fnv1aSeed: UInt64 = 0xCBF2_9CE4_8422_2325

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

  var fnv1aHash: UInt64 {
    var hash = Self.fnv1aSeed
    combineFNV1a(into: &hash)
    return hash
  }

  /// FNV-1a over the UTF-8, cheaper than Hasher for short text.
  func combineFNV1a(into hash: inout UInt64) {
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

  /// Splits cells into runs of one highlight and kind. `startColumn` is the
  /// column of the first, for a window from the middle of a row.
  static func split(_ cells: ArraySlice<Cell>, startColumn: Int) -> [RowPart] {
    var parts = [RowPart]()
    parts.reserveCapacity(min(cells.count, 16))
    var start = cells.startIndex
    while start < cells.endIndex {
      let first = cells[start]
      let highlightID = first.highlightID
      var end = start + 1
      let content: RowPartContent

      if !first.hasCharacter || first.isWhitespace {
        while end < cells.endIndex, cells[end].highlightID == highlightID, cells[end].hasCharacter, cells[end].isWhitespace {
          end += 1
        }
        content = .whitespace(columnsCount: end - start)
      } else if first.isDoubleWidth {
        let hasFiller = end < cells.endIndex && cells[end].highlightID == highlightID && !cells[end].hasCharacter
        if hasFiller {
          end += 1
        }
        content = .text(
          text(of: cells[start ... start]) + (hasFiller ? " " : ""),
          cellsCount: end - start,
          isDoubleWidth: true,
        )
      } else {
        while
          end < cells.endIndex,
          cells[end].highlightID == highlightID,
          cells[end].hasCharacter,
          !cells[end].isDoubleWidth,
          !cells[end].isWhitespace
        {
          end += 1
        }
        content = .text(text(of: cells[start ..< end]), cellsCount: end - start, isDoubleWidth: false)
      }

      parts.append(.init(content: content, highlightID: highlightID, originColumn: startColumn + start - cells.startIndex))
      start = end
    }
    return parts
  }

  private static func text(of cells: ArraySlice<Cell>) -> String {
    if cells.allSatisfy({ $0.asciiByte != nil }) {
      return String(unsafeUninitializedCapacity: cells.count) { buffer in
        for (index, cell) in cells.enumerated() {
          buffer[index] = cell.asciiByte!
        }
        return cells.count
      }
    }
    var bytes = [UInt8]()
    bytes.reserveCapacity(cells.count * 4)
    for cell in cells {
      cell.appendUTF8(to: &bytes)
    }
    return String(decoding: bytes, as: UTF8.self)
  }
}
