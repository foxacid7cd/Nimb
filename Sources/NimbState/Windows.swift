// SPDX-License-Identifier: MIT

import Foundation
import NimbCore
import NimbNeovim

public struct FloatingWindow: Sendable, Identifiable {
  public var id: References.Window

  /// The grid this float hangs off. Only used to place it in the grid
  /// hierarchy — positioning comes from `screenRow`/`screenColumn`.
  public var anchorGridID: Grid.ID

  /// Where Neovim has decided this float goes, in cells, relative to the
  /// screen. Already clamped, so anchor/anchor_row/anchor_col are ignored.
  public var screenRow: Int
  public var screenColumn: Int

  public var isFocusable: Bool

  /// The configured zindex. Kept for reference; `compositingIndex` is what
  /// actually decides stacking.
  public var zIndex: Int

  /// Neovim's `compindex`. The docs are explicit that a UI should render in
  /// this order rather than deriving one from zindex.
  public var compositingIndex: Int = 0

  public var messageSeparator: String? = nil

  /// Neovim's popup menu, which has no window. It is always sent as taking no
  /// mouse events, yet needs those over it to be sent for its own grid.
  public var isPopupMenu: Bool {
    id == .init(data: Data([0xFF]))
  }

  public init(
    id: References.Window,
    anchorGridID: Grid.ID,
    screenRow: Int,
    screenColumn: Int,
    isFocusable: Bool,
    zIndex: Int,
    compositingIndex: Int = 0,
    messageSeparator: String? = nil,
  ) {
    self.id = id
    self.anchorGridID = anchorGridID
    self.screenRow = screenRow
    self.screenColumn = screenColumn
    self.isFocusable = isFocusable
    self.zIndex = zIndex
    self.compositingIndex = compositingIndex
    self.messageSeparator = messageSeparator
  }
}

public struct ExternalWindow: Sendable, Identifiable {
  public var id: References.Window

  public init(
    id: References.Window,
  ) {
    self.id = id
  }
}

public struct Viewport: Sendable {
  public var windowID: References.Window
  public var topLine: Int
  public var bottomLine: Int
  public var cursorLine: Int
  public var cursorColumn: Int
  public var lineCount: Int
  public var scrollDelta: Int

  public init(
    windowID: References.Window,
    topLine: Int,
    bottomLine: Int,
    cursorLine: Int,
    cursorColumn: Int,
    lineCount: Int,
    scrollDelta: Int,
  ) {
    self.windowID = windowID
    self.topLine = topLine
    self.bottomLine = bottomLine
    self.cursorLine = cursorLine
    self.cursorColumn = cursorColumn
    self.lineCount = lineCount
    self.scrollDelta = scrollDelta
  }
}

public struct ViewportMargins: Sendable {
  public var windowID: References.Window
  public var top: Int
  public var bottom: Int
  public var left: Int
  public var right: Int

  public init(
    windowID: References.Window,
    top: Int,
    bottom: Int,
    left: Int,
    right: Int,
  ) {
    self.windowID = windowID
    self.top = top
    self.bottom = bottom
    self.left = left
    self.right = right
  }
}
