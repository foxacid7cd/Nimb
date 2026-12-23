// SPDX-License-Identifier: MIT

/// Sends a window's scroll steps to Neovim, with `mousescroll` set to carry
/// each one's distance.
public final class ScrollSender {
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

  /// Most lines or columns one step may ask Neovim to scroll. The rest is
  /// dropped, so a hard flick cannot commit to a long redraw.
  public static let maxStep = 15

  private let api: API
  /// What `mousescroll` was last set to, so it is pushed only on change. nil
  /// until Nimb has set it, and again for a new server.
  private var appliedMouseScroll: (lines: Int, columns: Int)? = nil

  public init(api: API) {
    self.api = api
  }

  public func reset() {
    appliedMouseScroll = nil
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

    var calls = [any APIFunction]()
    let distance = (lines: max(abs(step.lines), 1), columns: max(abs(step.columns), 1))
    if appliedMouseScroll.map({ $0 != distance }) ?? true {
      appliedMouseScroll = distance
      calls.append(APIFunctions.NvimSetOptionValue(
        name: "mousescroll",
        value: .string("ver:\(distance.lines),hor:\(distance.columns)"),
      ))
    }
    calls += wheels
    // Sent apart, Neovim would take the wheel before the option.
    api.fastCallAtomic(calls)

    // A command waiting for its key, such as `r`, holds the step back. A wheel
    // event of its own gets through to it and ends the wait.
    Task { [api] in
      if (try? await api.nvimGetMode())?["blocking"] == true {
        api.fastCall(wheel)
      }
    }
  }
}
