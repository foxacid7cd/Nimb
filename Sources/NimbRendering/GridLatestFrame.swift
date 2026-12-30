// SPDX-License-Identifier: MIT

import QuartzCore

/// The newest frame of a grid, and the scroll that eases its text into place.
public struct GridLatestFrame: Sendable {
  public private(set) var input: GridRenderInput? = nil
  public var scrollSpring = GridScrollSpring()
  /// Eases 'cursorline' from where it was, which on a scroll need not be the way the text went.
  public var cursorLineSpring = GridScrollSpring()

  public init() { }

  /// Returns false, changing nothing, for a frame older than the current one.
  public mutating func update(with input: GridRenderInput?, at now: CFTimeInterval) -> Bool {
    if let input, let current = self.input, input.sequence != 0, input.sequence < current.sequence {
      return false
    }
    let previousCursorLineY = self.input?.metalFrame?.scene.cursorLineY
    self.input = input
    guard let metalFrame = input?.metalFrame else {
      return true
    }
    guard let scrolledBy = metalFrame.scrolledBy, let region = metalFrame.scrollRegion else {
      scrollSpring = .init()
      cursorLineSpring = .init()
      return true
    }
    if metalFrame.isJump {
      scrollSpring = .jump(from: -scrolledBy, at: now)
      cursorLineSpring = .init()
    } else if scrolledBy != 0 {
      let limit = region.upperBound - region.lowerBound
      scrollSpring.move(by: -scrolledBy, limit: limit, at: now)
      if let previousCursorLineY, let cursorLineY = metalFrame.scene.cursorLineY {
        if cursorLineY != previousCursorLineY {
          cursorLineSpring.move(by: previousCursorLineY - cursorLineY, limit: limit, at: now)
        }
      } else {
        cursorLineSpring = scrollSpring
      }
    }
    return true
  }
}
