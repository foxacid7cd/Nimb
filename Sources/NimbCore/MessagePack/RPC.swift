// SPDX-License-Identifier: MIT

import Combine
import Foundation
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

  /// The number `Event.channelClosed` reports the channel in use by.
  public var channelNumber: Int {
    target.withLock { $0.number }
  }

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
      storage.channelClosed(target.number)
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

  /// Fails rather than waits when the channel closes before answering.
  @discardableResult
  public func call(
    method: String,
    withParameters parameters: [Value],
  ) async
  -> Message.Response.Result {
    await withCheckedContinuation { continuation in
      fastCall(method: method, withParameters: parameters) { result in
        continuation.resume(returning: result)
      }
    }
  }

  /// Sends on the caller's thread, in call order, and hands over the answer
  /// once, on the reader, or on the caller when the request cannot be sent.
  public func fastCall(
    method: String,
    withParameters parameters: [Value],
    completion: @escaping @Sendable (Message.Response.Result) -> Void,
  ) {
    let unanswered = target.withLock { target -> Message.Response.Result? in
      guard
        let id = storage.announceRequest(onChannel: target.number, { response in
          completion(response.result)
        })
      else {
        return .failure(.string("Neovim closed the channel before \(method) was sent"))
      }
      let data = packer.withLock {
        $0.pack(Message.Request(id: id, method: method, parameters: parameters).makeValue())
      }
      do {
        try target.channel.write(data)
        return nil
      } catch {
        // Already failed if the channel closed meanwhile; resuming twice traps.
        guard storage.removeRequest(id: id) else {
          return nil
        }
        return .failure(.string("Could not send \(method): \(error)"))
      }
    }
    if let unanswered {
      completion(unanswered)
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
  private struct PendingRequest {
    var channelNumber: Int
    var handler: @Sendable (Message.Response) -> Void
  }

  private struct State {
    var currentRequests = [Int: PendingRequest]()
    var announcedRequestsCount = 0
    /// Channels close in the order they are numbered.
    var lastClosedChannelNumber = -1
    var requestResponder: (@Sendable (Message.Request) -> Void)? = nil
  }

  private let state = Mutex(State())

  func announceRequest() -> Int {
    state.withLock { state in
      let id = state.announcedRequestsCount
      state.announcedRequestsCount &+= 1
      return id
    }
  }

  /// Nil when the channel has already closed, so no answer could arrive.
  func announceRequest(
    onChannel channelNumber: Int,
    _ handler: @escaping @Sendable (Message.Response) -> Void,
  )
    -> Int?
  {
    state.withLock { state in
      guard channelNumber > state.lastClosedChannelNumber else {
        return nil
      }
      let id = state.announcedRequestsCount
      state.announcedRequestsCount &+= 1
      state.currentRequests[id] = .init(channelNumber: channelNumber, handler: handler)
      return id
    }
  }

  func removeRequest(id: Int) -> Bool {
    state.withLock { $0.currentRequests.removeValue(forKey: id) != nil }
  }

  func channelClosed(_ channelNumber: Int) {
    let unanswered = state.withLock { state -> [(id: Int, request: PendingRequest)] in
      state.lastClosedChannelNumber = max(state.lastClosedChannelNumber, channelNumber)
      let unanswered = state.currentRequests.filter { $0.value.channelNumber <= channelNumber }
      for id in unanswered.keys {
        state.currentRequests[id] = nil
      }
      return unanswered.map { ($0.key, $0.value) }
    }
    for (id, request) in unanswered {
      request.handler(.init(id: id, result: .failure(.string("Neovim closed the channel before answering"))))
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
    let request = state.withLock { state in
      state.currentRequests.removeValue(forKey: id)
    }
    request?.handler(response)
  }
}
