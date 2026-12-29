// SPDX-License-Identifier: MIT

import AppKit
import NimbState

/// Rows of Neovim's text in the font of the grid.
final class PanelTextView: NSView {
  override var isFlipped: Bool {
    true
  }

  private var lines = [NSAttributedString]()
  private var rowHeight: CGFloat = 0
  private var strokes: (font: Font, foreground: Color, background: Color)? = nil

  var fittingTextSize: CGSize {
    .init(
      width: lines.map { $0.size().width }.max()?.rounded(.up) ?? 0,
      height: CGFloat(lines.count) * rowHeight,
    )
  }

  override func draw(_: NSRect) {
    if let strokes {
      setStrokes(of: strokes.font, foreground: strokes.foreground, background: strokes.background)
    }
    for (index, line) in lines.enumerated() {
      let y = CGFloat(index) * rowHeight + (rowHeight - line.size().height) / 2
      line.draw(at: .init(x: 0, y: y))
    }
  }

  private static func attributes(
    of highlightID: Highlight.ID,
    font: Font,
    appearance: Appearance,
  )
  -> [NSAttributedString.Key: Any] {
    var attributes: [NSAttributedString.Key: Any] = [
      .font: font.appKit(isBold: appearance.isBold(for: highlightID), isItalic: appearance.isItalic(for: highlightID)),
      .foregroundColor: appearance.foregroundColor(for: highlightID).appKit,
      .kern: font.letterSpacing,
    ]
    let background = appearance.backgroundColor(for: highlightID)
    if background.alpha > 0 {
      attributes[.backgroundColor] = background.appKit
    }
    let decorations = appearance.decorations(for: highlightID)
    if decorations.isUnderline || decorations.isUndercurl {
      attributes[.underlineStyle] = NSUnderlineStyle.single.rawValue
      attributes[.underlineColor] = appearance.specialColor(for: highlightID).appKit
    }
    if decorations.isStrikethrough {
      attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue
    }
    return attributes
  }

  func show(_ rows: [[PanelRun]], state: State) {
    let appearance = state.appearance.overPanel
    lines = rows.map { runs in
      let line = NSMutableAttributedString()
      for run in runs {
        line.append(.init(string: run.text, attributes: Self.attributes(of: run.highlightID, font: state.font, appearance: appearance)))
      }
      return line
    }
    rowHeight = state.font.cellHeight
    strokes = (state.font, appearance.foregroundColor(for: .normalFloat), state.appearance.panelBackgroundColor)
    setAccessibilityElement(true)
    setAccessibilityRole(.staticText)
    setAccessibilityValue(lines.map(\.string).joined(separator: "\n"))
    needsDisplay = true
  }
}

extension NSView {
  /// Picks the stroke weight of the text this view draws next.
  func setStrokes(of font: Font, foreground: Color, background: Color) {
    let isThin = font.thinStrokes.applies(
      to: foreground,
      on: background,
      over: background,
      scale: window?.backingScaleFactor ?? 1,
    )
    NSGraphicsContext.current?.cgContext.setShouldSmoothFonts(!isThin)
  }
}
