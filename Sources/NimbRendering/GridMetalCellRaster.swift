// SPDX-License-Identifier: MIT

import CoreGraphics
import NimbState

enum GridMetalCellRaster {
  /// Past the last Unicode scalar: a cell of undercurl starting low, and one starting high.
  static let undercurls: [UInt32] = [0x110000, 0x110001]

  /// Stroke weights in left, up, right, down order. Three denotes a double line.
  private static let boxWeights: [UInt16] = [
    0x1010, 0x2020, 0x0101, 0x0202, 0x1010, 0x2020, 0x0101, 0x0202,
    0x1010, 0x2020, 0x0101, 0x0202, 0x0011, 0x0021, 0x0012, 0x0022,
    0x1001, 0x2001, 0x1002, 0x2002, 0x0110, 0x0120, 0x0210, 0x0220,
    0x1100, 0x2100, 0x1200, 0x2200, 0x0111, 0x0121, 0x0211, 0x0112,
    0x0212, 0x0221, 0x0122, 0x0222, 0x1101, 0x2101, 0x1201, 0x1102,
    0x1202, 0x2201, 0x2102, 0x2202, 0x1011, 0x2011, 0x1021, 0x2021,
    0x1012, 0x2012, 0x1022, 0x2022, 0x1110, 0x2110, 0x1120, 0x2120,
    0x1210, 0x2210, 0x1220, 0x2220, 0x1111, 0x2111, 0x1121, 0x2121,
    0x1211, 0x1112, 0x1212, 0x2211, 0x1221, 0x2112, 0x1122, 0x2221,
    0x2122, 0x2212, 0x1222, 0x2222, 0x1010, 0x2020, 0x0101, 0x0202,
    0x3030, 0x0303, 0x0031, 0x0013, 0x0033, 0x3001, 0x1003, 0x3003,
    0x0130, 0x0310, 0x0330, 0x3100, 0x1300, 0x3300, 0x0131, 0x0313,
    0x0333, 0x3101, 0x1303, 0x3303, 0x3031, 0x1013, 0x3033, 0x3130,
    0x1310, 0x3330, 0x3131, 0x1313, 0x3333, 0x0011, 0x1001, 0x1100,
    0x0110, 0x0000, 0x0000, 0x0000, 0x1000, 0x0100, 0x0010, 0x0001,
    0x2000, 0x0200, 0x0020, 0x0002, 0x1020, 0x0102, 0x2010, 0x0201,
  ]

  private static let quadrants = [
    0b0100, 0b1000, 0b0001, 0b1101, 0b1001, 0b0111, 0b1011, 0b0010, 0b0110, 0b1110,
  ]

  static func draw(_ scalar: UInt32, width: Int, height: Int, scale: CGFloat, in context: CGContext) {
    context.setFillColor(gray: 1, alpha: 1)
    context.setStrokeColor(gray: 1, alpha: 1)
    let size = CGSize(width: width, height: height)
    switch scalar {
    case 0x2500 ... 0x257F:
      drawBox(scalar, size: size, scale: scale, in: context)
    case 0x2580 ... 0x259F:
      drawBlock(scalar, size: size, scale: scale, in: context)
    case undercurls[0],
         undercurls[1]:
      drawUndercurl(startsHigh: scalar == undercurls[1], size: size, scale: scale, in: context)
    default:
      drawPowerline(scalar, size: size, scale: scale, in: context)
    }
  }

  private static func drawBlock(_ scalar: UInt32, size: CGSize, scale: CGFloat, in context: CGContext) {
    let w = size.width
    let h = size.height
    func fill(_ x0: CGFloat, _ y0: CGFloat, _ x1: CGFloat, _ y1: CGFloat) {
      context.fill(CGRect(
        x: (w * x0).rounded(),
        y: (h * y0).rounded(),
        width: (w * x1).rounded() - (w * x0).rounded(),
        height: (h * y1).rounded() - (h * y0).rounded(),
      ))
    }
    switch scalar {
    case 0x2580:
      fill(0, 0, 1, 0.5)

    case 0x2581 ... 0x2588:
      fill(0, CGFloat(0x2588 - scalar) / 8, 1, 1)

    case 0x2589 ... 0x258F:
      fill(0, 0, CGFloat(0x2590 - scalar) / 8, 1)

    case 0x2590:
      fill(0.5, 0, 1, 1)

    case 0x2591 ... 0x2593:
      let density = Int(scalar - 0x2590)
      guard w >= 2, h >= 2 else {
        context.setFillColor(gray: CGFloat(density) / 4, alpha: 1)
        fill(0, 0, 1, 1)
        return
      }
      let pattern = [0, 2, 3, 1]
      let period = 4 * scale
      let columns = 2 * max(1, Int((w / period).rounded()))
      let rows = 2 * max(1, Int((h / period).rounded()))
      for row in 0 ..< rows {
        for column in 0 ..< columns where pattern[row % 2 * 2 + column % 2] < density {
          fill(
            CGFloat(column) / CGFloat(columns),
            CGFloat(row) / CGFloat(rows),
            CGFloat(column + 1) / CGFloat(columns),
            CGFloat(row + 1) / CGFloat(rows),
          )
        }
      }

    case 0x2594:
      fill(0, 0, 1, 0.125)

    case 0x2595:
      fill(0.875, 0, 1, 1)

    default:
      let mask = quadrants[Int(scalar - 0x2596)]
      for quadrant in 0 ..< 4 where mask & (1 << quadrant) != 0 {
        let x = CGFloat(quadrant % 2) / 2
        let y = CGFloat(quadrant / 2) / 2
        fill(x, y, x + 0.5, y + 0.5)
      }
    }
  }

