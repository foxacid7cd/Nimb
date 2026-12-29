// SPDX-License-Identifier: MIT

import CoreGraphics

/// Where text goes without the weight macOS adds to it when it smooths it.
public enum ThinStrokes: String, CaseIterable, Sendable {
  case never
  case retina
  case darkBackgrounds
  case retinaDarkBackgrounds
  case always

  /// `base` is what shows through a translucent background.
  public func applies(to foreground: Color, on background: Color, over base: Color, scale: CGFloat) -> Bool {
    let isRetina = scale > 1
    var isDark: Bool {
      background.luminance(over: base) < foreground.luminance(over: base)
    }
    return switch self {
    case .never: false
    case .retina: isRetina
    case .darkBackgrounds: isDark
    case .retinaDarkBackgrounds: isRetina && isDark
    case .always: true
    }
  }
}
