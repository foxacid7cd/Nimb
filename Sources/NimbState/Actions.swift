// SPDX-License-Identifier: MIT

import Foundation
import NimbCore
import NimbNeovim

public enum Actions {
  /// Attaching replays the whole screen, but nothing retracts the previous
  /// server's grids and windows.
  public struct ResetState: Action {
    public var initialState: State

    public init(
      initialState: State,
    ) {
      self.initialState = initialState
    }

    public func apply(to state: inout State, handleError: @Sendable (Error) -> Void) -> State.Updates {
      let destroyedGridIDs = Set(state.grids.keys)
      let updatedViewportGridIDs = Set(state.viewports.keys)
      state = initialState
      return .init(
        needFlush: true,
        isRawOptionsUpdated: true,
        isDebugUpdated: true,
        isModeUpdated: true,
        isTitleUpdated: true,
        isFontUpdated: true,
        isAppearanceUpdated: true,
        isHighlightsUpdated: true,
        isCursorUpdated: true,
        tabline: .init(
          isTabpagesUpdated: true,
          isTabpagesContentUpdated: true,
          isBuffersUpdated: true,
          isSelectedTabpageUpdated: true,
          isSelectedBufferUpdated: true,
        ),
        updatedViewportGridIDs: updatedViewportGridIDs,
        destroyedGridIDs: destroyedGridIDs,
        isGridsHierarchyUpdated: true,
        isCursorBlinkingPhaseUpdated: true,
        isBusyUpdated: true,
        isMouseOnUpdated: true,
        isApplicationActiveUpdated: true,
        isWindowKeyUpdated: true,
        isErrorExitStatusUpdated: true,
        isPendingReattachUpdated: true,
        isClosedChannelUpdated: true,
        isDocumentUpdated: true,
        isVimEnteredUpdated: true,
        isStatusUpdated: true,
        isProgressUpdated: true,
        isModifiedUpdated: true,
        isImagesUpdated: true,
        isMenuUpdated: true,
        isCommandLinePanelUpdated: true,
        isMessageCardsUpdated: true,
      )
    }
  }

  public struct ToggleCoreGraphicsRendering: Action {
    public init() { }

    public func apply(to state: inout State, handleError: @Sendable (Error) -> Void) -> State.Updates {
      state.debug.isCoreGraphicsRenderingEnabled.toggle()
      return .init(needFlush: true, isDebugUpdated: true)
    }
  }

  public struct ToggleFrameStatsLogging: Action {
    public init() { }

    public func apply(to state: inout State, handleError: @Sendable (Error) -> Void) -> State.Updates {
      state.debug.isFrameStatsLoggingEnabled.toggle()
      return .init(needFlush: true, isDebugUpdated: true)
    }
  }

  public struct SetClosedChannel: Action {
    public var number: Int

    public init(
      number: Int,
    ) {
      self.number = number
    }

    public func apply(to state: inout State, handleError: @Sendable (Error) -> Void) -> State.Updates {
      state.closedChannelNumber = number
      // Ends the redraw frame too: nothing will complete one the channel left open.
      return .init(needFlush: true, isFromRedrawBatch: true, isClosedChannelUpdated: true)
    }
  }

  public struct SetVimEntered: Action {
    public init() { }

    public func apply(to state: inout State, handleError: @Sendable (Error) -> Void) -> State.Updates {
      guard !state.isVimEntered else {
        return .init()
      }
      state.isVimEntered = true
      return .init(needFlush: true, isVimEnteredUpdated: true)
    }
  }

  public struct SetTabline: Action {
    public var event: UIEvent.TablineUpdate

    public init(
      event: UIEvent.TablineUpdate,
    ) {
      self.event = event
    }

    public func apply(to state: inout State, handleError: @Sendable (Error) -> Void) -> State.Updates {
      do {
        let tabline = try Tabline(event)
        let updates = tabline.updates(since: state.tabline)
        state.tabline = tabline
        return .init(needFlush: updates.hasUpdates, tabline: updates)
      } catch {
        handleError(error)
        return .init()
      }
    }
  }

  public struct SetDocument: Action {
    public var url: URL? = nil

    public init(
      url: URL? = nil,
    ) {
      self.url = url
    }

