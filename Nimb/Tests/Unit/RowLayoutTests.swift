// SPDX-License-Identifier: MIT

import AppKit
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

  @MainActor
  func testTurningLigaturesOffDrawsSeparateGlyphs() throws {
    let font = try Font(XCTUnwrap(NSFont(name: "Baskerville", size: 16)))
    XCTAssertTrue(font.isLigaturesEnabled)
    let text = "fi ffl office"
    let appearance = Appearance()
    func glyphCount(_ font: Font) -> Int {
      let row = RowDrawRun(
        row: 0,
        layout: RowLayout(rowCells: cells(text, highlightIDs: nil)[...]),
        font: font,
        appearance: appearance,
        old: nil,
      )
      return row.drawRuns.reduce(0) { count, drawRun in
        count + (drawRun.glyphRuns?.reduce(0) { $0 + $1.glyphs.count } ?? 0)
      }
    }

    let withLigatures = glyphCount(font)
    let withoutLigatures = glyphCount(font.withLigaturesEnabled(false))
    XCTAssertLessThan(withLigatures, withoutLigatures)
    XCTAssertEqual(withoutLigatures, text.filter { !$0.isWhitespace }.count)
    XCTAssertEqual(glyphCount(font.withLigaturesEnabled(false)), withoutLigatures)
    XCTAssertEqual(glyphCount(font.withLigaturesEnabled(true)), withLigatures)
  }

  @MainActor
  func testLigatureCrossesHighlightBoundary() throws {
    let font = try Font(XCTUnwrap(NSFont(name: "Baskerville", size: 16)))
    let layout = RowLayout(rowCells: cells("fi", highlightIDs: [0, 1])[...])
    func glyphCounts(_ font: Font) -> [Int] {
      let row = RowDrawRun(row: 0, layout: layout, font: font, appearance: Appearance(), old: nil)
      return row.drawRuns.map { drawRun in
        drawRun.glyphRuns?.reduce(0) { $0 + $1.glyphs.count } ?? 0
      }
    }
    XCTAssertEqual(glyphCounts(font), [1, 0])
    XCTAssertEqual(glyphCounts(font.withLigaturesEnabled(false)), [1, 1])
  }

  @MainActor
  func testReuseDoesNotKeepAGlyphShapedWithARemovedNeighbour() throws {
    let font = try Font(XCTUnwrap(NSFont(name: "Baskerville", size: 16)))
    let appearance = Appearance()
    let joined = RowDrawRun(
      row: 0,
      layout: RowLayout(rowCells: cells("fi", highlightIDs: [0, 1])[...]),
      font: font,
      appearance: appearance,
      old: nil,
    )
    let layout = RowLayout(rowCells: cells("f", highlightIDs: [0])[...])
    let reused = RowDrawRun(row: 0, layout: layout, font: font, appearance: appearance, old: joined)
    let fresh = RowDrawRun(row: 0, layout: layout, font: font, appearance: appearance, old: nil)
    func glyphs(_ row: RowDrawRun) -> [CGGlyph] {
      row.drawRuns.flatMap { $0.glyphRuns?.flatMap(\.glyphs) ?? [] }
    }
    XCTAssertEqual(glyphs(reused), glyphs(fresh))
  }

  @MainActor
  func testSharedShapingIsKeptApartBySplitWeightAndLineSpace() {
    let font = Font()
    var appearance = Appearance()
    appearance.highlights[1] = Highlight(id: 1)
    appearance.highlights[2] = Highlight(id: 2, isBold: true)
    appearance.highlights[3] = Highlight(id: 3, isBold: true)
    func row(_ highlightIDs: [Int], _ font: Font) -> RowDrawRun {
      let layout = RowLayout(rowCells: cells("shared", highlightIDs: highlightIDs)[...])
      return RowDrawRun(row: 0, layout: layout, font: font, appearance: appearance, old: nil)
    }
    func glyphCounts(_ row: RowDrawRun) -> [Int] {
      row.drawRuns.map { $0.glyphRuns?.reduce(0) { $0 + $1.glyphs.count } ?? 0 }
    }

    for _ in 0 ..< 2 {
      let regular = row([0, 0, 1, 1, 1, 1], font)
      let bold = row([2, 2, 3, 3, 3, 3], font)
      let spaced = row([0, 0, 1, 1, 1, 1], font.withLineSpace(10))
      XCTAssertEqual(glyphCounts(regular), [2, 4])
      XCTAssertEqual(glyphCounts(row([0, 0, 0, 1, 1, 1], font)), [3, 3])
      XCTAssertEqual(regular.drawRuns[0].glyphRuns?.first?.appKitFont, font.appKit())
      XCTAssertEqual(bold.drawRuns[0].glyphRuns?.first?.appKitFont, font.appKit(isBold: true))
      XCTAssertNotEqual(
        regular.drawRuns[0].glyphRuns?.first?.positions.first?.y,
        spaced.drawRuns[0].glyphRuns?.first?.positions.first?.y,
      )
    }
  }

  @MainActor
  func testCrossBoundaryShapingKeepsGlyphsInPlaceWithinTheirPart() throws {
    let font = try Font(XCTUnwrap(NSFont(name: "Baskerville", size: 16)))
    let text = "log(day)"
    func positions(_ highlightIDs: [Int]) -> [CGPoint] {
      let layout = RowLayout(rowCells: cells(text, highlightIDs: highlightIDs)[...])
      let row = RowDrawRun(row: 0, layout: layout, font: font, appearance: Appearance(), old: nil)
      return row.drawRuns.flatMap { drawRun in
        (drawRun.glyphRuns ?? []).flatMap { glyphRun in
          glyphRun.positions.map {
            CGPoint(x: $0.x + CGFloat(drawRun.originColumn) * font.cellWidth, y: $0.y)
          }
        }
      }
    }
    XCTAssertEqual(
      positions(Array(repeating: 0, count: text.count)),
      positions([0, 0, 0, 1, 1, 1, 1, 1]),
    )
  }

  @MainActor
  func testGlyphsKeepToTheirCells() throws {
    let font = try Font(XCTUnwrap(NSFont(name: "Menlo-Regular", size: 13)))
    XCTAssertNotEqual(font.letterSpacing, 0)
    for text in [String(repeating: "m", count: 60), "ünïcödé" + String(repeating: "m", count: 40)] {
      let layout = RowLayout(rowCells: cells(text, highlightIDs: nil)[...])
      let row = RowDrawRun(row: 0, layout: layout, font: font, appearance: Appearance(), old: nil)
      let positions = row.drawRuns.flatMap { $0.glyphRuns ?? [] }.flatMap(\.positions).map(\.x)
      XCTAssertEqual(positions.count, text.count)
      for (column, x) in positions.enumerated() {
        XCTAssertEqual(x - positions[0], Double(column) * font.cellWidth, accuracy: 0.01, "column \(column) of \(text)")
      }
    }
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
