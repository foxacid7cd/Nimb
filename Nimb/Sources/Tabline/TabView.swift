// SPDX-License-Identifier: MIT

import AppKit
import NimbNeovim

/// A tab in the row below the title bar, with a close button under the pointer.
final class TabView: NSView {
  override var wantsUpdateLayer: Bool {
    true
  }

  let id: References.Tabpage

  weak var tabBarView: TabBarView? = nil

  var label = "" {
    didSet {
      if label != oldValue {
        textField.stringValue = label
        setAccessibilityLabel(label)
      }
    }
  }

  var isSelected = false {
    didSet {
      if isSelected != oldValue {
        renderState()
        setAccessibilityValue(isSelected)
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

  private(set) var isHovered = false {
    didSet {
      if isHovered != oldValue {
        closeButton.isHidden = !isHovered
        needsDisplay = true
        tabBarView?.updateSeparators()
      }
    }
  }

  private let textField = NSTextField(labelWithString: "")
  private let closeButton = NSButton()
  private var trackingArea: NSTrackingArea? = nil

  init(id: References.Tabpage) {
    self.id = id
    super.init(frame: .zero)

    wantsLayer = true
    layer!.cornerRadius = 12

    textField.alignment = .center
    textField.lineBreakMode = .byTruncatingTail
    textField.setContentCompressionResistancePriority(.init(rawValue: 1), for: .horizontal)
    addSubview(textField)
    textField.leading(to: self, offset: 24)
    textField.trailing(to: self, offset: -24)
    textField.centerY(to: self)

    closeButton.isBordered = false
    closeButton.imagePosition = .imageOnly
    closeButton.image = NSImage(systemSymbolName: "xmark.circle.fill", accessibilityDescription: nil)?
      .withSymbolConfiguration(
        .init(pointSize: 14, weight: .regular)
          .applying(.init(paletteColors: [.secondaryLabelColor, .labelColor.withAlphaComponent(0.1)])),
      )
    closeButton.toolTip = "Close tab"
    closeButton.target = self
    closeButton.action = #selector(close)
    closeButton.isHidden = true
    addSubview(closeButton)
    closeButton.leading(to: self, offset: 5)
    closeButton.centerY(to: self)
    closeButton.size(.init(width: 16, height: 16))

    setAccessibilityElement(true)
    setAccessibilityRole(.radioButton)
    setAccessibilitySubrole(.tabButtonSubrole)
    setAccessibilityValue(false)
    setAccessibilityCustomActions([.init(name: "Close Tab", target: self, selector: #selector(close))])

    renderState()
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func updateLayer() {
    let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    let color: NSColor =
      if isSelected {
        .white.withAlphaComponent(isDark ? 0.16 : 0.85)
      } else if isHovered {
        isDark ? .white.withAlphaComponent(0.07) : .black.withAlphaComponent(0.05)
      } else {
        .clear
      }
    layer!.backgroundColor = color.cgColor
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

  override func hitTest(_ point: NSPoint) -> NSView? {
    let view = super.hitTest(point)
    return view === closeButton || view == nil ? view : self
  }

  override func mouseEntered(with _: NSEvent) {
    isHovered = true
  }

  override func mouseExited(with _: NSEvent) {
    isHovered = false
  }

  override func mouseDown(with event: NSEvent) {
    tabBarView?.press(self, with: event)
  }

  override func mouseDragged(with event: NSEvent) {
    tabBarView?.drag(self, with: event)
  }

  override func mouseUp(with _: NSEvent) {
    tabBarView?.release(self)
  }

  override func otherMouseDown(with event: NSEvent) {
    if event.buttonNumber != 2 {
      super.otherMouseDown(with: event)
    }
  }

  override func otherMouseUp(with event: NSEvent) {
    guard event.buttonNumber == 2 else {
      super.otherMouseUp(with: event)
      return
    }
    if bounds.contains(convert(event.locationInWindow, from: nil)) {
      close()
    }
  }

  override func accessibilityPerformPress() -> Bool {
    tabBarView?.select(id)
    return true
  }

  /// For when the tab moved under a pointer that did not.
  func updateHover() {
    guard let window else {
      return
    }
    isHovered = visibleRect.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
  }

  @discardableResult
  @objc private func close() -> Bool {
    tabBarView?.close(id)
    return true
  }

  private func renderState() {
    textField.font = .systemFont(ofSize: 11, weight: isSelected ? .semibold : .regular)
    textField.textColor =
      if isActive {
        .labelColor
      } else {
        isSelected ? .secondaryLabelColor : .tertiaryLabelColor
      }
    needsDisplay = true
  }
}
