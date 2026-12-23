// SPDX-License-Identifier: MIT

import Foundation
import NimbCore
import NimbNeovim
import Testing

/// Runs the nimb command with an `open` that keeps the URL, and reads its request the way the app does.
@Suite(.timeLimit(.minutes(1)))
final class NimbCommandTests: Sendable {
  /// Without symlinks, as the shell sees its working directory.
  private let directory: URL

  private var openedURL: URL {
    directory.appending(path: "opened")
  }

  init() throws {
    let created = FileManager.default.temporaryDirectory.appending(path: "NimbTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: created, withIntermediateDirectories: true)
    directory = try URL(filePath: #require(created.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath))
    let open = directory.appending(path: "open")
    try "#!/bin/sh\nprintf '%s' \"$3\" > \"$OPENED.part\"; mv \"$OPENED.part\" \"$OPENED\"\n"
      .write(to: open, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: open.path(percentEncoded: false))
  }

  deinit {
    try? FileManager.default.removeItem(at: directory)
  }

  @Test func `paths arrive whole, whatever is in them`() async throws {
    let names = ["a b.txt", "100%.txt", "a&b=c?d#e+f.txt", "дé字😀.txt", "'\"$(x).txt"]
    #expect(try await run(names) == 0)
    #expect(try request().targets == names.map { ["path": .string(path($0))] })
  }

  @Test func `a line and column follow a path that is not a file by that name`() async throws {
    try Data().write(to: directory.appending(path: "odd:3"))
    #expect(try await run(["new.txt:3:7", "new.txt:12", "odd:3", "--", "-w"]) == 0)
    #expect(try request().targets == [
      ["path": .string(path("new.txt")), "line": 3, "column": 7],
      ["path": .string(path("new.txt")), "line": 12],
      ["path": .string(path("odd:3"))],
      ["path": .string(path("-w"))],
    ])
  }

  @Test func `options ask for a window of their own`() async throws {
    #expect(try await run(["--clean", "-u", "my.lua", "-u", "NORC", "a.txt"]) == 0)
    let request = try request()
    #expect(request.opensNewWindow)
    #expect(request.arguments == ["--clean", "-u", path("my.lua"), "-u", "NORC"])
    #expect(request.targets == [["path": .string(path("a.txt"))]])
    #expect(request.workingDirectory == directory.path)
  }

  @Test func `a diff and commands go to the window there is`() async throws {
    #expect(try await run(["-d", "a.txt", "b.txt", "+42", "+", "+set list"]) == 0)
    let request = try request()
    #expect(request.isDiff)
    #expect(!request.opensNewWindow)
    #expect(request.commands == ["42", "", "set list"])
    #expect(request.targets.count == 2)
  }

  @Test func `nothing to open still hands the environment over`() async throws {
    #expect(try await run([], environment: ["NIMB_TEST": "1"]) == 0)
    let request = try request()
    #expect(request.targets.isEmpty)
    #expect(!request.opensNewWindow)
    #expect(request.environment?["NIMB_TEST"] == "1")
  }

  @Test func `the environment arrives whole and is read once`() async throws {
    #expect(try await run(["-n"], environment: ["LINES_OF": "a=1\nb\n", "EMPTY": ""]) == 0)
    let request = try request()
    #expect(request.opensNewWindow)
    #expect(request.environment?["LINES_OF"] == "a=1\nb\n")
    #expect(request.environment?["EMPTY"] == "")
    #expect(try requests().isEmpty)
  }

  @Test func `stdin is handed over in a file`() async throws {
    #expect(try await run(["-"], input: "piped\ntext") == 0)
    let file = try #require(request().targets.first?.dictionary?["stdin"]?.string)
    defer { try? FileManager.default.removeItem(atPath: file) }
    #expect(try String(contentsOfFile: file, encoding: .utf8) == "piped\ntext")
  }

  @Test func `waiting ends once the file is closed`() async throws {
    async let status = run(["-w", "a.txt"])
    let marker = try await marker()
    #expect(FileManager.default.fileExists(atPath: marker))
    try FileManager.default.removeItem(atPath: marker)
    #expect(try await status == 0)
  }

  @Test func `waiting fails when Neovim dies`() async throws {
    let neovim = Process()
    neovim.executableURL = URL(filePath: "/usr/bin/true")
    _ = try await neovim.runForOutput()

    async let status = run(["--wait", "a.txt"])
    let marker = try await marker()
    try "\(neovim.processIdentifier)\n".write(toFile: marker, atomically: true, encoding: .utf8)
    #expect(try await status == 1)
    #expect(!FileManager.default.fileExists(atPath: marker))
  }

  @Test func `an unknown option opens nothing`() async throws {
    #expect(try await run(["--bogus", "a.txt"]) == 2)
    #expect(try await run(["-u"]) == 2)
    #expect(try await run(["--help"]) == 0)
    #expect(!FileManager.default.fileExists(atPath: openedURL.path(percentEncoded: false)))
  }

  private func path(_ name: String) -> String {
    directory.appending(path: name).path(percentEncoded: false)
  }

  private func request() throws -> OpenRequest {
    try #require(requests().first)
  }

  private func requests() throws -> [OpenRequest] {
    let string = try String(contentsOf: openedURL, encoding: .utf8)
    let url = try #require(URL(string: string))
    return OpenRequest.requests(for: [url])
  }

  private func marker() async throws -> String {
    while !FileManager.default.fileExists(atPath: openedURL.path(percentEncoded: false)) {
      try await Task.sleep(for: .milliseconds(10))
    }
    return try #require(request().targets.first?.dictionary?["wait"]?.string)
  }

  private func run(_ arguments: [String], input: String = "", environment: [String: String] = [:]) async throws -> Int32 {
    let process = Process()
    process.executableURL = NeovimSession.repositoryURL.appending(path: "Nimb/bin/nimb")
    process.arguments = arguments
    process.currentDirectoryURL = directory
    process.environment = [
      "PATH": "\(directory.path(percentEncoded: false)):/usr/bin:/bin",
      "OPENED": openedURL.path(percentEncoded: false),
      "LANG": "en_US.UTF-8",
    ].merging(environment) { $1 }
    process.standardError = FileHandle.nullDevice
    let pipe = Pipe()
    process.standardInput = pipe
    try pipe.fileHandleForWriting.write(contentsOf: Data(input.utf8))
    try pipe.fileHandleForWriting.close()
    _ = try await process.runForOutput()
    return process.terminationStatus
  }
}
