// SPDX-License-Identifier: MIT

import NimbCore
import NimbState
import Testing

/// SplitMix64, so a failing seed replays the same operations.
struct SeededGenerator: RandomNumberGenerator {
  private var state: UInt64

  init(seed: UInt64) {
    state = seed
  }

  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
  }
}

/// Drives a Grid with the kind of updates Neovim sends and checks that what it
/// keeps incrementally matches what it would build from scratch.
@MainActor
struct GridRandomTests {
  private struct DrawRunSummary: Equatable, CustomStringConvertible {
    var content: RowPartContent
    var highlightID: Int
    var originColumn: Int
    var isBold: Bool
    var isItalic: Bool

    var description: String {
      "\(originColumn):\(content) hl\(highlightID)\(isBold ? " bold" : "")\(isItalic ? " italic" : "")"
    }

    init(_ drawRun: DrawRun) {
      content = drawRun.rowPartContent
      highlightID = drawRun.highlightID
      originColumn = drawRun.originColumn
      isBold = drawRun.isBold
      isItalic = drawRun.isItalic
    }
  }

  @MainActor
  private struct Session {
    let font = Font()
    var appearance = Appearance()
    var generator: SeededGenerator
    var grid: Grid
    var model: [[Cell]]
    var log = [String]()

    var columnsCount: Int {
      model.first?.count ?? 0
    }

    var rowsCount: Int {
      model.count
    }

    init(seed: UInt64) {
      generator = SeededGenerator(seed: seed)
      let size = IntegerSize(columnsCount: 10, rowsCount: 5)
      grid = Grid(id: 1, size: size, font: font, appearance: appearance)
      model = Array(repeating: Array(repeating: .whitespace, count: size.columnsCount), count: size.rowsCount)
      for id in 1 ... 3 {
        appearance.highlights[id] = Highlight(id: id)
      }
    }

    mutating func int(_ range: ClosedRange<Int>) -> Int {
      Int.random(in: range, using: &generator)
    }

    mutating func chance(_ probability: Double) -> Bool {
      Double.random(in: 0 ..< 1, using: &generator) < probability
    }

    func isBoundary(row: Int, column: Int) -> Bool {
      column == 0 || column == columnsCount || model[row][column].hasCharacter
    }

    /// Text for `count` cells, as grid_line would expand it.
    mutating func cells(count: Int) -> [Cell] {
      var cells = [Cell]()
      while cells.count < count {
        let highlightID = int(0 ... 3)
        if count - cells.count >= 2, chance(0.15) {
          cells.append(Cell(character: "字", isDoubleWidth: true, highlightID: highlightID))
          cells.append(Cell(character: nil, isDoubleWidth: false, highlightID: highlightID))
        } else if chance(0.05) {
          cells.append(Cell(text: "e\u{301}", isDoubleWidth: false, highlightID: highlightID))
        } else {
          let character = Array("ab  xy")[int(0 ... 5)]
          let repeatCount = min(int(1 ... 3), count - cells.count)
          cells += Array(repeating: Cell(character: character, isDoubleWidth: false, highlightID: highlightID), count: repeatCount)
        }
      }
      return cells
    }

    mutating func write(_ updates: [Grid.LineUpdate]) {
      _ = grid.applyLineUpdates(updates, font: font, appearance: appearance)
      for update in updates {
        model[update.row].replaceSubrange(
          update.originColumn ..< update.originColumn + update.cells.count,
          with: update.cells,
        )
      }
    }

    mutating func step() {
      switch int(0 ... 9) {
      case 0 ... 3:
        var updates = [Grid.LineUpdate]()
        for _ in 0 ..< int(1 ... 3) {
          let row = int(0 ... rowsCount - 1)
          let boundaries = (0 ..< columnsCount).filter { isBoundary(row: row, column: $0) }
          let origin = boundaries[int(0 ... boundaries.count - 1)]
          updates.append(.init(originColumn: origin, cells: cells(count: columnsCount - origin), row: row))
          // A later update in the batch sees this one's cells, as in Neovim.
          write([updates.removeLast()])
        }
        log.append("lines")

      case 4 ... 5:
        scroll()

      case 6:
        let size = IntegerSize(columnsCount: int(2 ... 12), rowsCount: int(1 ... 6))
        _ = grid.apply(update: .resize(size), font: font, appearance: appearance)
        model = (0 ..< size.rowsCount).map { _ in Array(repeating: .whitespace, count: size.columnsCount) }
        write((0 ..< size.rowsCount).map { .init(originColumn: 0, cells: cells(count: size.columnsCount), row: $0) })
        log.append("resize \(size.columnsCount)x\(size.rowsCount) and redraw")

      case 7:
        _ = grid.apply(update: .clear, font: font, appearance: appearance)
        model = model.map { Array(repeating: .whitespace, count: $0.count) }
        log.append("clear")

      case 8:
        let row = int(0 ... rowsCount - 1)
        let columns = (0 ..< columnsCount).filter { isBoundary(row: row, column: $0) }
        let column = columns[int(0 ... columns.count - 1)]
        let style = CursorStyle(cellPercentage: 25, cursorShape: chance(0.5) ? .block : .vertical)
        _ = grid.apply(update: .cursor(style: style, position: .init(column: column, row: row)), font: font, appearance: appearance)
        log.append("cursor \(column),\(row)")

      default:
        let id = int(1 ... 3)
        appearance.highlights[id]!.isBold.toggle()
        if chance(0.5) {
          appearance.highlights[id]!.isItalic.toggle()
        }
        _ = grid.refreshDrawRuns(forHighlightIDs: [id], font: font, appearance: appearance)
        log.append("restyle hl\(id)")
      }
    }

