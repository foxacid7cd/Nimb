// SPDX-License-Identifier: MIT

import Foundation
import NimbNeovim
import Testing

struct ChannelTests {
  @Test func `writing to a process that has exited throws`() async throws {
    let process = Process()
    process.executableURL = URL(filePath: "/usr/bin/true")
    let channel = ProcessChannel(process)
    try process.run()
    for await _ in channel.dataBatches { }

    #expect(throws: (any Error).self) {
      try channel.write(Data("x".utf8))
    }
  }

  @Test func `writing to a socket whose server has gone throws`() async throws {
    let path = "/tmp/nimb-\(UUID().uuidString.prefix(8))"
    let listener = socket(AF_UNIX, SOCK_STREAM, 0)
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
    let isListening = withUnsafePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(listener, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) == 0 && listen(listener, 1) == 0
      }
    }
    defer { unlink(path) }
    try #require(isListening)

    let channel = try SocketChannel(path: path)
    close(accept(listener, nil, nil))
    close(listener)
    for await _ in channel.dataBatches { }

    #expect(throws: (any Error).self) {
      try channel.write(Data("x".utf8))
    }
  }
}
