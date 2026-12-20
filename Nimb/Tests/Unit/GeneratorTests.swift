// SPDX-License-Identifier: MIT

import Foundation
import NimbCore
import NimbGenerator
import Testing

struct GeneratorTests {
  private struct JSONValue: Decodable {
    var value: Value

    init(from decoder: any Decoder) throws {
      let container = try decoder.singleValueContainer()
      if container.decodeNil() {
        value = .nil
      } else if let boolean = try? container.decode(Bool.self) {
        value = .boolean(boolean)
      } else if let integer = try? container.decode(Int.self) {
        value = .integer(integer)
      } else if let float = try? container.decode(Double.self) {
        value = .float(float)
      } else if let string = try? container.decode(String.self) {
        value = .string(string)
      } else if let array = try? container.decode([JSONValue].self) {
        value = .array(array.map(\.value))
      } else {
        let dictionary = try container.decode([String: JSONValue].self)
        value = .dictionary(.init(uniqueKeysWithValues: dictionary.map { (.string($0.key), $0.value.value) }))
      }
    }
  }

  private static let goldenURL = NeovimSession.repositoryURL.appending(path: "generate/Golden")

  /// TEST_RUNNER_NIMB_RECORD_GOLDEN=1 on the xcodebuild line rewrites the golden files instead.
  private static let isRecording = ProcessInfo.processInfo.environment["NIMB_RECORD_GOLDEN"] != nil

  @Test func `generated sources match the golden files`() throws {
    let data = try Data(contentsOf: Self.goldenURL.appending(path: "api-info.json"))
    let metadata = try Metadata(JSONDecoder().decode(JSONValue.self, from: data).value)
    for file in Generator.files(for: metadata) {
      let source = try file.sourceFile.formatted().description
      let url = Self.goldenURL.appending(path: "\(file.name).swift.golden")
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
      \(file.name) differs from its golden file at line \(index + 1):
      golden:    \(index < goldenLines.count ? String(goldenLines[index]) : "<end>")
      generated: \(index < generatedLines.count ? String(generatedLines[index]) : "<end>")
      """)
    }
  }

  @Test(.enabled(if: NeovimSession.isAvailable, "run 'make neovim' first"))
  func `generates bindings for the whole API`() async throws {
    let process = Process()
    process.executableURL = NeovimSession.executableURL
    process.arguments = ["--api-info"]
    let data = try await process.runForOutput()
    let metadata = try Metadata(#require(Unpacker().unpack(data).first))

    let files = Generator.files(for: metadata)
    #expect(files.map(\.name).sorted() == ["APIError", "APIFunctions", "References", "UIEvent", "UIOption"])
    let functions = try #require(files.first { $0.name == "APIFunctions" }).sourceFile.formatted().description
    for function in metadata.functions where function.deprecatedSince == nil {
      #expect(functions.contains("\"\(function.name)\""), "\(function.name) is missing")
    }
  }
}
