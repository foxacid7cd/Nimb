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
      )
    }
  }

  public struct ToggleDebugUIEventsLogging: Action {
    public init() { }

    public func apply(to state: inout State, handleError: @Sendable (Error) -> Void) -> State.Updates {
      state.debug.isUIEventsLoggingEnabled.toggle()
      return .init(needFlush: true, isDebugUpdated: true)
    }
  }

  public struct ToggleDebugMessagePackInspector: Action {
    public init() { }

    public func apply(to state: inout State, handleError: @Sendable (Error) -> Void) -> State.Updates {
      state.debug.isMessagePackInspectorEnabled.toggle()
      return .init(needFlush: true, isDebugUpdated: true)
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

  public struct ToggleReducingOnMainThread: Action {
    public init() { }

    public func apply(to state: inout State, handleError: @Sendable (Error) -> Void) -> State.Updates {
      state.debug.isReducingOnMainThreadEnabled.toggle()
      return .init(needFlush: true, isDebugUpdated: true)
    }
  }

  public struct ToggleUpdatesVerification: Action {
    public init() { }

    public func apply(to state: inout State, handleError: @Sendable (Error) -> Void) -> State.Updates {
      state.debug.isUpdatesVerificationEnabled.toggle()
      return .init(needFlush: true, isDebugUpdated: true)
    }
  }

  public struct ToggleStoreActionsLogging: Action {
    public init() { }

    public func apply(to state: inout State, handleError: @Sendable (Error) -> Void) -> State.Updates {
      state.debug.isStoreActionsLoggingEnabled.toggle()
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

  public struct SetFont: Action {
    public var value: Font

    public init(
      value: Font,
    ) {
      self.value = value
    }

    public func apply(to state: inout State, handleError: @Sendable (Error) -> Void) -> State.Updates {
      state.font = value
      state.flushDrawRuns()
      return .init(needFlush: true, isFontUpdated: true)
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
      guard state.font.isLigaturesEnabled != value else {
        return .init()
      }
      return SetFont(value: state.font.withLigaturesEnabled(value)).apply(to: &state, handleError: handleError)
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
}
