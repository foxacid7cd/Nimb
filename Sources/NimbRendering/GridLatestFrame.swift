// SPDX-License-Identifier: MIT

import QuartzCore

/// The newest frame of a grid, and the scroll that eases its text into place.
public struct GridLatestFrame: Sendable {
  public private(set) var input: GridRenderInput? = nil
  public var scrollSpring = GridScrollSpring()

  public init() { }

  /// Returns false, changing nothing, for a frame older than the current one.
  public mutating func update(with input: GridRenderInput?, at now: CFTimeInterval) -> Bool {
    if let input, let current = self.input, input.sequence != 0, input.sequence < current.sequence {
      return false
    }
    self.input = input
    guard let metalFrame = input?.metalFrame else {
      return true
    }
    guard let scrolledBy = metalFrame.scrolledBy, let region = metalFrame.scrollRegion else {
      scrollSpring = .init()
      return true
    }
    if metalFrame.isJump {
      scrollSpring = .jump(from: -scrolledBy, at: now)
    } else if scrolledBy != 0 {
      scrollSpring.move(by: -scrolledBy, limit: region.upperBound - region.lowerBound, at: now)
    }
    return true
  }
}
