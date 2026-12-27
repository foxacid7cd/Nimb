// SPDX-License-Identifier: MIT

import AppKit

/// Lies over other views without taking their clicks.
final class ClickThroughView: NSView {
  override func hitTest(_: NSPoint) -> NSView? {
    nil
  }
}
