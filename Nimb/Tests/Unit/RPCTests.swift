// SPDX-License-Identifier: MIT

import Foundation
import NimbCore
import Synchronization
import Testing

/// A Channel whose incoming bytes the test feeds and whose writes it reads back.
final class FakeChannel: Channel {
  struct WriteFailed: Error { }

  let dataBatches: AsyncStream<Data>
  let writes: AsyncStream<Data>

  private let incoming: AsyncStream<Data>.Continuation
  private let outgoing: AsyncStream<Data>.Continuation
  private let failsWrites = Atomic(false)

  init() {
    (dataBatches, incoming) = AsyncStream.makeStream()
    (writes, outgoing) = AsyncStream.makeStream()
  }

  func write(_ data: Data) throws {
    guard !failsWrites.load(ordering: .relaxed) else {
      throw WriteFailed()
    }
    outgoing.yield(data)
  }

  func failWrites() {
    failsWrites.store(true, ordering: .relaxed)
  }

  func receive(_ values: Value...) {
    receive(raw: values.reduce(into: Data()) { $0.append(Packer().pack($1)) })
  }

  func receive(raw data: Data) {
    incoming.yield(data)
  }

  func close() {
    incoming.finish()
  }
}

/// Reads back what RPC wrote, one message at a time.
struct WrittenMessages {
  struct Ended: Error { }

  private var iterator: AsyncStream<Data>.Iterator
  private let unpacker = Unpacker()
  private var pending = [Value]()

  init(_ channel: FakeChannel) {
    iterator = channel.writes.makeAsyncIterator()
  }

  mutating func next(isolation: isolated (any Actor)? = #isolation) async throws -> Message {
    while pending.isEmpty {
      guard let data = await iterator.next(isolation: isolation) else {
        throw Ended()
      }
      pending = try unpacker.unpack(data)
    }
    return try Message(value: pending.removeFirst())
  }

  mutating func nextRequest(isolation: isolated (any Actor)? = #isolation) async throws -> Message.Request {
    let message = try await next(isolation: isolation)
    guard case let .request(request) = message else {
      Issue.record("Expected a request, got \(message)")
      throw Ended()
    }
    return request
  }

  mutating func nextResponse(isolation: isolated (any Actor)? = #isolation) async throws -> Message.Response {
    let message = try await next(isolation: isolation)
    guard case let .response(response) = message else {
      Issue.record("Expected a response, got \(message)")
      throw Ended()
    }
    return response
  }
}

@Suite(.timeLimit(.minutes(1)))
struct RPCTests {
  private static func response(to id: Int, _ result: Value) -> Value {
    [1, .integer(id), nil, result]
  }

  private static func errorResponse(to id: Int, _ error: Value) -> Value {
    [1, .integer(id), error, nil]
  }

  @Test func `call sends a request and returns its response`() async throws {
    let channel = FakeChannel()
    let rpc = RPC(channel)
    var written = WrittenMessages(channel)

    async let result = rpc.call(method: "nvim_eval", withParameters: ["1 + 1"])
    let request = try await written.nextRequest()
    #expect(request.method == "nvim_eval")
    #expect(request.parameters == ["1 + 1"])
    channel.receive(Self.response(to: request.id, 2))

    #expect(await result == .success(2))
  }

  @Test func `error response fails the call`() async throws {
    let channel = FakeChannel()
    let rpc = RPC(channel)
    var written = WrittenMessages(channel)

    async let result = rpc.call(method: "nvim_command", withParameters: ["bogus"])
    let request = try await written.nextRequest()
    channel.receive(Self.errorResponse(to: request.id, [0, "E492: Not an editor command"]))

    #expect(await result == .failure([0, "E492: Not an editor command"]))
  }

  @Test func `responses out of order reach their own calls`() async throws {
    let channel = FakeChannel()
    let rpc = RPC(channel)
    var written = WrittenMessages(channel)

    async let first = rpc.call(method: "first", withParameters: [])
    let firstRequest = try await written.nextRequest()
    async let second = rpc.call(method: "second", withParameters: [])
    let secondRequest = try await written.nextRequest()
    #expect(firstRequest.id != secondRequest.id)

    channel.receive(Self.response(to: secondRequest.id, "two"), Self.response(to: firstRequest.id, "one"))

    #expect(await first == .success("one"))
    #expect(await second == .success("two"))
  }

  @Test func `fast calls go out in order in one write`() async throws {
    let channel = FakeChannel()
    let rpc = RPC(channel)
    var writes = channel.writes.makeAsyncIterator()

    rpc.fastCallsTransaction(with: [
      (method: "nvim_input", parameters: ["a"]),
      (method: "nvim_input", parameters: ["b"]),
      (method: "nvim_input", parameters: ["c"]),
    ])

    let data = try #require(await writes.next())
    let requests = try Unpacker().unpack(data).map { value -> Message.Request in
      guard case let .request(request) = try Message(value: value) else {
        throw WrittenMessages.Ended()
      }
      return request
    }
    #expect(requests.map(\.parameters) == [["a"], ["b"], ["c"]])
    #expect(Set(requests.map(\.id)).count == 3)
  }

