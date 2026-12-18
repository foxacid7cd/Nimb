// SPDX-License-Identifier: MIT

import AppKit
import NimbCore

@PublicInit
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

  init(cells: TwoDimensionalArray<Cell>) {
    self.cells = cells
    rowLayouts = cells.rowSlices
      .map(RowLayout.init(rowCells:))
  }
}

@PublicInit
public struct RowLayout: Sendable {
  public var parts: [RowPart]

  public init(rowCells: ArraySlice<Cell>) {
    var accumulator = RowPartsAccumulator(startColumn: 0)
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

    var accumulator = RowPartsAccumulator(startColumn: rebuilt.lowerBound)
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

private struct RowPartsAccumulator {
  private enum InternalPartContent {
    case whitespaceCharacters(count: Int)
    case doubleWidthCharacter(Cell, isWithSecondFillerCharacter: Bool)
    /// Accumulated as text, with the count carried alongside because counting
    /// a string's characters walks it.
    case singleWidthCharacters(String, count: Int)
  }

  private struct InternalPart {
    var content: InternalPartContent
    var highlightID: Highlight.ID
    var originColumn: Int
  }

  /// The column the first appended cell sits at, so a window rebuilt from
  /// the middle of a row still reports absolute origins.
  private let startColumn: Int
  private var cellsCount = 0
  private var internalParts: [InternalPart] = []

  var rowParts: [RowPart] {
    internalParts
      .map { internalPart in
        let content: RowPartContent =
          switch internalPart.content {
          case let .whitespaceCharacters(count):
            .whitespace(columnsCount: count)

          case let .doubleWidthCharacter(cell, isWithSecondFillerCharacter):
            .text(
              Self.text(of: cell) + (isWithSecondFillerCharacter ? " " : ""),
              cellsCount: isWithSecondFillerCharacter ? 2 : 1,
              isDoubleWidth: true,
            )

          case let .singleWidthCharacters(text, count):
            .text(text, cellsCount: count, isDoubleWidth: false)
          }
        return RowPart(
          content: content,
          highlightID: internalPart.highlightID,
          originColumn: internalPart.originColumn,
        )
      }
  }

  init(startColumn: Int) {
    self.startColumn = startColumn
  }

  private static func text(of cell: Cell) -> String {
    var text = ""
    cell.appendCharacter(to: &text)
    return text
  }

  mutating func append(_ cell: Cell) {
    defer { cellsCount += 1 }

    enum CellCharacterType {
      case whitespace
      case regular(isDoubleWidth: Bool)
      case missing
    }
    let cellCharacterType: CellCharacterType =
      if !cell.hasCharacter {
        .missing
      } else if cell.isWhitespace {
        .whitespace
      } else {
        .regular(isDoubleWidth: cell.isDoubleWidth)
      }

    // Indexed rather than through internalParts.last, which binds a copy and
    // makes appending to the run copy it -- quadratic in the run length.
    if !internalParts.isEmpty {
      let lastIndex = internalParts.index(before: internalParts.endIndex)
      if internalParts[lastIndex].highlightID == cell.highlightID {
        switch cellCharacterType {
        case .whitespace:
          if case let .whitespaceCharacters(count) = internalParts[lastIndex].content {
            internalParts[lastIndex].content = .whitespaceCharacters(count: count + 1)
            return
          }

        case .missing:
          if
            case let .doubleWidthCharacter(doubleWidthCell, false) = internalParts[lastIndex]
              .content
          {
            internalParts[lastIndex].content = .doubleWidthCharacter(
              doubleWidthCell,
              isWithSecondFillerCharacter: true,
            )
            return
          }

        case .regular(isDoubleWidth: false):
          if case .singleWidthCharacters(var text, let count) = internalParts[lastIndex].content {
            // Drop the enum's reference before appending so the storage is
            // uniquely referenced and grows in place.
            internalParts[lastIndex].content = .whitespaceCharacters(count: 0)
            cell.appendCharacter(to: &text)
            internalParts[lastIndex].content = .singleWidthCharacters(
              text,
              count: count + 1,
            )
            return
          }

        default:
          break
        }
      }
    }

    let content: InternalPartContent =
      switch cellCharacterType {
      case .whitespace:
        .whitespaceCharacters(count: 1)

      case let .regular(isDoubleWidth):
        if isDoubleWidth {
          .doubleWidthCharacter(cell, isWithSecondFillerCharacter: false)
        } else {
          .singleWidthCharacters(Self.text(of: cell), count: 1)
        }

      case .missing:
        .whitespaceCharacters(count: 1)
      }
    internalParts.append(
      .init(
        content: content,
        highlightID: cell.highlightID,
        originColumn: startColumn + cellsCount,
      ),
    )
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
}

@PublicInit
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
}
