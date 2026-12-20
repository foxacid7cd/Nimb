// SPDX-License-Identifier: MIT

/// Applies actions to State, holding their updates back until Neovim finishes
/// the frame they belong to.
public struct Reducer {
  public private(set) var state: State

  private var pendingUpdates = State.Updates()
  private var isRedrawFrameIncomplete = false

  public init(state: State) {
    self.state = state
  }

  /// Returns the updates since the last frame once one is ready to render.
  /// `reportUndeclared` makes it check that the action declared every change.
  public mutating func apply(
    _ action: some Action,
    handleError: @Sendable (Error) -> Void,
    reportUndeclared: (([String]) -> Void)? = nil,
  )
  -> State.Updates? {
    let stateBeforeAction = reportUndeclared != nil ? state : nil

    let newUpdates = action.apply(to: &state, handleError: handleError)

    if let stateBeforeAction, let reportUndeclared {
      let undeclared = state.undeclaredUpdates(since: stateBeforeAction, updates: newUpdates)
      if !undeclared.isEmpty {
        reportUndeclared(undeclared)
      }
    }

    pendingUpdates.formUnion(newUpdates)

    if newUpdates.isFromRedrawBatch {
      isRedrawFrameIncomplete = !newUpdates.needFlush
    }

    // Actions from outside the redraw protocol also ask for a render, but
    // must wait for Neovim to finish the frame rather than halve it.
    guard pendingUpdates.needFlush, !isRedrawFrameIncomplete else {
      return nil
    }
    defer { pendingUpdates = .init() }
    return pendingUpdates
  }
}
