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

    let channel = try await SocketChannel.connect(to: path)
    close(accept(listener, nil, nil))
    close(listener)
    for await _ in channel.dataBatches { }

    #expect(throws: (any Error).self) {
      try channel.write(Data("x".utf8))
    }
  }

  @Test(arguments: ["127.0.0.1", "localhost"])
  func `a host and port connect over TCP`(host: String) async throws {
    let (listener, port) = try tcpListener()
    defer { close(listener) }

    let channel = try await SocketChannel.connect(to: "\(host):\(port)")
    let peer = FileHandle(fileDescriptor: accept(listener, nil, nil), closeOnDealloc: true)
    try channel.write(Data("ping".utf8))
    #expect(try peer.read(upToCount: 4) == Data("ping".utf8))
    try peer.write(contentsOf: Data("pong".utf8))
    var batches = channel.dataBatches.makeAsyncIterator()
    #expect(await batches.next() == Data("pong".utf8))
  }

  @Test func `a TCP address nobody listens on, or without a port, fails`() async throws {
    let (listener, port) = try tcpListener()
    close(listener)

    for address in ["127.0.0.1:\(port)", "127.0.0.1:port"] {
      let failure = await #expect(throws: SocketChannel.ConnectionFailure.self) {
        try await SocketChannel.connect(to: address)
      }
      #expect(failure?.address == address)
    }
  }

  /// Listens on a free port of 127.0.0.1.
  private func tcpListener() throws -> (descriptor: Int32, port: UInt16) {
    let listener = socket(AF_INET, SOCK_STREAM, 0)
    var address = sockaddr_in()
    address.sin_family = sa_family_t(AF_INET)
    address.sin_addr.s_addr = inet_addr("127.0.0.1")
    var length = socklen_t(MemoryLayout<sockaddr_in>.size)
    let isListening = withUnsafeMutablePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        bind(listener, $0, length) == 0 && listen(listener, 1) == 0 && getsockname(listener, $0, &length) == 0
      }
    }
    try #require(isListening)
    return (listener, UInt16(bigEndian: address.sin_port))
  }
}
