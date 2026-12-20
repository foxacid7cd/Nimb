// SPDX-License-Identifier: MIT

import NimbCore
import NimbNeovim

/// Sends a window's scroll steps to Neovim as wheel events, one per line or
/// column, since Nimb sets 'mousescroll' to 1. One batch at a time: a request
/// sent after it is answered once Neovim has taken the events, so steps taken
/// meanwhile add up and a reversal cancels them.
@MainActor
final class ScrollSender {
  struct Step {
    var lines: Int
    var columns: Int
    var gridID: Int
    var row: Int
    var column: Int
    var modifier: String
  }

  /// Most lines or columns one batch may scroll. The rest is dropped, so a
  /// hard flick cannot commit to a long redraw.
  static let maxStep = 15

  private let store: Store
  private var pending: Step? = nil
  private var isSending = false
  /// Bumped by reset, so a reply from a server that is gone is ignored.
  private var generation = 0

  init(store: Store) {
    self.store = store
  }

  func reset() {
    generation += 1
    pending = nil
    isSending = false
  }

  func cancelPending() {
    pending = nil
  }

  func send(_ step: Step) {
    var step = step
    if let pending {
      step.lines += pending.lines
      step.columns += pending.columns
    }
    step.lines = max(-Self.maxStep, min(Self.maxStep, step.lines))
    step.columns = max(-Self.maxStep, min(Self.maxStep, step.columns))
    pending = step.lines != 0 || step.columns != 0 ? step : nil
    flush()
  }

  private func flush() {
    guard !isSending, let step = pending else {
      return
    }
    pending = nil
    isSending = true

    var calls = [any APIFunction]()
    func appendEvents(count: Int, action: String) {
      // Under a modifier an event scrolls a page or runs a mapping, so one does.
      let count = step.modifier.isEmpty ? count : min(count, 1)
      for _ in 0 ..< count {
        calls.append(APIFunctions.NvimInputMouse(
          button: "wheel",
          action: action,
          modifier: step.modifier,
          grid: step.gridID,
          row: step.row,
          col: step.column,
        ))
      }
    }
    appendEvents(count: abs(step.columns), action: step.columns < 0 ? "left" : "right")
    appendEvents(count: abs(step.lines), action: step.lines < 0 ? "up" : "down")
    store.api.fastCallsTransaction(with: calls)

    let generation = generation
    Task {
      _ = try? await store.api.call(APIFunctions.NvimExecLua(code: "", args: []))
      guard generation == self.generation else {
        return
      }
      isSending = false
      flush()
    }
  }
}
