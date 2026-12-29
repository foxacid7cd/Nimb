// SPDX-License-Identifier: MIT

import AppKit
import NimbState

/// The completions there is room for, below the command line.
final class CompletionsView: NSView {
  override var isFlipped: Bool {
    true
  }

  private var completions: CommandLinePanel.Completions? = nil
  private var state: State? = nil

  override func draw(_: NSRect) {
    guard let completions, let state else {
      return
    }
    let appearance = state.appearance
    let style = NSMutableParagraphStyle()
    style.lineBreakMode = .byTruncatingTail
    for (offset, item) in completions.items.enumerated() {
      let isSelected = completions.firstIndex + offset == completions.selectedIndex
      let row = CGRect(
        x: 0,
        y: CGFloat(offset) * PanelMetrics.completionHeight,
        width: bounds.width,
        height: PanelMetrics.completionHeight,
      )
      if isSelected {
        appearance.backgroundColor(for: .pmenuSel).with(alpha: 1).appKit.setFill()
        NSBezierPath(roundedRect: row, xRadius: 7, yRadius: 7).fill()
      }
      let foreground = appearance.foregroundColor(for: isSelected ? .pmenuSel : .normalFloat)
      setStrokes(
        of: state.font,
        foreground: foreground,
        background: isSelected ? appearance.backgroundColor(for: .pmenuSel).with(alpha: 1) : appearance.panelBackgroundColor,
      )
      let line = NSAttributedString(string: item, attributes: [
        .font: state.font.appKit(isBold: isSelected && appearance.isBold(for: .pmenuSel)),
        .foregroundColor: foreground.appKit,
        .paragraphStyle: style,
      ])
      let height = line.size().height
      line.draw(in: .init(x: 10, y: row.midY - height / 2, width: row.width - 20, height: height))
    }
  }

  func show(_ completions: CommandLinePanel.Completions?, state: State) {
    self.completions = completions
    self.state = state
    setAccessibilityElement(completions != nil)
    setAccessibilityRole(.staticText)
    setAccessibilityLabel("Completions")
    setAccessibilityValue(completions?.selectedIndex.map { completions!.items[$0 - completions!.firstIndex] })
    needsDisplay = true
  }
}
