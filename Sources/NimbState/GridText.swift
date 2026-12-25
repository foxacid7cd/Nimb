// SPDX-License-Identifier: MIT

import Foundation
import NimbCore

/// A word in one grid row, for a dictionary lookup.
public struct GridWord: Equatable, Sendable {
  public var columns: Range<Int>
  public var text: String
  /// Of its first character.
  public var highlightID: Highlight.ID

  public static func find(in layout: GridLayout, at cell: IntegerPoint) -> GridWord? {
    guard (0 ..< layout.rowsCount).contains(cell.row) else {
      return nil
    }
    let cells = Array(layout.cells.rowSlice(cell.row))
    func isPart(_ column: Int) -> Bool {
      guard let character = cells[column].character else {
        return false
      }
      return character.isLetter || character.isNumber || character == "'"
    }
    guard cells.indices.contains(cell.column), isPart(cell.column) else {
      return nil
    }
    var start = cell.column
    while start > 0, isPart(start - 1) {
      start -= 1
    }
    var end = cell.column + 1
    while end < cells.count, isPart(end) {
      end += 1
    }
    return .init(
      columns: start ..< end,
      text: String(cells[start ..< end].compactMap(\.character)),
      highlightID: cells[start].highlightID,
    )
  }
}

/// One grid row as a string, and where each column is in it.
public struct GridRowText: Equatable, Sendable {
  public private(set) var string = ""

  /// The UTF-16 offset each column starts at.
  private var columnOffsets = [Int]()

  public init(_ cells: some Sequence<Cell>) {
    for cell in cells {
      columnOffsets.append(string.utf16.count)
      if let character = cell.character {
        string.append(character)
      }
    }
  }

  public func offset(ofColumn column: Int) -> Int? {
    columnOffsets.indices.contains(column) ? columnOffsets[column] : nil
  }

  /// At least one column, even for an empty range.
  public func columns(of range: NSRange) -> Range<Int> {
    let start = columnOffsets.lastIndex { $0 <= range.location } ?? 0
    let end = columnOffsets.firstIndex { $0 >= NSMaxRange(range) } ?? columnOffsets.count
    return start ..< max(end, start + 1)
  }
}
