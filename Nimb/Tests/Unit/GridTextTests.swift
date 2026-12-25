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

  @Test mutating func `words of wide characters are told apart without spaces, by either half`() throws {
    let cells = "我喜欢字典".flatMap { [[.string(String($0))], [""]] as [Value] }
    try harness.redraw(Redraw.call("grid_line", [1, 1, 0, .array(cells), false]), Redraw.flush)
    let layout = try layout
    for column in 2 ..< 10 {
      let word = GridWord.find(in: layout, at: .init(column: column, row: 1))
      #expect(word?.text == (column < 6 ? "喜欢" : "字典"))
      #expect(word?.columns == (column < 6 ? 2 ..< 6 : 6 ..< 10))
    }
  }

  @Test mutating func `quotes around a word are not a part of it`() throws {
    try harness.redraw(Redraw.line(row: 1, "'so'"), Redraw.flush)
    #expect(try GridWord.find(in: layout, at: .init(column: 1, row: 1))?.columns == 1 ..< 3)
    #expect(try GridWord.find(in: layout, at: .init(column: 0, row: 1)) == nil)
  }

  @Test func `both halves of a wide character share its UTF-16 offset`() {
    let wide = [
      Cell(character: "😀", isDoubleWidth: true, highlightID: 0),
      Cell(character: nil, isDoubleWidth: false, highlightID: 0),
    ]
    let text = GridRowText([Cell(character: "a", isDoubleWidth: false, highlightID: 0)] + wide + wide)
    #expect(text.string == "a😀😀")
    #expect((0 ..< 6).map(text.offset(ofColumn:)) == [0, 1, 1, 3, 3, nil])
    #expect(text.columns(of: .init(location: 0, length: 1)) == 0 ..< 1)
    #expect(text.columns(of: .init(location: 1, length: 2)) == 1 ..< 3)
    #expect(text.columns(of: .init(location: 3, length: 2)) == 3 ..< 5)
    #expect(text.columns(of: .init(location: 0, length: 0)) == 0 ..< 1)
  }
}
