// SPDX-License-Identifier: MIT

import AppKit
import NimbCore

public struct Color: Sendable, Hashable {
  public static let black = Color(rgb: 0)
  public static let clear = Color(rgb: 0, alpha: 0)

  public var rgb: Int
  public var alpha: Double = 1

  public var appKit: NSColor {
    NSColor(deviceRed: red, green: green, blue: blue, alpha: alpha)
  }

  public var cg: CGColor {
    appKit.cgColor
  }

  public var red: Double {
    Double((rgb >> 16) & 0xFF) / 255
  }

  public var green: Double {
    Double((rgb >> 8) & 0xFF) / 255
  }

  public var blue: Double {
    Double(rgb & 0xFF) / 255
  }

  public init(
    rgb: Int,
    alpha: Double = 1,
  ) {
    self.rgb = rgb
    self.alpha = alpha
  }

  public func with(alpha: Double) -> Color {
    var copy = self
    copy.alpha = alpha
    return copy
  }

  public func luminance(over base: Color) -> Double {
    func composite(_ component: KeyPath<Color, Double>) -> Double {
      self[keyPath: component] * alpha + base[keyPath: component] * (1 - alpha)
    }
    return 0.2126 * composite(\.red) + 0.7152 * composite(\.green) + 0.0722 * composite(\.blue)
  }

  /// Halfway to `other`, keeping this colour's alpha.
  func halfway(to other: Color) -> Color {
    func component(_ shift: Int) -> Int {
      ((((rgb >> shift) & 0xFF) + ((other.rgb >> shift) & 0xFF) + 1) / 2) << shift
    }
    return .init(rgb: component(16) | component(8) | component(0), alpha: alpha)
  }
}
