// SPDX-License-Identifier: MIT

import Foundation
import NimbCore
import NimbNeovim
import NimbState
import Synchronization
import Testing

extension Value: @retroactive ExpressibleByIntegerLiteral, @retroactive ExpressibleByArrayLiteral {
  public init(integerLiteral value: Int) {
    self = .integer(value)
  }

  public init(arrayLiteral elements: Value...) {
    self = .array(elements)
  }
}

/// Builds redraw notifications the way Neovim sends them, through the wire format.
enum Redraw {
  struct NotARedrawNotification: Error { }

  static let flush = call("flush", [])

  static func events(_ calls: [Value]) throws -> [UIEvent] {
    let message: Value = [2, "redraw", .array(calls)]
    let values = try Unpacker().unpack(Packer().pack(message))
    guard values.count == 1, case let .notification(notification) = try Message(value: values[0]) else {
      throw NotARedrawNotification()
    }
    return try [UIEvent](rawRedrawNotificationParameters: notification.parameters)
  }

  static func call(_ name: String, _ argumentLists: [Value]...) -> Value {
    .array([.string(name)] + argumentLists.map(Value.array))
  }

  /// grid_line cells, with the highlight given only on the first one as Neovim does.
  static func cells(_ text: String, highlightID: Int = 0) -> Value {
    .array(text.enumerated().map { index, character in
      index == 0 ? [.string(String(character)), .integer(highlightID)] : [.string(String(character))]
    })
  }

  static func window(_ number: UInt8) -> Value {
    .ext(type: References.Window.type, data: Data([number]))
  }

  static func tabpage(_ number: UInt8) -> Value {
    .ext(type: References.Tabpage.type, data: Data([number]))
  }

  static func buffer(_ number: UInt8) -> Value {
    .ext(type: References.Buffer.type, data: Data([number]))
  }

  static func line(grid: Int = 1, row: Int, column: Int = 0, _ text: String, highlightID: Int = 0) -> Value {
    call("grid_line", [.integer(grid), .integer(row), .integer(column), cells(text, highlightID: highlightID), false])
  }
}

final class ErrorLog: Sendable {
  private let errors = Mutex<[String]>([])

  var messages: [String] {
    errors.withLock { $0 }
  }

  func append(_ error: any Error) {
    errors.withLock { $0.append(String(describing: error)) }
  }
}

/// A Reducer that records reported errors and undeclared changes.
@MainActor
struct ReducerHarness {
  struct NoFrame: Error { }

  private(set) var reducer = Reducer(state: State(font: Font()))
  private(set) var undeclared = [String]()
  let errors = ErrorLog()

  var state: State {
    reducer.state
  }

  @discardableResult
  mutating func apply(_ action: some Action) -> State.Updates? {
    var reported = [String]()
    let errors = errors
    let frameUpdates = reducer.apply(
      action,
      handleError: { errors.append($0) },
      reportUndeclared: { reported += $0 },
    )
    undeclared += reported
    return frameUpdates
  }

  @discardableResult
  mutating func redraw(_ calls: Value...) throws -> State.Updates? {
    try apply(Actions.ApplyUIEvents(uiEvents: Redraw.events(calls)))
  }

  /// Applies a redraw that must complete a frame, and returns that frame's updates.
  mutating func frame(_ calls: Value...) throws -> State.Updates {
    guard let updates = try apply(Actions.ApplyUIEvents(uiEvents: Redraw.events(calls))) else {
      throw NoFrame()
    }
    return updates
  }

  mutating func frame(_ action: some Action) throws -> State.Updates {
    guard let updates = apply(action) else {
      throw NoFrame()
    }
    return updates
  }

  func expectClean(sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(errors.messages.isEmpty, sourceLocation: sourceLocation)
    #expect(undeclared.isEmpty, sourceLocation: sourceLocation)
  }
}

extension Grid {
  var text: [String] {
    (0 ..< rowsCount).map { row in
      String(layout.cells.rowSlice(row).compactMap(\.character))
    }
  }

  var plainWindow: Window? {
    if case let .plain(window) = associatedWindow {
      return window
    }
    return nil
  }

  var floatingWindow: FloatingWindow? {
    if case let .floating(window) = associatedWindow {
      return window
    }
    return nil
  }

  func cell(column: Int, row: Int) -> Cell {
    layout.cells[IntegerPoint(column: column, row: row)]
  }
}
