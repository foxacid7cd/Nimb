// SPDX-License-Identifier: MIT

import NimbCore
import NimbNeovim

/// What one Neovim server has been told, so that it hears only of changes. The
/// next one hears it all again.
public struct ServerReports: Sendable {
  public enum Report: Equatable, Sendable {
    /// It may have changed since Neovim was started with it.
    case background
    case langmap(String)
    case commandLineFloating(Bool)
    /// nil once Neovim draws the command line again.
    case commandLinePosition(IntegerPoint?)
    /// Neovim fires FocusGained and FocusLost only when told.
    case focus(Bool)
  }

  public private(set) var isAttached = false
  public private(set) var isVimEntered = false
  public private(set) var isCommandLineFloating = false

  private var isBackgroundReported = false
  private var langmap: String? = nil
  private var commandLinePosition: IntegerPoint? = nil
  /// Kept so a background window does not get FocusLost again on every app switch.
  private var isFocused: Bool? = nil
  private var guifont: String? = nil

  public init() { }

  /// Takes in a frame, starting over once the state was reset for another server.
  public mutating func follow(_ state: State, updates: State.Updates) {
    if updates.destroyedGridIDs.contains(Grid.OuterID) {
      self = .init()
    }
    isAttached = true
    isVimEntered = state.isVimEntered
  }

  /// What to tell the server now, which counts as told.
  public mutating func due(in state: State, langmap: String, isCommandLineFloating: Bool) -> [Report] {
    // Neovim takes no focus from a UI it has not attached, and draws once it has.
    guard isAttached, state.outerGrid != nil else {
      return []
    }
    var reports = [Report]()
    if !isBackgroundReported {
      isBackgroundReported = true
      reports.append(.background)
    }
    // After VimEnter, so a 'langmap' the user's config set is there to keep, and
    // the plugins that may draw the command line are known.
    if isVimEntered {
      if langmap != self.langmap {
        self.langmap = langmap
        reports.append(.langmap(langmap))
      }
      if isCommandLineFloating != self.isCommandLineFloating {
        self.isCommandLineFloating = isCommandLineFloating
        reports.append(.commandLineFloating(isCommandLineFloating))
      }
    }
    let isCommandLineExternal = state.rawOptions[UIOption.extCmdline.rawValue] == .boolean(true)
    let commandLinePosition = isCommandLineExternal ? state.commandLinePosition : nil
    if commandLinePosition != self.commandLinePosition {
      self.commandLinePosition = commandLinePosition
      reports.append(.commandLinePosition(commandLinePosition))
    }
    // Only the key window's Neovim has focus.
    let isFocused = state.isApplicationActive && state.isWindowKey
    if isFocused != self.isFocused {
      self.isFocused = isFocused
      reports.append(.focus(isFocused))
    }
    return reports
  }

  /// The 'guifont' to apply, nil when it already was.
  public mutating func newGuifont(in state: State) -> String? {
    guard case let .string(guifont)? = state.rawOptions["guifont"], guifont != self.guifont else {
      return nil
    }
    self.guifont = guifont
    return guifont
  }
}
