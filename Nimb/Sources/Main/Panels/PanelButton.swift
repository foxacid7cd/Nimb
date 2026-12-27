// SPDX-License-Identifier: MIT

import AppKit

/// A button that names the key that does the same, and leaves the keyboard to Neovim.
final class PanelButton: NSButton {
  private static let keyCapHeight: CGFloat = 16

  override var acceptsFirstResponder: Bool {
    false
  }

  override var isFlipped: Bool {
    true
  }

  var onClick: (() -> Void)? = nil

  private let label: String
  private let key: String
  private let isProminent: Bool

  var fittingWidth: CGFloat {
    labelText.size().width.rounded(.up) + 8 + keyCapWidth + 24
  }

  private var labelText: NSAttributedString {
    .init(string: label, attributes: [
      .font: NSFont.systemFont(ofSize: 13, weight: isProminent ? .semibold : .medium),
      .foregroundColor: isProminent ? NSColor.white : .labelColor,
    ])
  }

  private var keyText: NSAttributedString {
    .init(string: key, attributes: [
      .font: NSFont.systemFont(ofSize: 10, weight: .semibold),
      .foregroundColor: isProminent ? NSColor.white : .secondaryLabelColor,
    ])
  }

  private var keyCapWidth: CGFloat {
    max(Self.keyCapHeight, keyText.size().width.rounded(.up) + 8)
  }

  init(label: String, key: String, isProminent: Bool) {
    self.label = label
    self.key = key
    self.isProminent = isProminent
    super.init(frame: .zero)
    title = label
    isBordered = false
    refusesFirstResponder = true
    target = self
    action = #selector(click)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func acceptsFirstMouse(for _: NSEvent?) -> Bool {
    true
  }

  override func draw(_: NSRect) {
    let fill: NSColor = isProminent ? .controlAccentColor : .labelColor.withAlphaComponent(0.1)
    (isHighlighted ? fill.withSystemEffect(.pressed) : fill).setFill()
    NSBezierPath(roundedRect: bounds, xRadius: 8, yRadius: 8).fill()

    let labelText = labelText
    let keyText = keyText
    let labelSize = labelText.size()
    let keySize = keyText.size()
    let keyCapWidth = keyCapWidth
    let minX = (bounds.width - labelSize.width - 8 - keyCapWidth) / 2
    labelText.draw(at: .init(x: minX, y: bounds.midY - labelSize.height / 2))

    let keyCap = CGRect(
      x: minX + labelSize.width + 8,
      y: bounds.midY - Self.keyCapHeight / 2,
      width: keyCapWidth,
      height: Self.keyCapHeight,
    )
    (isProminent ? NSColor.white.withAlphaComponent(0.22) : .labelColor.withAlphaComponent(0.1)).setFill()
    NSBezierPath(roundedRect: keyCap, xRadius: 4, yRadius: 4).fill()
    keyText.draw(at: .init(x: keyCap.midX - keySize.width / 2, y: keyCap.midY - keySize.height / 2))
  }

  @objc private func click() {
    onClick?()
  }
}
