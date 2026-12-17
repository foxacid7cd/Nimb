// SPDX-License-Identifier: MIT

import AppKit

/// Stands in for the system document icon, which a window drawing its own title
/// does not get: dragging it drags the file, Command-click shows its path.
final class TablineDocumentIconView: NSView, NSDraggingSource {
  override var intrinsicContentSize: NSSize {
    .init(width: 16, height: 16)
  }

  var url: URL? = nil {
    didSet {
      guard url != oldValue else {
        return
      }
      isHidden = url == nil
      image = url.map { NSWorkspace.shared.icon(forFile: $0.path(percentEncoded: false)) }
      toolTip = url?.path(percentEncoded: false)
      needsDisplay = true
    }
  }

  private var image: NSImage? = nil
  private var isDragPending = false

  override init(frame: NSRect) {
    super.init(frame: frame)
    isHidden = true
    setContentHuggingPriority(.required, for: .horizontal)
    setContentCompressionResistancePriority(.required, for: .horizontal)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func draw(_: NSRect) {
    image?.draw(in: bounds)
  }

  override func mouseDown(with event: NSEvent) {
    if event.modifierFlags.contains(.command) {
      showPathMenu(with: event)
    } else {
      isDragPending = true
    }
  }

  override func rightMouseDown(with event: NSEvent) {
    showPathMenu(with: event)
  }

  override func mouseDragged(with event: NSEvent) {
    guard isDragPending, let url, let image else {
      return
    }
    isDragPending = false
    let item = NSDraggingItem(pasteboardWriter: url as NSURL)
    item.setDraggingFrame(bounds, contents: image)
    beginDraggingSession(with: [item], event: event, source: self)
  }

  override func mouseUp(with _: NSEvent) {
    isDragPending = false
  }

  /// Copy or link only: a move would take the file out from under the editor.
  func draggingSession(_: NSDraggingSession, sourceOperationMaskFor _: NSDraggingContext) -> NSDragOperation {
    [.copy, .link]
  }

  /// The file and each folder above it; picking one reveals what it contains
  /// on the way to the file, as the title bar path menu does.
  func showPathMenu(with event: NSEvent) {
    guard let url else {
      return
    }
    let menu = NSMenu()
    var component = url
    var revealed = url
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
