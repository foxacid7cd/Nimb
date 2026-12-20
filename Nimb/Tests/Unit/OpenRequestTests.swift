// SPDX-License-Identifier: MIT

import Foundation
import NimbCore
import NimbNeovim
import Testing

struct OpenRequestTests {
  @Test func `file URL opens its path`() {
    let url = URL(filePath: "/tmp/with space/a.txt")
    #expect(OpenRequest.targets(for: url) == [.string("/tmp/with space/a.txt")])
  }

  @Test func `each path takes the line column and wait after it`() throws {
    let url = try #require(URL(string: "nimb://open?path=/a&line=3&column=5&path=/b&wait=w1"))
    #expect(OpenRequest.targets(for: url) == [
      .dictionary(["path": "/a", "line": .integer(3), "column": .integer(5)]),
      .dictionary(["path": "/b", "wait": "w1"]),
    ])
  }

  @Test func `stdin is a target of its own`() throws {
    let url = try #require(URL(string: "nimb://open?stdin=/tmp/stdin.txt&line=2"))
    #expect(OpenRequest.targets(for: url) == [
      .dictionary(["stdin": "/tmp/stdin.txt", "line": .integer(2)]),
    ])
  }

  @Test func `percent encoded path is decoded`() throws {
    let url = try #require(URL(string: "nimb://open?path=/tmp/a%20b%26c.txt"))
    #expect(OpenRequest.targets(for: url) == [.dictionary(["path": "/tmp/a b&c.txt"])])
  }

  @Test func `modifiers before any path are ignored`() throws {
    let url = try #require(URL(string: "nimb://open?line=3&wait=w&path=/a"))
    #expect(OpenRequest.targets(for: url) == [.dictionary(["path": "/a"])])
  }

  @Test(arguments: ["x", "", "3.5"])
  func `non integer line is ignored`(line: String) throws {
    let url = try #require(URL(string: "nimb://open?path=/a&line=\(line)"))
    #expect(OpenRequest.targets(for: url) == [.dictionary(["path": "/a"])])
  }

  @Test func `unknown items are ignored`() throws {
    let url = try #require(URL(string: "nimb://open?path=/a&mode=split"))
    #expect(OpenRequest.targets(for: url) == [.dictionary(["path": "/a"])])
  }

  @Test(arguments: ["nimb://close?path=/a", "https://open?path=/a", "nimb://open"])
  func `other URLs open nothing`(string: String) throws {
    let url = try #require(URL(string: string))
    #expect(OpenRequest.targets(for: url).isEmpty)
  }
}
