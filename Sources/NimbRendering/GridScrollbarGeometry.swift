// SPDX-License-Identifier: MIT

import CoreGraphics

/// Maps a window's lines onto a document that scrolls behind its text.
public struct GridScrollbarGeometry: Equatable, Sendable {
  /// A document much taller than this loses precision in its coordinates.
  private static let maximumScrollableHeight: CGFloat = 1_000_000

  /// The rows between the margins, in the grid view's coordinates.
  public var track: CGRect
  public var lineHeight: CGFloat
  public var scrollableLineCount: Int
  public var topLine: Int

  public var documentHeight: CGFloat {
    track.height + CGFloat(scrollableLineCount) * lineHeight
  }

  public var offset: CGFloat {
    CGFloat(min(max(topLine, 0), scrollableLineCount)) * lineHeight
  }

  public init?(
    bounds: CGRect,
    gridRows: Int,
    cellHeight: CGFloat,
    topMarginRows: Int,
    bottomMarginRows: Int,
    lineCount: Int,
    topLine: Int,
  ) {
    let topInset = CGFloat(topMarginRows) * cellHeight
    let bottomInset = CGFloat(bottomMarginRows) * cellHeight
    let track = CGRect(
      x: bounds.minX,
      y: bounds.minY + bottomInset,
      width: bounds.width,
      height: bounds.height - topInset - bottomInset,
    )
    let scrollableLineCount = lineCount - max(gridRows - topMarginRows - bottomMarginRows, 1)
    guard track.height > 0, cellHeight > 0, scrollableLineCount > 0 else {
      return nil
    }

    self.track = track
    lineHeight = min(cellHeight, Self.maximumScrollableHeight / CGFloat(scrollableLineCount))
    self.scrollableLineCount = scrollableLineCount
    self.topLine = topLine
  }

  public func topLine(atOffset offset: CGFloat) -> Int {
    min(max(Int((offset / lineHeight).rounded()), 0), scrollableLineCount)
  }
}
