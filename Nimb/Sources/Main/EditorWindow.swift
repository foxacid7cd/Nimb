// SPDX-License-Identifier: MIT

import AppKit
import NimbState

final class EditorWindow: NSWindow {
  override var canBecomeMain: Bool {
    true
  }

  override var canBecomeKey: Bool {
    true
  }

  var onPerformClose: (() -> Void)? = nil

  /// Close in the File menu, not the close button.
  override func performClose(_: Any?) {
    onPerformClose?()
  }
}

extension NSWindow {
  func follow(_ appearance: Appearance) {
    let color = appearance.defaultBackgroundColor
    guard color.alpha > 0 else {
      isOpaque = true
      backgroundColor = .windowBackgroundColor
      self.appearance = nil
      return
    }
    isOpaque = color.alpha == 1
    backgroundColor = color.appKit
    // Title bar, menus and scrollers follow the colorscheme rather than the system.
    let luminance = 0.2126 * color.red + 0.7152 * color.green + 0.0722 * color.blue
    self.appearance = NSAppearance(named: luminance < 0.5 ? .darkAqua : .aqua)
  }
}
