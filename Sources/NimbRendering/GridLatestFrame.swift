// SPDX-License-Identifier: MIT

import QuartzCore

/// The newest frame of a grid, and the scroll that eases its text into place.
public struct GridLatestFrame: Sendable {
  public private(set) var input: GridRenderInput? = nil
  public var scrollSpring = GridScrollSpring()
  /// Ease the cursor and 'cursorline' from where they were, which on a scroll
  /// need not be the way the text went.
  public var cursorSpring = GridScrollSpring()
  public var cursorLineSpring = GridScrollSpring()

  public init() { }

  /// Returns false, changing nothing, for a frame older than the current one.
  public mutating func update(with input: GridRenderInput?, at now: CFTimeInterval) -> Bool {
    if let input, let current = self.input, input.sequence != 0, input.sequence < current.sequence {
      return false
    }
    let previousScene = self.input?.metalFrame?.scene
    self.input = input
    guard let metalFrame = input?.metalFrame else {
      return true
    }
    guard let scrolledBy = metalFrame.scrolledBy, let region = metalFrame.scrollRegion else {
      scrollSpring = .init()
      cursorSpring = .init()
      cursorLineSpring = .init()
      return true
    }
    if metalFrame.isJump {
      scrollSpring = .jump(from: -scrolledBy, at: now)
      cursorSpring = .init()
      cursorLineSpring = .init()
    } else if scrolledBy != 0 {
      let limit = region.upperBound - region.lowerBound
      scrollSpring.move(by: -scrolledBy, limit: limit, at: now)
      let scene = metalFrame.scene
      move(\.cursorSpring, from: previousScene?.scrollingCursorY, to: scene.scrollingCursorY, limit: limit, at: now)
      move(\.cursorLineSpring, from: previousScene?.cursorLineY, to: scene.cursorLineY, limit: limit, at: now)
    }
    return true
  }

  /// What was not there before comes in with the text.
  private mutating func move(
    _ spring: WritableKeyPath<Self, GridScrollSpring>,
    from previousY: CGFloat?,
    to y: CGFloat?,
    limit: CGFloat,
    at now: CFTimeInterval,
  ) {
    guard let previousY, let y else {
      self[keyPath: spring] = scrollSpring
      return
    }
    if y != previousY {
      self[keyPath: spring].move(by: previousY - y, limit: limit, at: now)
    }
  }
}
