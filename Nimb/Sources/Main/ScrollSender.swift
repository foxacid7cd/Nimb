// SPDX-License-Identifier: MIT

import NimbCore
import NimbNeovim

/// Sends a window's scroll steps to Neovim, one request at a time. Steps taken
/// while one is in flight add up, so a reversal cancels them instead of
/// queueing behind a slow redraw.
@MainActor
final class ScrollSender {
  struct Step {
    var lines: Int
    var columns: Int
    var windowID: References.Window? = nil
    var gridID: Int
    var row: Int
    var column: Int
    var modifier: String
    /// A trackpad's lines and columns, rather than a wheel's notches.
    var isPrecise: Bool
  }

  /// Most lines or columns one request may scroll. The rest is dropped, so a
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
    let generation = generation
    Task {
      try? await store.api.scroll(
        window: step.windowID,
        gridID: step.gridID,
        row: step.row,
        column: step.column,
        lines: step.lines,
        columns: step.columns,
        modifier: step.modifier,
        isPrecise: step.isPrecise,
      )
      guard generation == self.generation else {
        return
      }
      isSending = false
      flush()
    }
  }
}
