// SPDX-License-Identifier: MIT

import CoreGraphics
import NimbRendering
import Testing

struct GridScrollbarGeometryTests {
  @Test func `the ends of the document are the ends of the buffer`() throws {
    #expect(try geometry(lineCount: 100, topLine: 0).offset == 0)
    let last = try geometry(lineCount: 100, topLine: 80)
    #expect(last.offset == last.documentHeight - last.track.height)
    #expect(try geometry(lineCount: 100, topLine: 95).offset == last.offset)
  }

  @Test func `margins are left out of the track`() throws {
    let geometry = try geometry(lineCount: 100, topLine: 0, topMarginRows: 1, bottomMarginRows: 2)
    #expect(geometry.track == .init(x: 0, y: 32, width: 200, height: 272))
  }

  @Test(arguments: [100, 5_000_000])
  func `an offset leads back to its line`(lineCount: Int) throws {
    let geometry = try geometry(lineCount: lineCount, topLine: lineCount / 2)
    #expect(geometry.topLine(atOffset: geometry.offset) == lineCount / 2)
  }

  @Test func `a buffer that fits has no scrollbar`() {
    #expect(makeGeometry(lineCount: 20, topLine: 0) == nil)
  }

  private func geometry(
    lineCount: Int,
    topLine: Int,
    topMarginRows: Int = 0,
    bottomMarginRows: Int = 0,
  ) throws
  -> GridScrollbarGeometry {
    try #require(makeGeometry(
      lineCount: lineCount,
      topLine: topLine,
      topMarginRows: topMarginRows,
      bottomMarginRows: bottomMarginRows,
    ))
  }

  private func makeGeometry(
    lineCount: Int,
    topLine: Int,
    topMarginRows: Int = 0,
    bottomMarginRows: Int = 0,
  )
  -> GridScrollbarGeometry? {
    GridScrollbarGeometry(
      bounds: .init(x: 0, y: 0, width: 200, height: 320),
      gridRows: 20,
      cellHeight: 16,
      topMarginRows: topMarginRows,
      bottomMarginRows: bottomMarginRows,
      lineCount: lineCount,
      topLine: topLine,
    )
  }
}
