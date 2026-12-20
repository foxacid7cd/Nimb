// SPDX-License-Identifier: MIT

import CoreGraphics
import QuartzCore

/// Eases the cursor's four corners to where Neovim put it, each on a critically
/// damped spring. Corners leading the way are stiffer than those trailing, so a
/// move stretches the cursor into a trail that then catches up.
public struct GridCursorAnimation: Sendable {
  private struct Corner {
    var position: SIMD2<Double>
    var velocity = SIMD2<Double>.zero
    var frequency = 0.0
  }

  /// Seconds for a corner to settle when it leads the move, and when it trails.
  public static let leadingDuration = 0.04
  public static let trailingDuration = 0.15
  /// The same, once moves come in a quick stream, so it glides instead of stepping.
  public static let streamLeadingDuration = 0.1
  public static let streamTrailingDuration = 0.14

  public private(set) var target: CGRect? = nil
  /// Where the last move headed, as a unit vector, or zero for a change of shape.
  public private(set) var direction = SIMD2<Double>.zero

  /// Bottom left, bottom right, top right and top left, in points with y up.
  private var corners = [Corner]()
  private var targetCorners = [SIMD2<Double>]()
  private var time: CFTimeInterval = 0
  private var lastMoveTime: CFTimeInterval = -.infinity
  /// The time between recent moves, smoothed so one late move doesn't break a stream.
  private var moveInterval = 1.0

  public var isAtRest: Bool {
    corners.allSatisfy { $0.velocity == .zero } && corners.map(\.position) == targetCorners
  }

  public init() { }

  private static func corners(of rect: CGRect) -> [SIMD2<Double>] {
    [
      .init(rect.minX, rect.minY),
      .init(rect.maxX, rect.minY),
      .init(rect.maxX, rect.maxY),
      .init(rect.minX, rect.maxY),
    ]
  }

  /// Heads for `rect` from wherever the corners are now, or jumps there when
  /// not animated or when there was no cursor before.
  public mutating func move(to rect: CGRect, at now: CFTimeInterval, isAnimated: Bool) {
    guard rect != target else {
      return
    }
    let previousTarget = target
    target = rect
    moveInterval += (min(now - lastMoveTime, 1) - moveInterval) / 2
    lastMoveTime = now
    targetCorners = Self.corners(of: rect)
    guard isAnimated, previousTarget != nil, corners.count == 4 else {
      corners = targetCorners.map { Corner(position: $0) }
      direction = .zero
      time = now
      return
    }

    advance(to: now)
    let center = SIMD2<Double>(rect.midX, rect.midY)
    let travel = center - corners.map(\.position).reduce(.zero, +) / 4
    let distance = (travel * travel).sum().squareRoot()
    direction = distance > 0 ? travel / distance : .zero
    // Short of two cursor heights, the trail shortens too, so typing stays crisp.
    let reach = min(1, distance / (2 * max(rect.width, rect.height, 1)))
    // 0 for moves 100 ms or more apart, 1 for 40 ms or less, like key repeat or a fast scroll.
    let streaming = min(1, max(0, (0.1 - moveInterval) / 0.06))
    let leadingDuration = Self.leadingDuration + (Self.streamLeadingDuration - Self.leadingDuration) * streaming
    let reachDuration = Self.leadingDuration + (Self.trailingDuration - Self.leadingDuration) * reach
    let trailingDuration = reachDuration + (Self.streamTrailingDuration - reachDuration) * streaming
    for index in corners.indices {
      let outward = targetCorners[index] - center
      let outwardLength = (outward * outward).sum().squareRoot()
      // 1 for the corner pointing where the cursor goes, -1 for the one behind.
      let alignment = distance > 0 && outwardLength > 0
        ? (outward * travel).sum() / (outwardLength * distance)
        : 0
      let lead = (alignment + 1) / 2
      let duration = trailingDuration + (leadingDuration - trailingDuration) * lead
      corners[index].frequency = 4 / duration
    }
  }

  /// Moves everything by `delta` at once, as when the text under the cursor
  /// scrolled, so a cursor that stayed on its text has nothing to animate.
  public mutating func shift(by delta: SIMD2<Double>) {
    guard let target else {
      return
    }
    self.target = target.offsetBy(dx: delta.x, dy: delta.y)
    targetCorners = targetCorners.map { $0 + delta }
    for index in corners.indices {
      corners[index].position += delta
    }
  }

  /// Where the corners are at `now`, in the order of `corners(of:)`. Comes to
  /// rest once every corner is within a hundredth of a point and has slowed.
  public mutating func corners(at now: CFTimeInterval) -> [SIMD2<Double>] {
    advance(to: now)
    let isSettled = zip(corners, targetCorners).allSatisfy { corner, target in
      let offset = corner.position - target
      return (offset * offset).sum() < 1e-4 && (corner.velocity * corner.velocity).sum() < 1
    }
    if isSettled {
      corners = targetCorners.map { Corner(position: $0) }
    }
    return corners.map(\.position)
  }

  private mutating func advance(to now: CFTimeInterval) {
    // Frames from the main thread and the presentation queue can arrive out of order.
    guard now > time else {
      return
    }
    let elapsed = now - time
    time = now
    for index in corners.indices where corners[index].velocity != .zero || corners[index].position != targetCorners[index] {
      let frequency = corners[index].frequency
      let offset = corners[index].position - targetCorners[index]
      let decay = exp(-frequency * elapsed)
      let drift = corners[index].velocity + frequency * offset
      corners[index].position = targetCorners[index] + (offset + drift * elapsed) * decay
      corners[index].velocity = (corners[index].velocity - frequency * elapsed * drift) * decay
    }
  }
}
