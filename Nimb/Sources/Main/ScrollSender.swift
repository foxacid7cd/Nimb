// SPDX-License-Identifier: MIT

import NimbNeovim

/// Sends a window's scroll steps to Neovim, with `mousescroll` set to carry
/// each one's distance.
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

  private let store: Store
  /// What `mousescroll` was last set to, so it is pushed only on change. nil
  /// until Nimb has set it, and again for a new server.
  private var appliedMouseScroll: (lines: Int, columns: Int)? = nil

  init(store: Store) {
    self.store = store
  }

  func reset() {
    appliedMouseScroll = nil
  }

  func send(_ step: Step) {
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
  }
}
