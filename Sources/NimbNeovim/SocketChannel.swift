// SPDX-License-Identifier: MIT

import Foundation
import NimbCore

/// The transport `:restart` and `:connect` hand over.
public struct SocketChannel: Channel {
  public struct ConnectionFailure: Error, Sendable {
    public var address: String
    public var reason: String

    fileprivate init(address: String, reason: String) {
      self.address = address
      self.reason = reason
    }

    fileprivate init(address: String, errnoValue: Int32) {
      self.init(address: address, reason: String(cString: strerror(errnoValue)))
    }
  }

  private static let tcpTimeoutSeconds: Int32 = 5

  /// Installed once, for the same reason ProcessChannel installs it once:
  /// reading it again would detach the previously vended stream.
  public let dataBatches: AsyncStream<Data>

  private let handle: FileHandle

  private init(handle: FileHandle) {
    self.handle = handle
    dataBatches = handle.dataBatches
  }

  /// Takes `host:port` or the path of a socket, told apart as Neovim does.
  /// Concurrent, since a slow host would block the caller's actor.
  @concurrent
  public static func connect(to address: String) async throws -> Self {
    if let colon = address.lastIndex(of: ":"), colon != address.startIndex {
      let host = String(address[..<colon])
      let port = String(address[address.index(after: colon)...])
      return try .init(handle: tcpHandle(host: host, port: port, address: address))
    }
    return try .init(handle: unixHandle(path: address))
  }

  private static func unixHandle(path: String) throws -> FileHandle {
    let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
    guard descriptor >= 0 else {
      throw ConnectionFailure(address: path, errnoValue: errno)
    }
    let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
    // Before connecting: a socket whose server has already gone takes no options.
    handle.throwOnBrokenPipe()

    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let capacity = MemoryLayout.size(ofValue: address.sun_path)
    guard path.utf8.count < capacity else {
      throw ConnectionFailure(address: path, errnoValue: ENAMETOOLONG)
    }
    _ = withUnsafeMutablePointer(to: &address.sun_path) { destination in
      path.withCString { source in
        strncpy(
          UnsafeMutableRawPointer(destination).assumingMemoryBound(to: CChar.self),
          source,
          capacity - 1,
        )
      }
    }

    let result = withUnsafePointer(to: &address) { pointer in
      pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
        Darwin.connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
      }
    }
    guard result == 0 else {
      throw ConnectionFailure(address: path, errnoValue: errno)
    }
    return handle
  }

  private static func tcpHandle(host: String, port: String, address: String) throws -> FileHandle {
    var hints = addrinfo()
    hints.ai_family = AF_UNSPEC
    hints.ai_socktype = SOCK_STREAM
    hints.ai_flags = AI_NUMERICSERV
    var candidates: UnsafeMutablePointer<addrinfo>?
    let status = getaddrinfo(host, port, &hints, &candidates)
    guard status == 0, let candidates else {
      throw ConnectionFailure(address: address, reason: String(cString: gai_strerror(status)))
    }
    defer { freeaddrinfo(candidates) }

    var errnoValue = EHOSTUNREACH
    for candidate in sequence(first: candidates, next: \.pointee.ai_next) {
      let info = candidate.pointee
      let descriptor = socket(info.ai_family, info.ai_socktype, info.ai_protocol)
      guard descriptor >= 0 else {
        errnoValue = errno
        continue
      }
      let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
      handle.throwOnBrokenPipe()
      for (option, var value) in [(TCP_NODELAY, 1), (TCP_CONNECTIONTIMEOUT, tcpTimeoutSeconds)] {
        setsockopt(descriptor, IPPROTO_TCP, option, &value, socklen_t(MemoryLayout<Int32>.size))
      }
      if Darwin.connect(descriptor, info.ai_addr, info.ai_addrlen) == 0 {
        return handle
      }
      errnoValue = errno
    }
    throw ConnectionFailure(address: address, errnoValue: errnoValue)
  }

  public func write(_ data: Data) throws {
    try handle.write(contentsOf: data)
  }
}