  private static func drawBox(_ scalar: UInt32, size: CGSize, scale: CGFloat, in context: CGContext) {
    let w = size.width
    let h = size.height
    let light = lightStroke(cellWidth: min(w, h), scale: scale)
    let heavy = (light * 1.65).rounded()
    let packed = boxWeights[Int(scalar - 0x2500)]
    let weights = (0 ..< 4).map { Int((packed >> ((3 - $0) * 4)) & 0xF) }
    let center = CGPoint(x: (w / 2).rounded(.down), y: (h / 2).rounded(.down))
    let edge = [
      CGPoint(x: 0, y: center.y), CGPoint(x: center.x, y: 0),
      CGPoint(x: w, y: center.y), CGPoint(x: center.x, y: h),
    ]

    switch scalar {
    case 0x2504 ... 0x250B,
         0x254C ... 0x254F:
      let count = scalar >= 0x254C ? 2 : scalar >= 0x2508 ? 4 : 3
      let horizontal = weights[0] != 0
      let length = horizontal ? w : h
      let thickness = weights[horizontal ? 0 : 1] == 2 ? heavy : light
      for index in 0 ..< count {
        let start = (CGFloat(index) + 0.2) * length / CGFloat(count)
        let end = (CGFloat(index) + 0.8) * length / CGFloat(count)
        let a = horizontal ? CGPoint(x: start, y: center.y) : CGPoint(x: center.x, y: start)
        let b = horizontal ? CGPoint(x: end, y: center.y) : CGPoint(x: center.x, y: end)
        fillStroke(from: a, to: b, thickness: thickness, horizontal: horizontal, in: context)
      }

    case 0x256D ... 0x2570:
      let horizontal = weights[0] != 0 ? 0 : 2
      let vertical = weights[1] != 0 ? 1 : 3
      let strokeCenter = CGPoint(
        x: (center.x - light / 2).rounded(.down) + light / 2,
        y: (center.y - light / 2).rounded(.down) + light / 2,
      )
      let x = strokeCenter.x + (horizontal == 0 ? -1 : 1) * min(w, h) / 3
      let y = strokeCenter.y + (vertical == 1 ? -1 : 1) * min(w, h) / 3
      let path = CGMutablePath()
      path.move(to: .init(x: edge[horizontal].x, y: strokeCenter.y))
      path.addLine(to: .init(x: x, y: strokeCenter.y))
      path.addQuadCurve(to: .init(x: strokeCenter.x, y: y), control: strokeCenter)
      path.addLine(to: .init(x: strokeCenter.x, y: edge[vertical].y))
      context.setLineWidth(light)
      context.addPath(path)
      context.strokePath()

    case 0x2571 ... 0x2573:
      context.setLineWidth(light)
      if scalar != 0x2572 {
        context.strokeLineSegments(between: [.init(x: w, y: 0), .init(x: 0, y: h)])
      }
      if scalar != 0x2571 {
        context.strokeLineSegments(between: [.zero, .init(x: w, y: h)])
      }

    default:
      let directions = weights.indices.filter { weights[$0] != 0 }
      let gap = (light * 1.25).rounded()
      if
        directions.count == 2, let first = directions.first, let last = directions.last,
        first % 2 != last % 2, weights[first] == 3, weights[last] == 3
      {
        let horizontal = first.isMultiple(of: 2) ? first : last
        let vertical = first.isMultiple(of: 2) ? last : first
        let xSign: CGFloat = horizontal == 0 ? -1 : 1
        let ySign: CGFloat = vertical == 1 ? -1 : 1
        for lane in [-gap, gap] {
          let joint = CGPoint(x: center.x + lane * xSign, y: center.y + lane * ySign)
          fillStroke(
            from: .init(x: edge[horizontal].x, y: joint.y),
            to: .init(x: strokeEnd(at: joint.x, thickness: light, direction: horizontal), y: joint.y),
            thickness: light,
            horizontal: true,
            in: context,
          )
          fillStroke(
            from: .init(x: joint.x, y: edge[vertical].y),
            to: .init(x: joint.x, y: strokeEnd(at: joint.y, thickness: light, direction: vertical)),
            thickness: light,
            horizontal: false,
            in: context,
          )
        }
        return
      }
      for direction in directions {
        let weight = weights[direction]
        let horizontal = direction.isMultiple(of: 2)
        let opposite = weights[(direction + 2) % 4]
        let transverse = max(weights[(direction + 1) % 4], weights[(direction + 3) % 4])
        let thickness = weight == 2 ? heavy : light
        let axisCenter = horizontal ? center.x : center.y
        var end = axisCenter
        if transverse == 3, opposite != weight {
          let lane = axisCenter + (direction < 2 ? -gap : gap)
          end = strokeEnd(at: lane, thickness: light, direction: direction)
        } else if transverse == 1 || transverse == 2 {
          end = strokeEnd(at: axisCenter, thickness: transverse == 2 ? heavy : light, direction: direction)
        }
        for lane in weight == 3 ? [-gap, gap] : [0] {
          let a = horizontal ? CGPoint(x: edge[direction].x, y: center.y + lane)
            : CGPoint(x: center.x + lane, y: edge[direction].y)
          let b = horizontal ? CGPoint(x: end, y: a.y) : CGPoint(x: a.x, y: end)
          fillStroke(from: a, to: b, thickness: thickness, horizontal: horizontal, in: context)
        }
      }
    }
  }

