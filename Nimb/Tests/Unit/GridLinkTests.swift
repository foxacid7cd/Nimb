// SPDX-License-Identifier: MIT

import Foundation
import NimbState
import Testing

struct GridLinkTests {
  @Test func `a URL leaves out the brackets and punctuation around it`() throws {
    let row = "see (https://example.com/a?b=1)."
    let link = try #require(find("example", in: row))
    #expect(try link.target == .url(#require(URL(string: "https://example.com/a?b=1"))))
    #expect(link.columns == 5 ..< 30)
  }

  @Test func `there is no link in a space, a bracket, closing punctuation or past the row`() {
    let row = Array("(a/b).").map(Character?.some)
    #expect(GridLink.find(in: row, at: 0) == nil)
    #expect(GridLink.find(in: row, at: 5) == nil)
    #expect(GridLink.find(in: row, at: 6) == nil)
    #expect(find("ends", in: "a/b ends") == nil)
  }

  @Test func `a wide character is a part of the path`() throws {
    let row: [Character?] = ["d", "/", "字", nil, "典", nil, ".", "m", "d", " ", "x"]
    for column in 0 ..< 9 {
      let link = try #require(GridLink.find(in: row, at: column))
      #expect(link.target == .path("d/字典.md", line: nil, column: nil))
      #expect(link.columns == 0 ..< 9)
    }
  }

  @Test(arguments: [
    ("src/main.c", "src/main.c", nil, nil),
    ("src/main.c:12", "src/main.c", 12, nil),
    ("main.c:12:5", "main.c", 12, 5),
    ("~/notes", "~/notes", nil, nil),
    ("file:///tmp/a%20b", "/tmp/a b", nil, nil),
  ] as [(String, String, Int?, Int?)])
  func `a path may name a line and column`(token: String, path: String, line: Int?, column: Int?) {
    #expect(find(token, in: token)?.target == .path(path, line: line, column: column))
  }

  @Test(arguments: ["word", "std:12", ".", "ssh://host/path", "javascript://x"])
  func `neither a plain word nor a scheme that reaches other apps is a link`(token: String) {
    #expect(find(token, in: token) == nil)
  }

  private func find(_ word: String, in row: String) -> GridLink? {
    guard let range = row.range(of: word) else {
      return nil
    }
    let column = row.distance(from: row.startIndex, to: range.lowerBound)
    return GridLink.find(in: Array(row).map(Character?.some), at: column)
  }
}
