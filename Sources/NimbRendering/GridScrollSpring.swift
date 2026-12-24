// SPDX-License-Identifier: MIT

import QuartzCore

/// Eases a grid's text from where it was to where a scroll put it: a
/// critically damped spring, so a scroll arriving mid-way carries on smoothly.
public struct GridScrollSpring: Sendable {
  private static let scrollFrequency = 40.0
  private static let jumpFrequency = 30.0
  /// Seconds of motion a blurred frame gathers.
  private static let blurExposure = 0.024

  private var offset: Double = 0
  private var velocity: Double = 0
  private var time: CFTimeInterval = 0
  private var frequency = Self.scrollFrequency
  private var isJump = false

  public var isAtRest: Bool {
    offset == 0 && velocity == 0
  }

  public init() { }

  /// Arrives at full speed and only slows down, as if the text had flown all the way.
  public static func jump(from offset: Double, at now: CFTimeInterval) -> Self {
    var spring = Self()
    spring.offset = offset
    spring.velocity = -jumpFrequency * offset
    spring.time = now
    spring.frequency = jumpFrequency
    spring.isJump = true
    return spring
  }

  /// How far a jump smears the text at `now`.
  public func blurTravel(at now: CFTimeInterval) -> Double {
    isJump ? abs(sample(at: now).velocity) * Self.blurExposure : 0
  }

  public mutating func move(by delta: Double, limit: Double, at now: CFTimeInterval) {
    let current = sample(at: now)
    offset = max(-limit, min(limit, current.offset + delta))
    velocity = current.velocity
    time = now
    frequency = Self.scrollFrequency
    isJump = false
  }

  /// The offset to draw now, in whole pixels. Comes to rest once it rounds
  /// to nothing and has slowed down.
  public mutating func offset(at now: CFTimeInterval, scale: Double) -> Double {
    guard !isAtRest else {
      return 0
    }
    let current = sample(at: now)
    if abs(current.offset) * scale < 0.5, abs(current.velocity) * scale < 60 {
      self = .init()
      return 0
    }
    return (current.offset * scale).rounded() / scale
  }

  private func sample(at now: CFTimeInterval) -> (offset: Double, velocity: Double) {
    let elapsed = max(0, now - time)
    let decay = exp(-frequency * elapsed)
    let drift = velocity + frequency * offset
    return ((offset + drift * elapsed) * decay, (velocity - frequency * elapsed * drift) * decay)
  }
}