  @Test func `notifications in one read arrive together`() async throws {
    let channel = FakeChannel()
    let rpc = RPC(channel)
    var events = rpc.events.makeAsyncIterator()

    channel.receive([2, "redraw", [["flush"]]], [2, "nimb_notify", ["hi"]])

    guard case let .notifications(notifications) = try await events.next() else {
      Issue.record("Expected notifications")
      return
    }
    #expect(notifications.map(\.method) == ["redraw", "nimb_notify"])
    #expect(notifications[1].parameters == ["hi"])
  }

  @Test func `message split across reads arrives once whole`() async throws {
    let channel = FakeChannel()
    let rpc = RPC(channel)
    var events = rpc.events.makeAsyncIterator()
    let data = Packer().pack([2, "nimb_notify", ["split"]])

    channel.receive(raw: data.prefix(5))
    channel.receive(raw: data.dropFirst(5))

    guard case let .notifications(notifications) = try await events.next() else {
      Issue.record("Expected notifications")
      return
    }
    #expect(notifications == [.init(method: "nimb_notify", parameters: ["split"])])
  }

  @Test func `request from Neovim gets the handler's answer`() async throws {
    let channel = FakeChannel()
    let rpc = RPC(channel)
    var written = WrittenMessages(channel)
    rpc.handleRequests { request in
      .success(.array(request.parameters.reversed()))
    }

    channel.receive([0, 7, "nimb_reverse", ["a", "b"]])

    let response = try await written.nextResponse()
    #expect(response == .init(id: 7, result: .success(["b", "a"])))
  }

  @Test func `unhandled request from Neovim gets an error`() async throws {
    let channel = FakeChannel()
    let rpc = RPC(channel)
    var written = WrittenMessages(channel)

    channel.receive([0, 3, "nimb_unknown", []])

    let response = try await written.nextResponse()
    withExtendedLifetime(rpc) { }
    #expect(response.id == 3)
    guard case .failure = response.result else {
      Issue.record("Expected a failure, got \(response.result)")
      return
    }
  }

  @Test func `reconnect numbers channels and writes to the new one`() async throws {
    let first = FakeChannel()
    let second = FakeChannel()
    let rpc = RPC(first)
    var events = rpc.events.makeAsyncIterator()
    var writtenToSecond = WrittenMessages(second)

    first.close()
    guard case .channelClosed(0) = try await events.next() else {
      Issue.record("Expected the first channel to close")
      return
    }

    #expect(rpc.reconnect(to: second) == 1)
    rpc.fastCall(method: "nvim_input", withParameters: ["x"])
    #expect(try await writtenToSecond.nextRequest().parameters == ["x"])

    second.close()
    guard case .channelClosed(1) = try await events.next() else {
      Issue.record("Expected the second channel to close")
      return
    }
  }

  @Test func `call fails when the channel closes before the answer`() async throws {
    let channel = FakeChannel()
    let rpc = RPC(channel)
    var written = WrittenMessages(channel)

    async let result = rpc.call(method: "nvim_eval", withParameters: ["1"])
    _ = try await written.nextRequest()
    channel.close()

    guard case .failure = await result else {
      Issue.record("Expected a failure")
      return
    }
  }

  @Test func `call on a closed channel fails at once`() async throws {
    let channel = FakeChannel()
    let rpc = RPC(channel)
    var events = rpc.events.makeAsyncIterator()
    channel.close()
    guard case .channelClosed(0) = try await events.next() else {
      Issue.record("Expected the channel to close")
      return
    }

    guard case .failure = await rpc.call(method: "nvim_eval", withParameters: ["1"]) else {
      Issue.record("Expected a failure")
      return
    }
  }

  @Test func `call fails when it cannot be written`() async {
    let channel = FakeChannel()
    let rpc = RPC(channel)
    channel.failWrites()

    guard case .failure = await rpc.call(method: "nvim_eval", withParameters: ["1"]) else {
      Issue.record("Expected a failure")
      return
    }
  }

  @Test func `closing the old channel spares calls on the new one`() async throws {
    let first = FakeChannel()
    let second = FakeChannel()
    let rpc = RPC(first)
    var events = rpc.events.makeAsyncIterator()
    var writtenToSecond = WrittenMessages(second)

    rpc.reconnect(to: second)
    async let result = rpc.call(method: "nvim_eval", withParameters: ["1"])
    let request = try await writtenToSecond.nextRequest()
    first.close()
    guard case .channelClosed(0) = try await events.next() else {
      Issue.record("Expected the first channel to close")
      return
    }
    second.receive(Self.response(to: request.id, 1))

    #expect(await result == .success(1))
  }

  @Test func `malformed bytes end the events with an error`() async {
    let channel = FakeChannel()
    let rpc = RPC(channel)
    var events = rpc.events.makeAsyncIterator()

    channel.receive(raw: Data([0xC1]))

    await #expect(throws: (any Error).self) {
      _ = try await events.next()
    }
  }
}
