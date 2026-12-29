// SPDX-License-Identifier: MIT

import CoreGraphics

/// Where both renderers draw a run's decorations: on whole device pixels, one pixel thick.
public struct DecorationLayout: Sendable {
  public static let undercurlStepsPerCell = 3

  public let scale: CGFloat

  public var thickness: CGFloat {
    1 / scale
  }

  /// The centers of an undercurl's low and high points, from the bottom of the cell.
  public var undercurlRange: ClosedRange<CGFloat> {
    let low = snapped(0.5) + thickness / 2
    return low ... low + 3
  }

  public init(scale: CGFloat) {
    self.scale = max(scale, 1)
  }

  public func snapped(_ value: CGFloat) -> CGFloat {
    (value * scale).rounded() / scale
  }

  /// Everything but the undercurl, which is not made of rectangles.
  public func lineRects(for decorations: Highlight.Decorations, in rect: CGRect) -> [CGRect] {
    let minX = snapped(rect.minX)
    let maxX = snapped(rect.maxX)
    let underlineY = rect.minY + 0.5
    var rects = [CGRect]()

    func appendLine(y: CGFloat, dash: CGFloat? = nil) {
      let y = snapped(y)
      guard let dash else {
        rects.append(.init(x: minX, y: y, width: maxX - minX, height: thickness))
        return
      }
      for x in stride(from: minX, to: maxX, by: dash * 2) {
        rects.append(.init(x: x, y: y, width: min(dash, maxX - x), height: thickness))
      }
    }

    if decorations.isStrikethrough {
      appendLine(y: rect.midY - thickness / 2)
    }
    if decorations.isOverline {
      appendLine(y: rect.maxY - 0.5 - thickness)
    }
    if decorations.isUnderline {
      appendLine(y: underlineY)
    } else if decorations.isUnderdashed {
      appendLine(y: underlineY, dash: 2)
    } else if decorations.isUnderdotted {
      appendLine(y: underlineY, dash: 1)
    } else if decorations.isUnderdouble {
      appendLine(y: underlineY)
      appendLine(y: underlineY + 3)
    }
    return rects
  }
}