    public func apply(to state: inout State, handleError: @Sendable (Error) -> Void) -> State.Updates {
      guard state.documentURL != url else {
        return .init()
      }
      state.documentURL = url
      return .init(needFlush: true, isDocumentUpdated: true)
    }
  }

  public struct SetModified: Action {
    public var value: Bool

    public init(
      value: Bool,
    ) {
      self.value = value
    }

    public func apply(to state: inout State, handleError: @Sendable (Error) -> Void) -> State.Updates {
      guard state.isModified != value else {
        return .init()
      }
      state.isModified = value
      return .init(needFlush: true, isModifiedUpdated: true)
    }
  }

  public struct SetProgress: Action {
    public var value: NimbProgress

    public init(
      value: NimbProgress,
    ) {
      self.value = value
    }

    public func apply(to state: inout State, handleError: @Sendable (Error) -> Void) -> State.Updates {
      if value.isRunning {
        state.progressPercentages.updateValue(value.percent, forKey: value.id)
      } else {
        guard state.progressPercentages.removeValue(forKey: value.id) != nil else {
          return .init()
        }
      }
      return .init(needFlush: true, isProgressUpdated: true)
    }
  }

  /// For tasks that never said they ended.
  public struct ClearProgress: Action {
    public init() { }

    public func apply(to state: inout State, handleError: @Sendable (Error) -> Void) -> State.Updates {
      guard !state.progressPercentages.isEmpty else {
        return .init()
      }
      state.progressPercentages = [:]
      return .init(needFlush: true, isProgressUpdated: true)
    }
  }

  public struct SetWindowKey: Action {
    public var value: Bool

    public init(
      value: Bool,
    ) {
      self.value = value
    }

    public func apply(to state: inout State, handleError: @Sendable (Error) -> Void) -> State.Updates {
      state.isWindowKey = value
      return .init(needFlush: true, isWindowKeyUpdated: true)
    }
  }

  public struct SetCursorBlinkingPhase: Action {
    public var value: Bool

    public init(
      value: Bool,
    ) {
      self.value = value
    }

    public func apply(to state: inout State, handleError: @Sendable (Error) -> Void) -> State.Updates {
      guard state.cursorBlinkingPhase != value else {
        return .init()
      }
      state.cursorBlinkingPhase = value
      return .init(needFlush: true, isCursorBlinkingPhaseUpdated: true)
    }
  }

  public struct SetTextBlinkingPhase: Action {
    public var value: Bool

    public init(
      value: Bool,
    ) {
      self.value = value
    }

    public func apply(to state: inout State, handleError: @Sendable (Error) -> Void) -> State.Updates {
      guard state.appearance.isBlinkingTextShown != value else {
        return .init()
      }
      state.appearance.isBlinkingTextShown = value
      var updates = State.Updates()
      let blinkingIDs = state.appearance.highlights.blinkingIDs
      state.refreshDrawRuns(forHighlightIDs: blinkingIDs.union(blinkingIDs.map(-)), updates: &updates)
      updates.needFlush = !updates.gridUpdates.isEmpty
      return updates
    }
  }

  public struct SetFont: Action {
    public var value: Font

    public init(
      value: Font,
    ) {
      self.value = value
    }

    public func apply(to state: inout State, handleError: @Sendable (Error) -> Void) -> State.Updates {
      state.font = value
      state.pendingFonts = []
      state.flushDrawRuns()
      var updates = State.Updates(needFlush: true, isFontUpdated: true)
      state.layoutPanels(updates: &updates)
      return updates
    }
  }

  /// Holds the font back until Neovim resizes the outer grid to `outerGridSize`,
  /// so both change in one frame.
  public struct SetFontOnResize: Action {
    public var value: Font
    public var outerGridSize: IntegerSize

    public init(
      value: Font,
      outerGridSize: IntegerSize,
    ) {
      self.value = value
      self.outerGridSize = outerGridSize
    }

    public func apply(to state: inout State, handleError: @Sendable (Error) -> Void) -> State.Updates {
      state.pendingFonts.append(.init(font: value, outerGridSize: outerGridSize))
      return .init(needFlush: true)
    }
  }

  /// Applies a font still pending, for when Neovim settled on another size.
  public struct ApplyPendingFont: Action {
    public var value: Font