    /// A grid_scroll followed by the redraw of the rows it vacated.
    mutating func scroll() {
      guard rowsCount >= 2 else {
        return
      }
      let top = int(0 ... rowsCount - 2)
      let bottom = int(top + 2 ... rowsCount)
      var left = 0
      var right = columnsCount
      if chance(0.5), columnsCount >= 3 {
        left = int(0 ... columnsCount - 2)
        right = int(left + 1 ... columnsCount)
        let isSplitFree = (top ..< bottom).allSatisfy {
          isBoundary(row: $0, column: left) && isBoundary(row: $0, column: right)
        }
        guard isSplitFree else {
          return
        }
      }
      let height = bottom - top
      let rows = int(1 ... height - 1) * (chance(0.5) ? 1 : -1)
      let rectangle = IntegerRectangle(
        origin: .init(column: left, row: top),
        size: .init(columnsCount: right - left, rowsCount: height),
      )
      _ = grid.apply(update: .scroll(rectangle: rectangle, offset: .init(columnsCount: 0, rowsCount: rows)), font: font, appearance: appearance)

      let old = model
      for row in top ..< bottom where (top ..< bottom).contains(row + rows) {
        model[row].replaceSubrange(left ..< right, with: old[row + rows][left ..< right])
      }
      let vacated = rows > 0 ? bottom - rows ..< bottom : top ..< top - rows
      write(vacated.map { .init(originColumn: left, cells: cells(count: right - left), row: $0) })
      log.append("scroll \(left)..<\(right) x \(top)..<\(bottom) by \(rows)")
    }

    func mismatch() -> String? {
      for row in 0 ..< rowsCount {
        if Array(grid.layout.cells.rowSlice(row)) != model[row] {
          return "row \(row) cells differ from Neovim's"
        }
        let fresh = RowLayout(rowCells: grid.layout.cells.rowSlice(row))
        if grid.layout.rowLayouts[row].parts != fresh.parts {
          return "row \(row) layout \(grid.layout.rowLayouts[row].parts) != \(fresh.parts)"
        }
        let kept = grid.drawRuns.rowDrawRuns[row].drawRuns.map(DrawRunSummary.init)
        let rebuilt = RowDrawRun(row: row, layout: fresh, font: font, appearance: appearance, old: nil)
          .drawRuns.map(DrawRunSummary.init)
        if kept != rebuilt {
          return "row \(row) draw runs \(kept) != \(rebuilt)"
        }
      }
      if let cursor = grid.drawRuns.cursorDrawRun {
        var rebuilt = grid
        _ = rebuilt.apply(update: .cursor(style: cursor.style, position: cursor.origin), font: font, appearance: appearance)
        guard let fresh = rebuilt.drawRuns.cursorDrawRun else {
          return "cursor at \(cursor.origin) could not be rebuilt"
        }
        if
          cursor.columnsCount != fresh.columnsCount || cursor.parentOrigin != fresh.parentOrigin
          || DrawRunSummary(cursor.parentDrawRun) != DrawRunSummary(fresh.parentDrawRun)
        {
          return "cursor at \(cursor.origin) shows \(DrawRunSummary(cursor.parentDrawRun)) x\(cursor.columnsCount), the grid \(DrawRunSummary(fresh.parentDrawRun)) x\(fresh.columnsCount)"
        }
      }
      return nil
    }
  }

  @Test(arguments: 0 ..< 100)
  func `incremental grid matches one built from scratch`(seed: UInt64) {
    var session = Session(seed: seed)
    for _ in 0 ..< 60 {
      session.step()
      if let mismatch = session.mismatch() {
        Issue.record("seed \(seed) after \(session.log.joined(separator: " → ")): \(mismatch)")
        return
      }
    }
  }
}
