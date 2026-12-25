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
      // The right half of a wide character goes with the left one.
      guard let character = cells[column].character else {
        return column > 0 && isPart(column - 1)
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

    // Chinese and Japanese put no spaces between words.
    let text = GridRowText(cells[start ..< end])
    guard let offset = text.offset(ofColumn: cell.column - start), let range = text.word(at: offset) else {
      return nil
    }
    let columns = text.columns(of: range)
    return .init(
      columns: start + columns.lowerBound ..< start + columns.upperBound,
      text: (text.string as NSString).substring(with: range),
      highlightID: cells[start + columns.lowerBound].highlightID,
    )
  }
}

/// One grid row as a string, and where each column is in it.
public struct GridRowText: Equatable, Sendable {
  public private(set) var string = ""

  /// The UTF-16 offset of the character in each column, the same for both halves
  /// of a wide one.
  private var columnOffsets = [Int]()

  public init(_ cells: some Sequence<Cell>) {
    for cell in cells {
      guard let character = cell.character else {
        columnOffsets.append(columnOffsets.last ?? 0)
        continue
      }
      columnOffsets.append(string.utf16.count)
      string.append(character)
    }
  }

  public func offset(ofColumn column: Int) -> Int? {
    columnOffsets.indices.contains(column) ? columnOffsets[column] : nil
  }

  /// At least one column, even for an empty range.
  public func columns(of range: NSRange) -> Range<Int> {
    let offset = columnOffsets.last { $0 <= range.location }
    let start = offset.flatMap(columnOffsets.firstIndex(of:)) ?? 0
    let end = columnOffsets.firstIndex { $0 >= NSMaxRange(range) } ?? columnOffsets.count
    return start ..< max(end, start + 1)
  }

  func word(at offset: Int) -> NSRange? {
    let string = string as NSString
    var word: NSRange? = nil
    string.enumerateSubstrings(
      in: .init(location: 0, length: string.length),
      options: [.byWords, .substringNotRequired],
    ) { _, range, _, stop in
      if NSLocationInRange(offset, range) {
        word = range
        stop.pointee = true
      }
    }
    return word
  }
}
