// SPDX-License-Identifier: MIT

import SwiftUI

/// The logo as in .github/logo-light.svg, at a moment of its animation: the
/// cursor runs along the word as it is written, then jumps back to dot the i.
struct LogoView: View {
  static let duration: TimeInterval = 2.4

  /// In the coordinates of the SVG, with room for the cursor past the word.
  private static let bounds = CGRect(x: 182, y: 226, width: 1560, height: 572)

  private static let ligature = Path { path in
    path.move(to: .init(x: 318, y: 706))
    path.addLine(to: .init(x: 318, y: 318))
    path.addLine(to: .init(x: 706, y: 706))
    path.addLine(to: .init(x: 706, y: 482))
  }

  private static let m = Path { path in
    path.move(to: .init(x: 868, y: 706))
    path.addLine(to: .init(x: 868, y: 570))
    path.addArc(center: .init(x: 956, y: 570), radius: 88, startAngle: .degrees(180), endAngle: .degrees(360), clockwise: false)
    path.addLine(to: .init(x: 1044, y: 706))
    path.move(to: .init(x: 1044, y: 570))
    path.addArc(center: .init(x: 1132, y: 570), radius: 88, startAngle: .degrees(180), endAngle: .degrees(360), clockwise: false)
    path.addLine(to: .init(x: 1220, y: 706))
  }

  private static let b = Path { path in
    path.move(to: .init(x: 1384, y: 316))
    path.addLine(to: .init(x: 1384, y: 594))
    path.addArc(center: .init(x: 1496, y: 594), radius: 112, startAngle: .degrees(180), endAngle: .degrees(-180), clockwise: true)
  }

  @Environment(\.colorScheme) private var colorScheme

  var time: TimeInterval

  private var ink: Color {
    colorScheme == .dark ? Color(red: 0.957, green: 0.969, blue: 1) : Color(red: 0.078, green: 0.125, blue: 0.247)
  }

  /// Orange in Debug builds, as in their icon.
  private var accent: Color {
    #if DEBUG
      colorScheme == .dark ? Color(red: 1, green: 0.624, blue: 0.263) : Color(red: 0.91, green: 0.459, blue: 0.039)
    #else
      colorScheme == .dark ? Color(red: 0.357, green: 0.906, blue: 0.769) : Color(red: 0.184, green: 0.42, blue: 1)
    #endif
  }

  /// The left edge springs back faster than the right one, which smears the
  /// cursor along its way.
  private var cursor: CGRect {
    let sweep = Self.progress(at: time, from: 0.2, to: 1.3)
    let jump = max(0, time - 1.35)
    let leading = Spring(duration: 0.4, bounce: 0.15).value(target: 1.0, time: jump)
    let trailing = Spring(duration: 0.6, bounce: 0.15).value(target: 1.0, time: jump)
    let sweptX = 286 + 1390 * sweep
    let minX = sweptX + (660 - sweptX) * leading
    let maxX = sweptX + 44 + (752 - sweptX - 44) * trailing
    let maxY = 752 + (390 - 752) * Spring(duration: 0.22, bounce: 0).value(target: 1.0, time: jump)
    return CGRect(x: minX, y: 272, width: maxX - minX, height: maxY - 272)
  }

  var body: some View {
    Canvas { context, size in
      let scale = size.width / Self.bounds.width
      context.scaleBy(x: scale, y: scale)
      context.translateBy(x: -Self.bounds.minX, y: -Self.bounds.minY)

      let strokes: [(path: Path, width: CGFloat, start: TimeInterval, end: TimeInterval)] = [
        (Self.ligature, 92, 0.25, 0.8),
        (Self.m, 88, 0.7, 1.1),
        (Self.b, 88, 0.95, 1.4),
      ]
      for stroke in strokes {
        let progress = Self.progress(at: time, from: stroke.start, to: stroke.end)
        if progress > 0 {
          context.stroke(
            stroke.path.trimmedPath(from: 0, to: progress),
            with: .color(ink),
            style: .init(lineWidth: stroke.width, lineCap: .round, lineJoin: .round),
          )
        }
      }

      context.opacity = Self.progress(at: time, from: 0, to: 0.2)
      context.fill(
        Path(roundedRect: cursor, cornerRadius: min(cursor.width, cursor.height) / 2, style: .circular),
        with: .color(accent),
      )
    }
    .aspectRatio(Self.bounds.width / Self.bounds.height, contentMode: .fit)
    .accessibilityElement()
    .accessibilityLabel("Nimb")
    .accessibilityAddTraits(.isImage)
  }

  static func progress(at time: TimeInterval, from start: TimeInterval, to end: TimeInterval) -> CGFloat {
    let fraction = min(1, max(0, (time - start) / (end - start)))
    return fraction * fraction * (3 - 2 * fraction)
  }
}
