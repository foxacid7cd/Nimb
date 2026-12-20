// SPDX-License-Identifier: MIT

import Foundation
import Testing

/// The nimb-gui specs in NeovimRuntime/test, each run by the Neovim from `make neovim`.
@Suite(.enabled(if: NeovimSession.isAvailable, "run 'make neovim' first"))
struct LuaSpecTests {
  static let testURL = NeovimSession.repositoryURL.appending(path: "NeovimRuntime/test")

  static var specs: [String] {
    let names = (try? FileManager.default.contentsOfDirectory(atPath: testURL.path(percentEncoded: false))) ?? []
    return names.filter { $0.hasSuffix("_spec.lua") }.sorted()
  }

  @Test(arguments: specs)
  func spec(_ name: String) async throws {
    let process = Process()
    process.executableURL = NeovimSession.executableURL
    process.arguments = [
      "--clean",
      "-l",
      Self.testURL.appending(path: "run.lua").path(percentEncoded: false),
      Self.testURL.appending(path: name).path(percentEncoded: false),
    ]
    process.environment = ProcessInfo.processInfo.environment.merging(
      ["VIMRUNTIME": NeovimSession.vimRuntimeURL.path(percentEncoded: false)],
    ) { $1 }
    process.currentDirectoryURL = NeovimSession.repositoryURL
    let output = Pipe()
    process.standardOutput = output
    process.standardError = FileHandle.nullDevice
    process.standardInput = FileHandle.nullDevice
    try process.run()
    let data = await Task.detached {
      let data = output.fileHandleForReading.readDataToEndOfFile()
      process.waitUntilExit()
      return data
    }.value

    let report = String(decoding: data, as: UTF8.self)
      .split(separator: "\n")
      .filter { !$0.hasPrefix("ok ") }
      .joined(separator: "\n")
    #expect(process.terminationStatus == 0, "\(report)")
    // Neovim also exits 0 when a spec leaves it waiting for input it never gets.
    #expect(report.hasSuffix(" 0 failed"), "\(report)")
  }
}