    public init(
      value: Font,
    ) {
      self.value = value
    }

    public func apply(to state: inout State, handleError: @Sendable (Error) -> Void) -> State.Updates {
      guard state.applyPendingFont(where: { $0.font == value }) else {
        return .init()
      }
      var updates = State.Updates(needFlush: true, isFontUpdated: true)
      state.layoutPanels(updates: &updates)
      return updates
    }
  }

  public struct SetLigaturesEnabled: Action {
    public var value: Bool

    public init(
      value: Bool,
    ) {
      self.value = value
    }

    public func apply(to state: inout State, handleError: @Sendable (Error) -> Void) -> State.Updates {
      for index in state.pendingFonts.indices {
        state.pendingFonts[index].font = state.pendingFonts[index].font.withLigaturesEnabled(value)
      }
      guard state.font.isLigaturesEnabled != value else {
        return .init()
      }
      state.font = state.font.withLigaturesEnabled(value)
      state.flushDrawRuns()
      return .init(needFlush: true, isFontUpdated: true)
    }
  }

  public struct SetThinStrokes: Action {
    public var value: ThinStrokes

    public init(
      value: ThinStrokes,
    ) {
      self.value = value
    }

    public func apply(to state: inout State, handleError: @Sendable (Error) -> Void) -> State.Updates {
      for index in state.pendingFonts.indices {
        state.pendingFonts[index].font = state.pendingFonts[index].font.withThinStrokes(value)
      }
      guard state.font.thinStrokes != value else {
        return .init()
      }
      state.font = state.font.withThinStrokes(value)
      return .init(needFlush: true, isFontUpdated: true)
    }
  }

  public struct SetApplicationActive: Action {
    public var value: Bool

    public init(
      value: Bool,
    ) {
      self.value = value
    }

    public func apply(to state: inout State, handleError: (any Error) -> Void) -> State.Updates {
      state.isApplicationActive = value
      return .init(needFlush: true, isApplicationActiveUpdated: true)
    }
  }

  public struct SetMessagesCorner: Action {
    public var value: MessagesCorner

    public init(
      value: MessagesCorner,
    ) {
      self.value = value
    }

    public func apply(to state: inout State, handleError: @Sendable (Error) -> Void) -> State.Updates {
      guard state.messagesCorner != value else {
        return .init()
      }
      state.messagesCorner = value
      var updates = State.Updates(needFlush: true)
      state.layoutMessages(updates: &updates)
      return updates
    }
  }

  /// Ends the time messages up to a number had.
  public struct ExpireMessages: Action {
    public var number: Int

    public init(
      through number: Int,
    ) {
      self.number = number
    }

    public func apply(to state: inout State, handleError: @Sendable (Error) -> Void) -> State.Updates {
      guard state.messages.expire(through: number) else {
        return .init()
      }
      var updates = State.Updates(needFlush: true)
      state.layoutMessages(updates: &updates)
      return updates
    }
  }

  /// A key was pressed: messages up to a number are read, unless the key opened
  /// a command line, which they may be for.
  public struct DismissMessages: Action {
    public var number: Int

    public init(
      through number: Int,
    ) {
      self.number = number
    }

    public func apply(to state: inout State, handleError: @Sendable (Error) -> Void) -> State.Updates {
      guard !state.commandLine.isVisible, state.messages.dismiss(through: number) else {
        return .init()
      }
      var updates = State.Updates(needFlush: true)
      state.layoutMessages(updates: &updates)
      return updates
    }
  }

  /// Pages through a question too long for the window.
  public struct ScrollQuestion: Action {
    public var isBackwards: Bool

    public init(
      isBackwards: Bool,
    ) {
      self.isBackwards = isBackwards
    }

    public func apply(to state: inout State, handleError: @Sendable (Error) -> Void) -> State.Updates {
      guard state.isQuestionScrollable else {
        return .init()
      }
      let pageRowsCount = max(1, state.commandLine.shownRowsCount - 2)
      state.commandLine.scrollQuestion(by: isBackwards ? pageRowsCount : -pageRowsCount)
      var updates = State.Updates(needFlush: true)
      state.layoutCommandLine(updates: &updates)
      return updates
    }
  }
}
