// SPDX-License-Identifier: MIT

import AppKit
import NimbCore
import NimbState
import UniformTypeIdentifiers

/// The current buffer in the middle of the title bar. A click opens the buffer
/// list, and for a file the icon drags it and Command-click shows its path.
final class TablineItemView: NSView {
  override var wantsUpdateLayer: Bool {
    true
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

  private(set) var buffer: Buffer? = nil

  private var documentURL: URL? = nil
  private let iconView = NSImageView()
  private let nameTextField = NSTextField(labelWithString: "")
  private let folderTextField = NSTextField(labelWithString: "")
  private let chevronView = NSImageView()
  private var trackingArea: NSTrackingArea? = nil
  private var isMouseInside = false
  private var isPressed = false
  private var pressEvent: NSEvent? = nil

  init() {
    super.init(frame: .zero)

    wantsLayer = true
    layer!.cornerRadius = 6
    layer!.cornerCurve = .continuous

    iconView.imageScaling = .scaleProportionallyUpOrDown
    iconView.size(.init(width: 16, height: 16))

    nameTextField.font = .systemFont(ofSize: 13, weight: .semibold)
    nameTextField.lineBreakMode = .byTruncatingMiddle
    nameTextField.setContentCompressionResistancePriority(.init(rawValue: 400), for: .horizontal)

    folderTextField.font = .systemFont(ofSize: 12)
    folderTextField.lineBreakMode = .byTruncatingTail
    folderTextField.setContentCompressionResistancePriority(.init(rawValue: 300), for: .horizontal)

    chevronView.image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)?
      .withSymbolConfiguration(.init(pointSize: 8, weight: .bold))
    chevronView.setContentCompressionResistancePriority(.required, for: .horizontal)

    let stackView = NSStackView(views: [iconView, nameTextField, folderTextField, chevronView])
    stackView.orientation = .horizontal
    stackView.alignment = .centerY
    stackView.spacing = 6
    addSubview(stackView)
    stackView.leading(to: self, offset: 8)
    stackView.trailing(to: self, offset: -8)
    stackView.centerY(to: self)

    height(24)

    setAccessibilityElement(true)
    setAccessibilityRole(.popUpButton)
    setAccessibilityHelp("Shows the open buffers")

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
        0.12
      } else if isMouseInside {
        0.08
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
    needsDisplay = true
  }

  override func mouseExited(with _: NSEvent) {
    isMouseInside = false
    needsDisplay = true
  }

  /// Takes every press inside the item, so none lands on the labels or icon.
  override func hitTest(_ point: NSPoint) -> NSView? {
    let localPoint = superview.map { convert(point, from: $0) } ?? point
    return bounds.contains(localPoint) ? self : nil
  }

  override func mouseDown(with event: NSEvent) {
    guard event.modifierFlags.isDisjoint(with: [.command, .control]) else {
      showPathMenu(with: event)
      return
    }
    pressEvent = event
    setPressed(true)
  }

  override func rightMouseDown(with event: NSEvent) {
    showPathMenu(with: event)
  }

  override func mouseDragged(with event: NSEvent) {
    guard let pressEvent else {
      return
    }
    let start = pressEvent.locationInWindow
    let location = event.locationInWindow
    guard hypot(location.x - start.x, location.y - start.y) > 3 else {
      return
    }
    self.pressEvent = nil
    setPressed(false)
    if let documentURL, iconView.bounds.contains(iconView.convert(start, from: nil)) {
      drag(documentURL, with: pressEvent)
    } else {
      window?.performDrag(with: pressEvent)
    }
  }

  override func mouseUp(with _: NSEvent) {
    guard pressEvent != nil else {
      return
    }
    pressEvent = nil
    setPressed(false)
    clicked?()
  }

  override func accessibilityPerformPress() -> Bool {
    clicked?()
    return true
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

  /// `documentURL` is the file on this machine the buffer shows, if any.
  func show(_ buffer: Buffer, documentURL: URL?) {
    guard buffer != self.buffer || documentURL != self.documentURL else {
      return
    }
    self.buffer = buffer
    self.documentURL = documentURL
    nameTextField.stringValue = buffer.displayName
    let folder = documentURL.map { $0.deletingLastPathComponent().lastPathComponent } ?? buffer.folderName
    folderTextField.stringValue = folder ?? ""
    folderTextField.isHidden = folder == nil
    let path = documentURL?.path(percentEncoded: false)
    iconView.image = path.map(NSWorkspace.shared.icon(forFile:)) ?? Self.icon(forBufferName: buffer.name)
    toolTip = path ?? (buffer.name.isEmpty ? nil : buffer.name)
    setAccessibilityLabel(buffer.displayName)
  }

  private func renderState() {
    nameTextField.textColor = isActive ? .labelColor : .tertiaryLabelColor
    folderTextField.textColor = isActive ? .secondaryLabelColor : .tertiaryLabelColor
    chevronView.contentTintColor = isActive ? .secondaryLabelColor : .tertiaryLabelColor
    iconView.alphaValue = isActive ? 1 : 0.5
    needsDisplay = true
  }

  private func setPressed(_ isPressed: Bool) {
    self.isPressed = isPressed
    needsDisplay = true
  }

  private func drag(_ url: URL, with event: NSEvent) {
    let item = NSDraggingItem(pasteboardWriter: url as NSURL)
    item.setDraggingFrame(convert(iconView.bounds, from: iconView), contents: iconView.image)
    beginDraggingSession(with: [item], event: event, source: self)
  }

  /// The file and each folder above it; picking one reveals what it contains
  /// on the way to the file, as the title bar path menu does.
  private func showPathMenu(with event: NSEvent) {
    guard let documentURL else {
      return
    }
    let menu = NSMenu()
    var component = documentURL
    var revealed = documentURL
    while true {
      let path = component.path(percentEncoded: false)
      let item = NSMenuItem(
        title: FileManager.default.displayName(atPath: path),
        action: #selector(reveal(_:)),
        keyEquivalent: "",
      )
      item.target = self
      item.representedObject = revealed
      item.image = NSWorkspace.shared.icon(forFile: path)
      item.image?.size = .init(width: 16, height: 16)
      menu.addItem(item)

      guard component.pathComponents.count > 1 else {
        break
      }
      revealed = component
      component = component.deletingLastPathComponent()
    }
    NSMenu.popUpContextMenu(menu, with: event, for: self)
  }

  @objc private func reveal(_ sender: NSMenuItem) {
    guard let url = sender.representedObject as? URL else {
      return
    }
    NSWorkspace.shared.activateFileViewerSelecting([url])
  }
}

extension TablineItemView: NSDraggingSource {
  /// Copy or link only: a move would take the file out from under the editor.
  func draggingSession(_: NSDraggingSession, sourceOperationMaskFor _: NSDraggingContext) -> NSDragOperation {
    [.copy, .link]
  }
}