  private static func lightStroke(cellWidth: CGFloat, scale: CGFloat) -> CGFloat {
    max(1, max(1.5 * scale, cellWidth / 7).rounded())
  }

  private static func strokeEnd(at center: CGFloat, thickness: CGFloat, direction: Int) -> CGFloat {
    let leadingEdge = (center - thickness / 2).rounded(.down)
    return direction < 2 ? leadingEdge + thickness : leadingEdge
  }

  private static func fillStroke(
    from a: CGPoint,
    to b: CGPoint,
    thickness: CGFloat,
    horizontal: Bool,
    in context: CGContext,
  ) {
    if horizontal {
      let x = min(a.x, b.x).rounded()
      let y = (a.y - thickness / 2).rounded(.down)
      context.fill(CGRect(x: x, y: y, width: max(a.x, b.x).rounded() - x, height: thickness))
    } else {
      let x = (a.x - thickness / 2).rounded(.down)
      let y = min(a.y, b.y).rounded()
      context.fill(CGRect(x: x, y: y, width: thickness, height: max(a.y, b.y).rounded() - y))
    }
  }

  private static func drawUndercurl(startsHigh: Bool, size: CGSize, scale: CGFloat, in context: CGContext) {
    let layout = DecorationLayout(scale: scale)
    let range = layout.undercurlRange
    let steps = DecorationLayout.undercurlStepsPerCell
    // A step past both edges, so the line runs on into the neighboring cells.
    let points = (-1 ... steps + 1).map { index in
      let isHigh = index.isMultiple(of: 2) == startsHigh
      return CGPoint(
        x: CGFloat(index) * size.width / CGFloat(steps),
        y: size.height - (isHigh ? range.upperBound : range.lowerBound) * layout.scale,
      )
    }
    context.setLineWidth(layout.thickness * layout.scale)
    context.setLineJoin(.round)
    context.addLines(between: points)
    context.strokePath()
  }

  private static func drawPowerline(_ scalar: UInt32, size: CGSize, scale: CGFloat, in context: CGContext) {
    let w = size.width
    let h = size.height
    if scalar & 2 != 0 {
      context.translateBy(x: w, y: 0)
      context.scaleBy(x: -1, y: 1)
    }
    let outline = scalar & 1 != 0
    let lineWidth = lightStroke(cellWidth: w, scale: scale)
    let tip = outline ? w - lineWidth / 2 : w
    let path = CGMutablePath()
    path.move(to: .zero)
    if scalar < 0xE0B4 {
      path.addLine(to: CGPoint(x: tip, y: h / 2))
      path.addLine(to: CGPoint(x: 0, y: h))
    } else {
      path.addCurve(
        to: CGPoint(x: 0, y: h),
        control1: CGPoint(x: tip * 4 / 3, y: 0),
        control2: CGPoint(x: tip * 4 / 3, y: h),
      )
    }
    context.addPath(path)
    if outline {
      context.setLineWidth(lineWidth)
      context.strokePath()
    } else {
      context.fillPath()
    }
  }
}
