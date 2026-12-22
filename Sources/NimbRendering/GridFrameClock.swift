// SPDX-License-Identifier: MIT

import QuartzCore

/// The time to draw each animation frame at: when it reaches the screen, not
/// when it is encoded, which wavers by milliseconds and would show as judder.
public struct GridFrameClock: Sendable {
  /// How far ahead of the last frame, in refreshes, one still counts as following it.
  private static let continuityLimit = 8.0

  /// Seconds between the display's refreshes.
  public var refreshPeriod: CFTimeInterval

  private var lastTime: CFTimeInterval = -.infinity

  public init(refreshPeriod: CFTimeInterval = 1.0 / 120) {
    self.refreshPeriod = refreshPeriod
  }

  /// A whole number of refreshes after the last frame, eased toward `now` so
  /// the two do not drift apart.
  public mutating func nextFrameTime(at now: CFTimeInterval) -> CFTimeInterval {
    let expected = now + refreshPeriod
    let refreshes = (expected - lastTime) / refreshPeriod
    guard refreshes > -2, refreshes < Self.continuityLimit else {
      lastTime = expected
      return expected
    }
    lastTime += max(1, refreshes.rounded()) * refreshPeriod
    lastTime += (expected - lastTime) * 0.1
    return lastTime
  }
}
