// SPDX-License-Identifier: MIT

import Foundation
import NimbCore
import NimbState
import Testing

@MainActor
struct GridTextTests {
  private var harness = ReducerHarness()

  private var layout: GridLayout {
    get throws { try #require(harness.state.grids[1]).layout }
  }

  init() throws {
    try harness.redraw(
      Redraw.call("grid_resize", [1, 14, 2]),
      Redraw.line(row: 0, "so don't, a/b", highlightID: 1),
      Redraw.flush,
    )
  }

  @Test func `a word keeps its apostrophe and ends at punctuation`() throws {
    let layout = try layout
    for column in 3 ..< 8 {
      let word = GridWord.find(in: layout, at: .init(column: column, row: 0))
      #expect(word?.columns == 3 ..< 8)
      #expect(word?.text == "don't")
      #expect(word?.highlightID == 1)
    }
    #expect(GridWord.find(in: layout, at: .init(column: 0, row: 0))?.columns == 0 ..< 2)
  }

  @Test(arguments: [(2, 0), (8, 0), (14, 0), (-1, 0), (0, 1), (0, 2), (0, -1)])
  func `there is no word in a space, punctuation or past the grid`(column: Int, row: Int) throws {
    #expect(try GridWord.find(in: layout, at: .init(column: column, row: row)) == nil)
  }

  @Test func `a link Neovim marks comes before one in the text`() throws {
    let cell = IntegerPoint(column: 10, row: 0)
    #expect(try GridLink.find(in: layout, at: cell, appearance: .init())?.target == .path("a/b", line: nil, column: nil))

    var appearance = Appearance()
    appearance.highlights[1] = .init(id: 1, url: "https://example.com")
    let marked = try GridLink.find(in: layout, at: cell, appearance: appearance)
    #expect(try marked?.target == .url(#require(URL(string: "https://example.com"))))
    #expect(try GridLink.find(in: layout, at: .init(column: 10, row: 2), appearance: appearance) == nil)
  }

  @Test func `columns and UTF-16 offsets match past a wide character`() {
    let text = GridRowText([
      Cell(character: "a", isDoubleWidth: false, highlightID: 0),
      Cell(character: "😀", isDoubleWidth: true, highlightID: 0),
      Cell(character: nil, isDoubleWidth: false, highlightID: 0),
      Cell(character: "b", isDoubleWidth: false, highlightID: 0),
    ])
    #expect(text.string == "a😀b")
    #expect((0 ..< 5).map(text.offset(ofColumn:)) == [0, 1, 3, 3, nil])
    #expect(text.columns(of: .init(location: 0, length: 1)) == 0 ..< 1)
    #expect(text.columns(of: .init(location: 3, length: 1)) == 3 ..< 4)
    #expect(text.columns(of: .init(location: 0, length: 0)) == 0 ..< 1)
  }
}
