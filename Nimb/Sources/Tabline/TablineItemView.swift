// SPDX-License-Identifier: MIT

import AppKit
import NimbCore
import NimbState
import UniformTypeIdentifiers

/// The current buffer in the title bar: its file icon and name with a chevron,
/// on a rounded highlight that follows the pointer and stays while its list is open.
final class TablineItemView: NSView {
  override var wantsUpdateLayer: Bool {
    true
  }

  var buffer: Buffer? = nil {
    didSet {
      if buffer != oldValue {
        renderName()
      }
    }
  }

  var isSelected = false {
    didSet {
      if isSelected != oldValue {
        renderState()
      }
    }
  }

  var isActive = true {
    didSet {
      if isActive != oldValue {
        renderState()
      }
    }
  }

  var clicked: (() -> Void)? = nil

  private let iconView = NSImageView()
  private let textField = NSTextField(labelWithString: "")
  private let chevronView = NSImageView()
  private var trackingArea: NSTrackingArea? = nil
  private var isMouseInside = false
  private var isPressed = false

  init() {
    super.init(frame: .zero)

    wantsLayer = true
    layer!.cornerRadius = 6
    layer!.cornerCurve = .continuous

    textField.font = .systemFont(ofSize: 12)
    textField.lineBreakMode = .byTruncatingMiddle
    textField.setContentCompressionResistancePriority(.init(rawValue: 700), for: .horizontal)

    iconView.imageScaling = .scaleProportionallyUpOrDown

    chevronView.image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: "Buffers")?
      .withSymbolConfiguration(.init(pointSize: 8, weight: .bold))
    chevronView.setContentCompressionResistancePriority(.required, for: .horizontal)

    addSubview(iconView)
    iconView.leading(to: self, offset: 7)
    iconView.centerY(to: self)
    iconView.size(.init(width: 16, height: 16))

    addSubview(textField)
    textField.leadingToTrailing(of: iconView, offset: 5)
    textField.centerY(to: self)

    addSubview(chevronView)
    chevronView.leadingToTrailing(of: textField, offset: 5)
    chevronView.trailing(to: self, offset: -8)
    chevronView.centerY(to: self, offset: 1)

    height(24)
    width(max: 260)

    renderName()
    renderState()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func updateLayer() {
    let alpha: CGFloat =
      if isSelected {
        isActive ? 0.14 : 0.08
      } else if isPressed {
        0.1
      } else if isMouseInside {
        0.06
      } else {
        0
      }
    layer!.backgroundColor = NSColor.labelColor.withAlphaComponent(alpha).cgColor
  }

  override func updateTrackingAreas() {
    super.updateTrackingAreas()
    if let trackingArea {
      removeTrackingArea(trackingArea)
    }
    trackingArea = .init(
      rect: bounds,
      options: [.inVisibleRect, .activeAlways, .mouseEnteredAndExited],
      owner: self,
      userInfo: nil,
    )
    addTrackingArea(trackingArea!)
  }

  override func mouseEntered(with _: NSEvent) {
    isMouseInside = true
    renderState()
  }

  override func mouseExited(with _: NSEvent) {
    isMouseInside = false
    renderState()
  }

  /// Takes every press inside the item, so none lands on the label or icon.
  override func hitTest(_ point: NSPoint) -> NSView? {
    let localPoint = superview.map { convert(point, from: $0) } ?? point
    return bounds.contains(localPoint) ? self : nil
  }

  override func mouseDown(with _: NSEvent) {
    setPressed(true)
  }

  override func mouseDragged(with event: NSEvent) {
    setPressed(contains(event))
  }

  override func mouseUp(with event: NSEvent) {
    let wasPressed = isPressed
    setPressed(false)
    if wasPressed, contains(event) {
      clicked?()
    }
  }

  static func icon(forBufferName name: String) -> NSImage {
    if name.hasPrefix("term://") {
      return NSImage(systemSymbolName: "apple.terminal", accessibilityDescription: nil)
        ?? NSWorkspace.shared.icon(for: .unixExecutable)
    }
    let pathExtension = (name as NSString).pathExtension
    let type = UTType(filenameExtension: pathExtension) ?? .plainText
    return NSWorkspace.shared.icon(for: type.conforms(to: .data) ? type : .plainText)
  }

  private func renderName() {
    textField.stringValue = buffer?.displayName ?? ""
    toolTip = buffer.flatMap { $0.name.isEmpty ? nil : $0.name }
    iconView.image = Self.icon(forBufferName: buffer?.name ?? "")
  }

  private func renderState() {
    textField.textColor = isActive ? .labelColor : .tertiaryLabelColor
    chevronView.contentTintColor = isActive ? .secondaryLabelColor : .tertiaryLabelColor
    iconView.alphaValue = isActive ? 1 : 0.6
    needsDisplay = true
  }

  private func contains(_ event: NSEvent) -> Bool {
    bounds.contains(convert(event.locationInWindow, from: nil))
  }

  private func setPressed(_ isPressed: Bool) {
    guard isPressed != self.isPressed else {
      return
    }
    self.isPressed = isPressed
    renderState()
  }
}
