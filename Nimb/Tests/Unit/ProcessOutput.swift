// SPDX-License-Identifier: MIT

import Foundation

extension Process {
  /// Runs to the end and returns what it wrote to standard output.
  func runForOutput() async throws -> Data {
    let pipe = Pipe()
    standardOutput = pipe
    let (terminations, continuation) = AsyncStream<Void>.makeStream()
    terminationHandler = { _ in continuation.finish() }
    try run()
    let data = await Task.detached {
      pipe.fileHandleForReading.readDataToEndOfFile()
    }.value
    for await _ in terminations { }
    return data
  }
}
