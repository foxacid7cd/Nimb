// SPDX-License-Identifier: MIT

import Foundation
import NimbCore
import Testing

@Suite(.enabled(if: NeovimSession.isAvailable, "run 'make neovim' first"))
struct GeneratorTests {
  private static let generatorURL = NeovimSession.repositoryURL.appending(path: "generate/generate.lua")
  private static let goldenURL = NeovimSession.repositoryURL.appending(path: "generate/Golden")
  private static let fileNames = ["APIError", "APIFunctions", "References", "UIEvent", "UIOption"]

  /// TEST_RUNNER_NIMB_RECORD_GOLDEN=1 on the xcodebuild line rewrites the golden files instead.
  private static let isRecording = ProcessInfo.processInfo.environment["NIMB_RECORD_GOLDEN"] != nil

  /// The files generate.lua writes, by name, for the API of api-info.json or else of nvim itself.
  private func generate(apiInfo: URL? = nil) async throws -> [String: String] {
    let output = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: output) }
    let process = Process()
    process.executableURL = NeovimSession.executableURL
    process.arguments = ["--clean", "-l"] + [Self.generatorURL, output, apiInfo].compactMap(\.self)
      .map { $0.path(percentEncoded: false) }
    process.environment = ["VIMRUNTIME": NeovimSession.vimRuntimeURL.path(percentEncoded: false)]
    let errors = Pipe()
    process.standardError = errors
    _ = try await process.runForOutput()
    let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
    try #require(process.terminationStatus == 0, "generate.lua failed: \(message)")
    var files = [String: String]()
    for name in Self.fileNames {
      files[name] = try String(contentsOf: output.appending(path: "\(name).swift"), encoding: .utf8)
    }
    return files
  }

  @Test func `generated sources match the golden files`() async throws {
    let files = try await generate(apiInfo: Self.goldenURL.appending(path: "api-info.json"))
    for (name, source) in files.sorted(by: { $0.key < $1.key }) {
      let url = Self.goldenURL.appending(path: "\(name).swift.golden")
      if Self.isRecording {
        try source.write(to: url, atomically: true, encoding: .utf8)
        continue
      }
      let golden = try String(contentsOf: url, encoding: .utf8)
      guard source != golden else {
        continue
      }
      let generatedLines = source.split(separator: "\n", omittingEmptySubsequences: false)
      let goldenLines = golden.split(separator: "\n", omittingEmptySubsequences: false)
      let index = zip(generatedLines, goldenLines).enumerated().first { $0.element.0 != $0.element.1 }?.offset
        ?? min(generatedLines.count, goldenLines.count)
      Issue.record("""
      \(name) differs from its golden file at line \(index + 1):
      golden:    \(index < goldenLines.count ? String(goldenLines[index]) : "<end>")
      generated: \(index < generatedLines.count ? String(generatedLines[index]) : "<end>")
      """)
    }
  }

  @Test func `generates bindings for the whole API except what is deprecated`() async throws {
    let process = Process()
    process.executableURL = NeovimSession.executableURL
    process.arguments = ["--api-info"]
    let info = try #require(Unpacker().unpack(await process.runForOutput()).first?.dictionary)
    let functions = try #require(info["functions"]?.array)

    let source = try #require(await generate()["APIFunctions"])
    for function in functions.compactMap(\.dictionary) {
      let name = try #require(function["name"]?.string)
      let isDeprecated = function["deprecated_since"] != nil
      #expect(source.contains("\"\(name)\"") != isDeprecated, "\(name) is \(isDeprecated ? "deprecated" : "missing")")
    }
  }
}
