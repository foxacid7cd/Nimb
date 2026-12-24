// SPDX-License-Identifier: MIT

import Synchronization

/// Sends a window's scroll steps to Neovim, with `mousescroll` set to carry
/// each one's distance.
public final class ScrollSender: Sendable {
  public struct Step {
    public var lines: Int
    public var columns: Int
    public var gridID: Int
    public var row: Int
    public var column: Int
    public var modifier: String

    public init(lines: Int, columns: Int, gridID: Int, row: Int, column: Int, modifier: String) {
      self.lines = lines
      self.columns = columns
      self.gridID = gridID
      self.row = row
      self.column = column
      self.modifier = modifier
    }
  }

  private struct State {
    /// What `mousescroll` was last set to, so it is pushed only on change. nil
    /// until Nimb has set it, and again for a new server.
    var appliedMouseScroll: (lines: Int, columns: Int)? = nil
    /// A wheel event for each step Neovim has yet to run, oldest first.
    var heldWheels = [APIFunctions.NvimInputMouse]()
    /// How many of them have been sent to end a wait.
    var sentWheelsCount = 0
    var isEndingWaits = false
  }

  /// Most lines or columns one step may ask Neovim to scroll. The rest is
  /// dropped, so a hard flick cannot commit to a long redraw.
  public static let maxStep = 15

  private let api: API
  private let state = Mutex(State())

  public init(api: API) {
    self.api = api
  }

  public func reset() {
    state.withLock { $0.appliedMouseScroll = nil }
  }

  public func send(_ step: Step) {
    let wheels = [
      step.columns == 0 ? nil : step.columns < 0 ? "left" : "right",
      step.lines == 0 ? nil : step.lines < 0 ? "up" : "down",
    ].compactMap(\.self).map { action in
      APIFunctions.NvimInputMouse(
        button: "wheel",
        action: action,
        modifier: step.modifier,
        grid: step.gridID,
        row: step.row,
        col: step.column,
      )
    }
    guard let wheel = wheels.last else {
      return
    }

    let distance = (lines: max(abs(step.lines), 1), columns: max(abs(step.columns), 1))
    let (isNewDistance, isEndingWaits) = state.withLock { state in
      defer {
        state.appliedMouseScroll = distance
        state.heldWheels.append(wheel)
        state.isEndingWaits = true
      }
      return (state.appliedMouseScroll.map { $0 != distance } ?? true, state.isEndingWaits)
    }

    var calls = [any APIFunction]()
    if isNewDistance {
      calls.append(APIFunctions.NvimSetOptionValue(
        name: "mousescroll",
        value: .string("ver:\(distance.lines),hor:\(distance.columns)"),
      ))
    }
    calls += wheels
    // Sent apart, Neovim would take the wheel before the option.
    api.fastCallAtomic(calls) { [self] in
      state.withLock { state in
        state.heldWheels.removeFirst()
        state.sentWheelsCount = max(0, state.sentWheelsCount - 1)
      }
    }
    if !isEndingWaits {
      Task { await endWaits() }
    }
  }

  /// Ends the wait of a command such as `r`, which holds steps back, with wheel
  /// events of their own: one at a time, as any after the wait would scroll.
  private func endWaits() async {
    while true {
      let isWaiting = await (try? api.nvimGetMode())?["blocking"] == true
      let (wheel, isDone) = state.withLock { state -> (APIFunctions.NvimInputMouse?, Bool) in
        // Without a wait, steps still held were sent after the question.
        let isDone = isWaiting ? state.sentWheelsCount == state.heldWheels.count : state.heldWheels.isEmpty
        state.isEndingWaits = !isDone
        guard isWaiting, !isDone else {
          return (nil, isDone)
        }
        defer { state.sentWheelsCount += 1 }
        return (state.heldWheels[state.sentWheelsCount], false)
      }
      if isDone {
        return
      }
      if let wheel {
        _ = try? await api.call(wheel)
      }
    }
  }
}
