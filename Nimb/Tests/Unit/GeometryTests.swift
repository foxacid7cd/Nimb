// SPDX-License-Identifier: MIT

import CoreGraphics
import NimbCore
import Testing

struct IntegerRectangleTests {
  @Test func `intersection of overlapping rectangles`() {
    let intersection = rectangle(0, 0, 4, 3).intersection(with: rectangle(2, 1, 4, 4))
    #expect(intersection == rectangle(2, 1, 2, 2))
    #expect(rectangle(0, 0, 4, 3).intersects(with: rectangle(2, 1, 4, 4)))
  }

  @Test func `rectangles sharing only an edge do not intersect`() {
    #expect(!rectangle(0, 0, 2, 2).intersects(with: rectangle(2, 0, 2, 2)))
    #expect(rectangle(0, 0, 2, 2).intersection(with: rectangle(5, 5, 1, 1)).size == .init())
  }

  @Test func `contains excludes the far edges`() {
    let rectangle = rectangle(1, 1, 2, 2)
    #expect(rectangle.contains(.init(column: 1, row: 1)))
    #expect(rectangle.contains(.init(column: 2, row: 2)))
    #expect(!rectangle.contains(.init(column: 3, row: 1)))
    #expect(!rectangle.contains(.init(column: 1, row: 3)))
  }

  @Test func `frame covers every cell it touches`() {
    let covered = IntegerRectangle(
      frame: CGRect(x: 5, y: 15, width: 10, height: 10),
      cellSize: CGSize(width: 10, height: 10),
    )
    #expect(covered == rectangle(0, 1, 2, 2))
  }

  @Test func `offset moves the origin only`() {
    #expect(rectangle(1, 2, 3, 4).applying(offset: .init(columnsCount: -1, rowsCount: 2)) == rectangle(0, 4, 3, 4))
  }

  private func rectangle(_ column: Int, _ row: Int, _ columns: Int, _ rows: Int) -> IntegerRectangle {
    .init(origin: .init(column: column, row: row), size: .init(columnsCount: columns, rowsCount: rows))
  }
}

struct TwoDimensionalArrayTests {
  @Test func `elements are addressed by column and row`() {
    var array = numbered(columns: 3, rows: 2)
    #expect(rows(array) == [[0, 1, 2], [10, 11, 12]])

    array[.init(column: 2, row: 1)] = 99
    #expect(array[.init(column: 2, row: 1)] == 99)
    #expect(Array(array.rowSlice(1, columns: 1 ..< 3)) == [11, 99])
  }

  @Test func `rotating rows scrolls without moving cells`() {
    var array = numbered(columns: 2, rows: 3)
    let storage = array.storage

    array.rotateRows(0 ..< 3, by: 1)

    #expect(rows(array) == [[10, 11], [20, 21], [0, 1]])
    #expect(array.storage == storage)
  }

  @Test func `equal by content however the rows sit`() {
    var rotated = numbered(columns: 2, rows: 3)
    rotated.rotateRows(0 ..< 3, by: 1)
    var direct = TwoDimensionalArray(size: .init(columnsCount: 2, rowsCount: 3), repeatingElement: 0)
    for (row, values) in [[10, 11], [20, 21], [0, 1]].enumerated() {
      direct.replaceRow(row, columns: 0 ..< 2, with: values)
    }

    #expect(rotated == direct)
    direct[.init(column: 0, row: 0)] = 7
    #expect(rotated != direct)
  }

  @Test func `copying a row follows the source row order`() {
    var source = numbered(columns: 2, rows: 2)
    source.rotateRows(0 ..< 2, by: 1)
    var destination = TwoDimensionalArray(size: .init(columnsCount: 2, rowsCount: 2), repeatingElement: 0)

    destination.copyRow(0, from: source, to: 1)

    #expect(rows(destination) == [[0, 0], [10, 11]])
  }

  private func numbered(columns: Int, rows: Int) -> TwoDimensionalArray<Int> {
    .init(size: .init(columnsCount: columns, rowsCount: rows)) { $0.row * 10 + $0.column }
  }

  private func rows(_ array: TwoDimensionalArray<Int>) -> [[Int]] {
    (0 ..< array.rowsCount).map { Array(array.rowSlice($0)) }
  }
}
