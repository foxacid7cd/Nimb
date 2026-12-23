// SPDX-License-Identifier: MIT

import Foundation
import NimbCore
import NimbNeovim
import Testing

struct OpenRequestTests {
  @Test func `files opened together make one request`() {
    let urls = [URL(filePath: "/tmp/with space/a.txt"), URL(filePath: "/b.txt")]
    #expect(targets(urls) == [[.string("/tmp/with space/a.txt"), .string("/b.txt")]])
  }

  @Test func `each path takes the line and column after it`() throws {
    let url = try #require(URL(string: "nimb://open?path=/a&line=3&column=5&path=/b&line=2"))
    #expect(targets([url]) == [[
      .dictionary(["path": "/a", "line": .integer(3), "column": .integer(5)]),
      .dictionary(["path": "/b", "line": .integer(2)]),
    ]])
  }

  @Test func `percent encoded path is decoded`() throws {
    let url = try #require(URL(string: "nimb://open?path=/tmp/a%20b%26c.txt"))
    #expect(targets([url]) == [[.dictionary(["path": "/tmp/a b&c.txt"])]])
  }

  @Test func `modifiers before any path are ignored`() throws {
    let url = try #require(URL(string: "nimb://open?line=3&path=/a"))
    #expect(targets([url]) == [[.dictionary(["path": "/a"])]])
  }

  @Test(arguments: ["x", "", "3.5"])
  func `non integer line is ignored`(line: String) throws {
    let url = try #require(URL(string: "nimb://open?path=/a&line=\(line)"))
    #expect(targets([url]) == [[.dictionary(["path": "/a"])]])
  }

  @Test func `a URL can do no more than open paths`() throws {
    let url = try #require(URL(
      string: "nimb://open?path=/a&wait=/b&stdin=/c&command=quit&diff=&new-window=&argument=--clean&environment=A=B&directory=/",
    ))
    var expected = OpenRequest()
    expected.targets = [.dictionary(["path": "/a"])]
    #expect(OpenRequest.requests(for: [url]) == [expected])
  }

  @Test func `a request file is read only from the user's temporary directory`() throws {
    let directory = FileManager.default.homeDirectoryForCurrentUser
      .appending(path: "Library/Caches/NimbTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let file = directory.appending(path: "nimb-request.planted")
    try Data("command=quit\0".utf8).write(to: file)

    let path = file.path(percentEncoded: false)
    let temporaryDirectory = FileManager.default.temporaryDirectory.path(percentEncoded: false)
    for path in [path, temporaryDirectory + "nimb-request.x/../../../../../.." + path] {
      var components = try #require(URLComponents(string: "nimb://open"))
      components.queryItems = [.init(name: "request", value: path)]
      let url = try #require(components.url)
      #expect(OpenRequest.requests(for: [url]).isEmpty)
    }
    #expect(FileManager.default.fileExists(atPath: path))
  }

  @Test(arguments: ["nimb://close?path=/a", "https://open?path=/a", "nimb://open", "nimb://open?mode=split"])
  func `other URLs open nothing`(string: String) throws {
    let url = try #require(URL(string: string))
    #expect(OpenRequest.requests(for: [url]).isEmpty)
  }

  private func targets(_ urls: [URL]) -> [[Value]] {
    OpenRequest.requests(for: urls).map(\.targets)
  }
}
