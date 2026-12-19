// SPDX-License-Identifier: MIT

import NimbNeovim

/// Sends a window's scroll steps to Neovim one at a time. Steps taken while
/// one is in flight add up into the next, so a reversal cancels them rather
/// than waiting behind them in Neovim's input queue.
final class ScrollSender {
  struct Step {
    var lines: Int
    var columns: Int
    var gridID: Int
    var row: Int
    var column: Int
    var modifier: String
  }

  /// Most lines or columns one step may ask Neovim to scroll. The rest is
  /// dropped, so a hard flick cannot commit to a long redraw.
  static let maxStep = 15

  /// Longest a step waits for its redraw. A step against the end of the
  /// buffer draws nothing, and a reversal there should not wait long.
  private static let redrawTimeout = Duration.milliseconds(60)

  private let store: Store
  /// What `mousescroll` was last set to, so it is pushed only on change. nil
  /// until Nimb has set it, and again for a new server.
  private var appliedMouseScroll: (lines: Int, columns: Int)? = nil
  private var pending: Step? = nil
  private var isInFlight = false
  private var timeoutTask: Task<Void, Never>? = nil

  init(store: Store) {
    self.store = store
  }

  private static func clamped(_ value: Int) -> Int {
    max(-maxStep, min(maxStep, value))
  }

  /// Called on every redraw Neovim sends.
  func didRedraw() {
    guard isInFlight else {
      return
    }
    timeoutTask?.cancel()
    timeoutTask = nil
    isInFlight = false
    flush()
  }

  func reset() {
    appliedMouseScroll = nil
    pending = nil
  }

  func send(_ step: Step) {
    if var merged = pending, merged.gridID == step.gridID {
      merged.lines = Self.clamped(merged.lines + step.lines)
      merged.columns = Self.clamped(merged.columns + step.columns)
      merged.row = step.row
      merged.column = step.column
      merged.modifier = step.modifier
      pending = merged.lines == 0 && merged.columns == 0 ? nil : merged
    } else {
      pending = step
    }
    flush()
  }

  private func flush() {
    guard !isInFlight, let step = pending else {
      return
    }
    pending = nil
    isInFlight = true

    // The option and the events go out in one write, in this order, so Neovim
    // has the distance before the step it applies to.
    var calls = [any APIFunction]()
    let distance = (lines: max(abs(step.lines), 1), columns: max(abs(step.columns), 1))
    if appliedMouseScroll.map({ $0 != distance }) ?? true {
      appliedMouseScroll = distance
      calls.append(APIFunctions.NvimSetOptionValue(
        name: "mousescroll",
        value: .string("ver:\(distance.lines),hor:\(distance.columns)"),
        opts: [:],
      ))
    }
    if step.columns != 0 {
      calls.append(APIFunctions.NvimInputMouse(
        button: "wheel",
        action: step.columns < 0 ? "left" : "right",
        modifier: step.modifier,
        grid: step.gridID,
        row: step.row,
        col: step.column,
      ))
    }
    if step.lines != 0 {
      calls.append(APIFunctions.NvimInputMouse(
        button: "wheel",
        action: step.lines < 0 ? "up" : "down",
        modifier: step.modifier,
        grid: step.gridID,
        row: step.row,
        col: step.column,
      ))
    }
    store.api.fastCallsTransaction(with: calls)

    // Neovim answers requests ahead of its typeahead, so a reply would say
    // nothing; the next redraw is what shows the step was taken.
    timeoutTask = Task { [weak self] in
      try? await Task.sleep(for: Self.redrawTimeout)
      guard !Task.isCancelled else {
        return
      }
      self?.didRedraw()
    }
  }
}
