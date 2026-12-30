// SPDX-License-Identifier: MIT

import CoreGraphics
import QuartzCore

public enum CursorShader: String, CaseIterable, Sendable {
  case glide
  case warp
  case comet
  case blaze
  case rainbow

  /// Matches the Metal CursorShader.
  var effectID: UInt32 {
    switch self {
    case .glide: 0
    case .warp: 1
    case .comet: 2
    case .blaze: 3
    case .rainbow: 4
    }
  }
}

/// Eases the cursor to where Neovim put it on critically damped springs: its
/// four corners quickly, so it flies as a whole and changes shape smoothly,
/// and a tail point slowly, so a trail stretches behind it and catches up.
public struct GridCursorAnimation: Sendable {
  private struct Spring {
    var position: SIMD2<Double>
    var velocity = SIMD2<Double>.zero
    var frequency = 0.0

    var isMoving: Bool {
      velocity != .zero
    }

    mutating func advance(toward target: SIMD2<Double>, by elapsed: Double) {
      guard velocity != .zero || position != target else {
        return
      }
      let offset = position - target
      let decay = exp(-frequency * elapsed)
      let drift = velocity + frequency * offset
      position = target + (offset + drift * elapsed) * decay
      velocity = (velocity - frequency * elapsed * drift) * decay
    }

    mutating func settle(at target: SIMD2<Double>) {
      let offset = position - target
      if (offset * offset).sum() < 1e-4, (velocity * velocity).sum() < 1 {
        self = .init(position: target, frequency: frequency)
      }
    }
  }

  /// Seconds for the cursor, and for the end of its trail, to settle: after a
  /// short move, after a long one, and after a change of shape in place.
  public static let shortLeadingDuration = 0.04
  public static let leadingDuration = 0.1
  public static let shortTrailingDuration = 0.08
  public static let trailingDuration = 0.22
  public static let shapeDuration = 0.04
  /// The same, once moves come in a quick stream, so it glides instead of stepping.
  public static let streamLeadingDuration = 0.1
  public static let streamTrailingDuration = 0.14

  public private(set) var target: CGRect? = nil

  /// Bottom left, bottom right, top right and top left, in points with y up.
  private var corners = [Spring]()
  private var targetCorners = [SIMD2<Double>]()
  private var tailSpring = Spring(position: .zero)
  /// Where 'cursorline' is, vertically, on its way to `lineTarget` in step with the corners.
  private var line: Spring? = nil
  private var lineTarget: Double? = nil
  private var time: CFTimeInterval = 0
  private var lastMoveTime: CFTimeInterval = -.infinity
  /// The time between recent moves, smoothed so one late move doesn't break a stream.
  private var moveInterval = 1.0

  /// Where the trail ends, as of the last `corners(at:)`. Offsets within the
  /// cursor's own size shrink sooner, so the trail of a diagonal move lands straight.
  public var tail: SIMD2<Double> {
    guard let target, corners.count == 4 else {
      return tailSpring.position
    }
    let center = corners.map(\.position).reduce(.zero, +) / 4
    let offset = tailSpring.position - center
    let distance = SIMD2(abs(offset.x), abs(offset.y))
    let halfSize = SIMD2(max(target.width / 2, 0.5), max(target.height / 2, 0.5))
    return center + offset * distance / (distance + halfSize)
  }

  /// How far 'cursorline' still has to go, as of the last `corners(at:)`.
  public var lineOffset: Double {
    guard let line, let lineTarget else {
      return 0
    }
    return line.position.y - lineTarget
  }

  public var isAtRest: Bool {
    !tailSpring.isMoving && tailSpring.position == targetCenter
      && line?.isMoving != true && lineOffset == 0
      && corners.allSatisfy { !$0.isMoving } && corners.map(\.position) == targetCorners
  }

