// SPDX-License-Identifier: MIT

import CoreGraphics
import NimbCore
import NimbState

/// What a grid is drawn from, taken whole so it can be built off the main thread.
public struct GridDrawSnapshot: Sendable {
  public var size: IntegerSize
  public var drawRuns: GridDrawRuns
  public var upsideDownTransform: CGAffineTransform
  public var font: Font
  public var appearance: Appearance
  public var cursorBlinkingPhase: Bool
  public var isBusy: Bool
  public var isWindowKey: Bool
  /// The rows that scroll smoothly, or nil for none.
  public var scrollRows: Range<Int>? = nil

  public init(
    size: IntegerSize,
    drawRuns: GridDrawRuns,
    upsideDownTransform: CGAffineTransform,
    font: Font,
    appearance: Appearance,
    cursorBlinkingPhase: Bool,
    isBusy: Bool,
    isWindowKey: Bool,
    scrollRows: Range<Int>? = nil,
  ) {
    self.size = size
    self.drawRuns = drawRuns
    self.upsideDownTransform = upsideDownTransform
    self.font = font
    self.appearance = appearance
    self.cursorBlinkingPhase = cursorBlinkingPhase
    self.isBusy = isBusy
    self.isWindowKey = isWindowKey
    self.scrollRows = scrollRows
  }
}
