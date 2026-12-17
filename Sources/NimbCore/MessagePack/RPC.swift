// SPDX-License-Identifier: MIT

import Algorithms
import Collections
import Combine
import CustomDump
import Foundation
import msgpack_c
import Synchronization

public final class RPC: Sendable {
  public enum Event: Sendable {
    case notifications([Message.Notification])
    /// The channel `reconnect(to:)` numbered so reached end of stream. The one
    /// handed to `init` is number 0.
    case channelClosed(Int)
  }

  /// Runs on the reader, so it must be quick and must not wait on Neovim,
  /// which is blocked until the answer arrives.
  public typealias RequestHandler = @Sendable (Message.Request) -> Message.Response.Result

  private typealias NumberedChannel = (channel: any Channel, number: Int)

  public let events: AsyncThrowingStream<Event, any Error>

  private let target: Mutex<NumberedChannel>
  /// Channels the reader works through in order; the transport outlives any
  /// one of them.
  private let targetsContinuation: AsyncStream<NumberedChannel>.Continuation
  private let storage = Storage()
  private let packer = Mutex<Packer>(.init())
  private let requestHandler = Mutex<RequestHandler?>(nil)

  public init(_ target: any Channel) {
    self.target = .init((target, 0))

    let (targets, targetsContinuation) = AsyncStream<NumberedChannel>.makeStream()
    self.targetsContinuation = targetsContinuation
    targetsContinuation.yield((target, 0))

    events = AsyncThrowingStream<Event, any Error> { [storage] continuation in
      Task {
        await Self.read(from: targets, into: storage, yieldingTo: continuation)
      }
    }
    storage.setRequestResponder { [weak self] request in
      self?.respond(to: request)
    }
  }

  /// The msgpack reader loop. @concurrent rather than a bare `Task { }`, which
  /// would inherit the main actor from where RPC.init is reached.
  @concurrent
  private static func read(
    from targets: AsyncStream<NumberedChannel>,
    into storage: Storage,
    yieldingTo continuation: AsyncThrowingStream<Event, any Error>.Continuation,
  ) async {
    for await target in targets {
      // A fresh unpacker per channel: half a message from the old server must
      // not lead into the new one's stream.
      await read(from: target.channel, into: storage, yieldingTo: continuation)
      guard !Task.isCancelled else {
        break
      }
      continuation.yield(.channelClosed(target.number))
    }
  }

  private static func read(
    from target: any Channel,
    into storage: Storage,
    yieldingTo continuation: AsyncThrowingStream<Event, any Error>.Continuation,
  ) async {
    do {
      var notifications = [Message.Notification]()

      let unpacker = Unpacker()

      for try await data in target.dataBatches {
        guard !Task.isCancelled else {
          break
        }

        renderStats.count(.receivedBytes, by: data.count)
        let values = try measuringRenderStage("msgpack decode", .messagePackDecode) {
          try unpacker.unpack(data)
        }
        let messages = try measuringRenderStage("message decode", .messageDecode) {
          try values.map { try Message(value: $0) }
        }
        renderStats.count(.decodedMessages, by: messages.count)

        for message in messages {
          switch message {
          case let .request(request):
            storage.requestReceived(request)

          case let .response(response):
            storage.responseReceived(response, forRequestWithID: response.id)

          case let .notification(notification):
            notifications.append(notification)
          }
        }

        if !notifications.isEmpty {
          continuation.yield(.notifications(notifications))
          notifications.removeAll(keepingCapacity: true)
        }
      }

    } catch {
      continuation.finish(throwing: error)
    }
  }

  public func handleRequests(with handler: @escaping RequestHandler) {
    requestHandler.withLock { $0 = handler }
  }

  /// `events` carries on across the swap. Returns the number
  /// `Event.channelClosed` reports the new channel by.
  @discardableResult
  public func reconnect(to newTarget: any Channel) -> Int {
    target.withLock { target in
      target = (newTarget, target.number + 1)
      targetsContinuation.yield(target)
      return target.number
    }
  }

  @discardableResult
  public func call(
    method: String,
    withParameters parameters: [Value],
  ) async
  -> Message.Response.Result {
    await withCheckedContinuation { continuation in
      send(request: .init(
        id: storage.announceRequest {
          continuation.resume(returning: $0.result)
        },
        method: method,
        parameters: parameters,
      ))
    }
  }

  /// Sends on the caller's thread, in call order. Neovim applies input in the
  /// order it arrives, and the write is one blocking syscall on a pipe.
  public func fastCall(
    method: String,
    withParameters parameters: [Value],
  ) {
    send(request: .init(
      id: storage.announceRequest(),
      method: method,
      parameters: parameters,
    ))
  }

  /// Packs several calls into one write. Ordering is already guaranteed by
  /// fastCall, so this exists only to spend one syscall instead of N.
  public func fastCallsTransaction(with calls: some Sequence<(
    method: String,
    parameters: [Value],
  )> & Sendable) {
    let data = packer.withLock { packer in
      var data = Data()
      for call in calls {
        let message = Message.Request(
          id: storage.announceRequest(),
          method: call.method,
          parameters: call.parameters,
        )
        data.append(packer.pack(message.makeValue()))
      }
      return data
    }

    write(data)
  }

  public func send(request: Message.Request) {
    let data = packer.withLock {
      $0.pack(request.makeValue())
    }

    write(data)
  }

  /// Every request gets an answer, an error when nothing handles it: Neovim
  /// blocks in rpcrequest() until one arrives.
  private func respond(to request: Message.Request) {
    let handler = requestHandler.withLock { $0 }
    let result = handler?(request) ?? .failure(.string("Nimb does not handle \(request.method)"))
    let data = packer.withLock {
      $0.pack(Message.Response(id: request.id, result: result).makeValue())
    }
    write(data)
  }

  /// Under the target's own lock, which serialises writes: a pipe is atomic
  /// only to PIPE_BUF, so larger messages could otherwise interleave.
  private func write(_ data: Data) {
    try? target.withLock { try $0.channel.write(data) }
  }
}

/// Lock rather than actor isolation, so allocating a request id is a plain
/// synchronous call and sends need no task that could race another to the pipe.
private final class Storage: Sendable {
  private struct State {
    var currentRequests = IntKeyedDictionary<@Sendable (Message.Response) -> Void>()
    var announcedRequestsCount = 0
    var requestResponder: (@Sendable (Message.Request) -> Void)? = nil
  }

  private let state = Mutex(State())

  func announceRequest(
    _ handler: (@Sendable (Message.Response) -> Void)? = nil,
  )
    -> Int
  {
    state.withLock { state in
      let id = state.announcedRequestsCount
      state.announcedRequestsCount &+= 1
      if let handler {
        state.currentRequests[id] = handler
      }
      return id
    }
  }

  func setRequestResponder(_ responder: @escaping @Sendable (Message.Request) -> Void) {
    state.withLock { $0.requestResponder = responder }
  }

  func requestReceived(_ request: Message.Request) {
    let responder = state.withLock { $0.requestResponder }
    responder?(request)
  }

  func responseReceived(
    _ response: Message.Response,
    forRequestWithID id: Int,
  ) {
    // Taken under the lock, invoked outside it: the handler resumes a
    // continuation, and what that wakes must not run while the lock is held.
    let handler = state.withLock { state -> (@Sendable (Message.Response) -> Void)? in
      let handler = state.currentRequests[id]
      state.currentRequests[id] = nil
      return handler
    }
    handler?(response)
  }
}
