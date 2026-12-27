// SPDX-License-Identifier: MIT

public enum NeovimNotification: Sendable, Equatable {
  case redraw([UIEvent])
  case nvimErrorEvent(NeovimErrorEvent)
  case nimbNotify([NimbNotify])
  /// Path of the file the current window shows, nil when it shows none.
  case document(String?)
  /// Whether a buffer has unsaved changes.
  case modified(Bool)
  case progress(NimbProgress)
  case image(NimbImage)
  /// nil for all of them.
  case imageRemoved(Int?)
  case cursors(NimbCursors)
  /// Whether :lmap mappings apply to what is typed now.
  case languageMapping(Bool)
  /// Whether the config draws the tabline itself.
  case customTabline(Bool)
  /// Stands in for tabline_update while it does.
  case tabline(UIEvent.TablineUpdate)
  /// Startup has finished, the config included.
  case vimEntered
  /// :NimbSettings was run, with the tab it names if any.
  case settings(String?)
  /// :NimbNewWindow was run.
  case newWindow
  /// Not from Neovim: the RPC channel with this number reached end of stream.
  case channelClosed(Int)
}
