// SPDX-License-Identifier: MIT

import NimbState
import XCTest

final class RowLayoutTests: XCTestCase {
  func testPartsMatchReference() {
    let rows: [[Cell]] = [
      cells("  hello  world  ", highlightIDs: [0, 0, 1, 1, 1, 1, 1, 0, 0, 2, 2, 2, 2, 2, 0, 0]),
      cells("tab\tand\u{A0}nbsp ünïcödé €uro 😀x", highlightIDs: nil),
      [Cell(character: "日", isDoubleWidth: true, highlightID: 3), Cell(character: nil, isDoubleWidth: false, highlightID: 3)]
        + cells("ab", highlightIDs: nil)
        + [Cell(character: "本", isDoubleWidth: true, highlightID: 0), Cell(character: nil, isDoubleWidth: false, highlightID: 4)]
        + [Cell(character: nil, isDoubleWidth: false, highlightID: 0), Cell(character: " ", isDoubleWidth: false, highlightID: 0)],
      [
        Cell(character: "e\u{301}", isDoubleWidth: false, highlightID: 0),
        Cell(character: "x", isDoubleWidth: false, highlightID: 0),
        Cell(character: "👍🏽", isDoubleWidth: true, highlightID: 0),
        Cell(character: nil, isDoubleWidth: false, highlightID: 0),
      ],
      [],
    ]
    for (index, row) in rows.enumerated() {
      XCTAssertEqual(RowLayout(rowCells: row[...]).parts, referenceParts(row), "row \(index)")
    }
  }

  func testWindowedRebuildMatchesFullRebuild() {
    var row = cells("let value = compute(alpha, beta) // note", highlightIDs: nil)
    var layout = RowLayout(rowCells: row[...])
    for (column, character) in [(4, "V"), (20, " "), (21, "Ж"), (0, " "), (39, "!")] {
      row[column] = Cell(character: Character(character), isDoubleWidth: false, highlightID: column % 3)
      layout.replaceCells(columns: column ..< column + 1, rowCells: row[...])
      XCTAssertEqual(layout.parts, referenceParts(row), "column \(column)")
    }
  }

  @MainActor
  func testDrawRunsFollowShiftedParts() {
    let font = Font()
    let appearance = Appearance()
    let before = cells("alpha beta gamma delta", highlightIDs: nil)
    let after = cells("new alpha beta  gamma delta", highlightIDs: nil)
    let old = RowDrawRun(row: 0, layout: RowLayout(rowCells: before[...]), font: font, appearance: appearance, old: nil)
    let layout = RowLayout(rowCells: after[...])
    let updated = RowDrawRun(row: 0, layout: layout, font: font, appearance: appearance, old: old)
    let fresh = RowDrawRun(row: 0, layout: layout, font: font, appearance: appearance, old: nil)

    func summary(_ rowDrawRun: RowDrawRun) -> [String] {
      rowDrawRun.drawRuns.map { drawRun in
        "\(drawRun.rowPartContent) \(drawRun.columnsRange) \(drawRun.glyphRuns?.map(\.glyphs) ?? [])"
      }
    }
    XCTAssertEqual(summary(updated), summary(fresh))
  }

  private func cells(_ text: String, highlightIDs: [Int]?) -> [Cell] {
    text.enumerated().map { index, character in
      Cell(character: character, isDoubleWidth: false, highlightID: highlightIDs?[index] ?? 0)
    }
  }

  /// The splitting rules written out plainly, to check the buffered version.
  private func referenceParts(_ row: [Cell]) -> [RowPart] {
    var parts = [RowPart]()
    for (column, cell) in row.enumerated() {
      let isMissing = !cell.hasCharacter
      let character = isMissing ? nil : cell.character
      let isWhitespace = character?.isWhitespace ?? false
      if let last = parts.last, last.highlightID == cell.highlightID {
        switch last.content {
        case let .whitespace(count) where isWhitespace:
          parts[parts.count - 1].content = .whitespace(columnsCount: count + 1)
          continue

        case let .text(text, 1, true) where isMissing:
          parts[parts.count - 1].content = .text(text + " ", cellsCount: 2, isDoubleWidth: true)
          continue

        case let .text(text, count, false) where !isMissing && !isWhitespace && !cell.isDoubleWidth:
          parts[parts.count - 1].content = .text(text + String(character!), cellsCount: count + 1, isDoubleWidth: false)
          continue

        default:
          break
        }
      }
      let content: RowPartContent =
        if isMissing || isWhitespace {
          .whitespace(columnsCount: 1)
        } else {
          .text(String(character!), cellsCount: 1, isDoubleWidth: cell.isDoubleWidth)
        }
      parts.append(.init(content: content, highlightID: cell.highlightID, originColumn: column))
    }
    return parts
  }
}
