// SPDX-License-Identifier: MIT

import NimbCore

public final class API: Sendable {
  public let neovimNotifications: AsyncThrowingStream<[NeovimNotification], any Error>

  let rpc: RPC

  public init(_ rpc: RPC) {
    self.rpc = rpc

    let events = rpc.events
    neovimNotifications = AsyncThrowingStream { continuation in
      let task = Task {
        do {
          for try await event in events {
            switch event {
            case let .notifications(batch):
              let decoded = try measuringRenderStage("ui event decode", .uiEventDecode) {
                try Self.neovimNotifications(from: batch)
              }
              continuation.yield(decoded)

            case let .channelClosed(number):
              continuation.yield([.channelClosed(number)])
            }
          }
          continuation.finish()
        } catch {
          continuation.finish(throwing: error)
        }
      }

      continuation.onTermination = { _ in
        task.cancel()
      }
    }
  }

  private static func neovimNotifications(
    from notifications: [Message.Notification],
  ) throws
    -> [NeovimNotification]
  {
    try notifications.compactMap { notification in
      switch notification.method {
      case "redraw":
        let uiEvents =
          try [UIEvent](
            rawRedrawNotificationParameters: notification
              .parameters,
          )
        return .redraw(uiEvents)

      case "nvim_error_event":
        let nvimErrorEvent = try NeovimErrorEvent(
          parameters: notification
            .parameters,
        )
        return .nvimErrorEvent(nvimErrorEvent)

      case "nimb_notify":
        let notifies = try notification.parameters
          .map { try NimbNotify($0) }
        return .nimbNotify(notifies)

      case "nimb_document":
        return .document(notification.parameters.first?.string)

      case "nimb_modified":
        return .modified(notification.parameters.first == .boolean(true))

      case "nimb_progress":
        return try .progress(.init(nimbParameters: notification.parameters))

      case "nimb_image":
        return try .image(.init(nimbParameters: notification.parameters))

      case "nimb_image_removed":
        return .imageRemoved(notification.parameters.first?.integer)

      case "nimb_cursors":
        return try .cursors(.init(nimbParameters: notification.parameters))

      case "nimb_language_mapping":
        return .languageMapping(notification.parameters.first == .boolean(true))

      case "nimb_custom_tabline":
        return .customTabline(notification.parameters.first == .boolean(true))

      case "nimb_tabline":
        return try .tabline(.init(nimbParameters: notification.parameters))

      case "nimb_vim_entered":
        return .vimEntered

      case "nimb_settings":
        let tab = notification.parameters.first?.string
        return .settings(tab?.isEmpty == false ? tab : nil)

      case "nimb_new_window":
        return .newWindow

      default:
        return nil
      }
    }
  }

  @discardableResult
  public func call<T: APIFunction>(_ apiFunction: T) async throws -> T.Success {
    try await rpc.call(
      method: T.method,
      withParameters: apiFunction.parameters,
    )
    .map(T.decodeSuccess(from:), NeovimError.init(raw:))
  }

  public func fastCall<T: APIFunction>(_ apiFunction: T) {
    rpc.fastCall(
      method: T.method,
      withParameters: apiFunction.parameters,
    )
  }

  public func fastCallsTransaction<S: Sequence>(
    with apiFunctions: S,
  ) where S.Element == any APIFunction {
    rpc.fastCallsTransaction(with: apiFunctions.lazy.map {
      (type(of: $0).method, $0.parameters)
    })
  }

  /// Has Neovim run the calls one after another, without taking any out of turn.
  /// `completion` runs on the RPC reader once it has.
  func fastCallAtomic(_ apiFunctions: [any APIFunction], completion: @escaping @Sendable () -> Void) {
    rpc.fastCall(method: "nvim_call_atomic", withParameters: [.array(apiFunctions.map {
      .array([.string(type(of: $0).method), .array($0.parameters)])
    })]) { _ in
      completion()
    }
  }
}
