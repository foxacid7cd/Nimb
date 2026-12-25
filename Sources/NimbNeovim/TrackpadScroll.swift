// SPDX-License-Identifier: MIT

/// Turns trackpad travel into whole steps, along one axis at a time. Neovim
/// moves a window sideways to keep its cursor in view, so both at once jerk.
public struct TrackpadScroll: Sendable {
  private enum Axis {
    case vertical
    case horizontal
  }

  /// Points of travel that settle a gesture's axis.
  private static let settlingTravel = 6.0
  /// Points of travel across the axis that turn a gesture to the other one.
  private static let turningTravel = 12.0
  /// How much that travel must lead travel along the axis.
  private static let turningLead = 2.0

  private var axis: Axis? = nil
  private var xTravel = 0.0
  private var yTravel = 0.0
  private var crossTravel = 0.0
  /// Travel not yet taken as a whole step, within half a step of zero.
  private var xRemainder = 0.0
  private var yRemainder = 0.0

  public init() { }

  /// Rounded rather than truncated, so turning back moves the text at once.
  private static func takeSteps(from remainder: inout Double, of size: Double) -> Int {
    let steps = (remainder / size).rounded()
    remainder -= steps * size
    return Int(steps)
  }

  public mutating func move(
    deltaX: Double,
    deltaY: Double,
    columnWidth: Double,
    lineHeight: Double,
    isMomentum: Bool,
  )
  -> (lines: Int, columns: Int) {
    xRemainder -= deltaX
    yRemainder -= deltaY

    switch axis {
    case nil:
      settle(x: abs(deltaX), y: abs(deltaY))
    case .vertical where !isMomentum:
      turn(to: .horizontal, across: abs(deltaX), along: abs(deltaY))
    case .horizontal where !isMomentum:
      turn(to: .vertical, across: abs(deltaY), along: abs(deltaX))
    default:
      break
    }

    switch axis {
    case .vertical:
      xRemainder = 0
      return (Self.takeSteps(from: &yRemainder, of: lineHeight), 0)

    case .horizontal:
      yRemainder = 0
      return (0, Self.takeSteps(from: &xRemainder, of: columnWidth))

    case nil:
      return (0, 0)
    }
  }

  private mutating func settle(x: Double, y: Double) {
    xTravel += x
    yTravel += y
    if max(xTravel, yTravel) >= Self.settlingTravel {
      axis = xTravel > yTravel ? .horizontal : .vertical
    }
  }

  private mutating func turn(to other: Axis, across: Double, along: Double) {
    if across > 0, across >= along * Self.turningLead {
      crossTravel += across
    } else if along > 0 {
      crossTravel = 0
    }
    if crossTravel >= Self.turningTravel {
      axis = other
      crossTravel = 0
    }
  }
}