  private var targetCenter: SIMD2<Double> {
    target.map { .init($0.midX, $0.midY) } ?? .zero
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

  /// Heads for `rect` from wherever the cursor is now. Jumps there when not
  /// animated, with no cursor before, or on a step of a cell or two as in typing.
  /// 'cursorline' does the same on its way to `newLine`, but only along with the cursor.
  public mutating func move(to rect: CGRect, line newLine: Double? = nil, at now: CFTimeInterval, isAnimated: Bool) {
    guard rect != target || newLine != lineTarget else {
      return
    }
    // Catches up toward the old target first: at rest no frames come, and the
    // time since the last one would otherwise go to the new target at once.
    advance(to: now)
    lineTarget = newLine
    let landedLine = newLine.map { Spring(position: .init(0, $0)) }
    guard rect != target else {
      line = landedLine
      return
    }
    let previousTarget = target
    target = rect
    moveInterval += (min(now - lastMoveTime, 1) - moveInterval) / 2
    lastMoveTime = now
    targetCorners = Self.corners(of: rect)
    let travel = corners.count == 4
      ? targetCenter - corners.map(\.position).reduce(.zero, +) / 4
      : .zero
    let isStep = abs(travel.y) < 0.5 && abs(travel.x) <= max(rect.width, rect.height) * 1.25
    guard isAnimated, let previousTarget, corners.count == 4, !isStep || isReshape(from: previousTarget, to: rect) else {
      corners = targetCorners.map { Spring(position: $0) }
      tailSpring = .init(position: targetCenter)
      line = landedLine
      time = now
      return
    }

    let distance = (travel * travel).sum().squareRoot()
    // Short of two cursor heights, it moves quicker.
    let reach = min(1, distance / (2 * max(rect.width, rect.height, 1)))
    // 0 for moves 100 ms or more apart, 1 for 40 ms or less, like key repeat or a fast scroll.
    let streaming = min(1, max(0, (0.1 - moveInterval) / 0.06))
    let reachLeading = isStep
      ? Self.shapeDuration
      : Self.shortLeadingDuration + (Self.leadingDuration - Self.shortLeadingDuration) * reach
    let reachTrailing = isStep
      ? Self.shapeDuration
      : Self.shortTrailingDuration + (Self.trailingDuration - Self.shortTrailingDuration) * reach
    let smoothing = isStep ? 0 : streaming
    let leadingDuration = reachLeading + (Self.streamLeadingDuration - reachLeading) * smoothing
    let trailingDuration = reachTrailing + (Self.streamTrailingDuration - reachTrailing) * smoothing
    for index in corners.indices {
      corners[index].frequency = 4 / leadingDuration
    }
    tailSpring.frequency = 4 / max(trailingDuration, leadingDuration)
    line = newLine == nil ? nil : line ?? landedLine
    line?.frequency = 4 / leadingDuration
  }

  /// Leaves 'cursorline' where it is on the next move.
  public mutating func forgetLine() {
    line = nil
    lineTarget = nil
  }

  /// Moves everything by `delta` at once, and 'cursorline' by `lineDelta`, as
  /// when the text under the cursor scrolled, so a cursor that stayed on its
  /// text has nothing to animate.
  public mutating func shift(by delta: SIMD2<Double>, line lineDelta: Double) {
    lineTarget = lineTarget.map { $0 + lineDelta }
    line?.position.y += lineDelta
    guard let target else {
      return
    }
    self.target = target.offsetBy(dx: delta.x, dy: delta.y)
    targetCorners = targetCorners.map { $0 + delta }
    for index in corners.indices {
      corners[index].position += delta
    }
    tailSpring.position += delta
  }

  /// Where the corners are at `now`, in the order of `corners(of:)`. Comes to
  /// rest once everything is within a hundredth of a point and has slowed.
  public mutating func corners(at now: CFTimeInterval) -> [SIMD2<Double>] {
    advance(to: now)
    tailSpring.settle(at: targetCenter)
    if let lineTarget {
      line?.settle(at: .init(0, lineTarget))
    }
    for index in corners.indices {
      corners[index].settle(at: targetCorners[index])
    }
    return corners.map(\.position)
  }

  /// Edges snapped to pixels make one shape up to a pixel wider in some cells.
  private func isReshape(from old: CGRect, to new: CGRect) -> Bool {
    abs(old.width - new.width) > 1.01 || abs(old.height - new.height) > 1.01
  }

  private mutating func advance(to now: CFTimeInterval) {
    // Frames from the main thread and the presentation queue can arrive out of order.
    guard now > time else {
      return
    }
    let elapsed = now - time
    time = now
    for index in corners.indices {
      corners[index].advance(toward: targetCorners[index], by: elapsed)
    }
    tailSpring.advance(toward: targetCenter, by: elapsed)
    if let lineTarget {
      line?.advance(toward: .init(0, lineTarget), by: elapsed)
    }
  }
}
