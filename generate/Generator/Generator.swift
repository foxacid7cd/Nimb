// SPDX-License-Identifier: MIT

import Foundation
import NimbCore
import SwiftSyntax
import SwiftSyntaxBuilder

private let generatableFileTypes: [any GeneratableFile.Type] = [
  APIFunctionsFile.self,
  UIEventFile.self,
  ReferencesFile.self,
  UIOptionFile.self,
  APIErrorFile.self,
]

public actor Generator {
  private let metadataTask: Task<Metadata, Error>

  public init<S: AsyncSequence & Sendable>(
    _ dataBatches: S,
  ) where S.Element == Data {
    metadataTask = Task<Metadata, Error> {
      var accumulator = [Value]()

      do {
        let unpacker = Unpacker()
        for try await data in dataBatches {
          let values = try unpacker.unpack(data)

          accumulator += values
        }
        guard let value = accumulator.first else {
          throw GeneratorError.invalidData(details: "No MessagePack value.")
        }
        return try Metadata(value)

      } catch {
        throw GeneratorError.invalidData(details: "\(error)")
      }
    }
  }

  public func writeFiles(to directoryURL: URL) async throws {
    try? FileManager.default.createDirectory(
      at: directoryURL,
      withIntermediateDirectories: true,
    )

    let metadata = try await metadataTask.value

    for file in Self.files(for: metadata) {
      let fileURL = directoryURL.appending(
        path: "\(file.name).swift",
        directoryHint: .notDirectory,
      )

      do {
        try file.sourceFile.formatted().description
          .write(to: fileURL, atomically: true, encoding: .utf8)
      } catch { throw GeneratorError.invalidData(details: "\(error)") }
    }
  }
}

public extension Generator {
  static func files(for metadata: Metadata) -> [any GeneratableFile] {
    generatableFileTypes.map { $0.init(metadata: metadata) }
  }
}

public enum GeneratorError: Error { case invalidData(details: String) }
