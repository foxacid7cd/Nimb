// SPDX-License-Identifier: MIT

import Foundation

public extension FileHandle {
  /// Makes a write nobody is left to read throw, where SIGPIPE would end the app.
  func throwOnBrokenPipe() {
    _ = fcntl(fileDescriptor, F_SETNOSIGPIPE, 1)
  }

  /// Reads through a dispatch source into one reused buffer, rather than
  /// readabilityHandler and availableData, which stat the descriptor and go
  /// through NSFileHandle's machinery on every read.
  var dataBatches: AsyncStream<Data> {
    let descriptor = fileDescriptor
    var status = stat()
    // kqueue reports nothing at the end of a regular file, so the source would
    // never see EOF there; files are read through in a loop instead.
    let isRegularFile = fstat(descriptor, &status) == 0 && status.st_mode & S_IFMT == S_IFREG
    return .init { continuation in
      let queue = DispatchQueue(label: "foxacid7cd.Nimb.channel-read", qos: .userInitiated)
      if isRegularFile {
        queue.async {
          let data = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false).readDataToEndOfFile()
          if !data.isEmpty {
            continuation.yield(data)
          }
          continuation.finish()
        }
        return
      }
      let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
      let bufferSize = 1 << 18
      nonisolated(unsafe) let buffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: 16)

      source.setEventHandler {
        let count = Darwin.read(descriptor, buffer, bufferSize)
        if count > 0 {
          continuation.yield(Data(bytes: buffer, count: count))
        } else if count == 0 || (errno != EAGAIN && errno != EINTR) {
          continuation.finish()
          source.cancel()
        }
      }
      source.setCancelHandler {
        buffer.deallocate()
      }
      continuation.onTermination = { _ in
        source.cancel()
      }
      source.resume()
    }
  }
}
