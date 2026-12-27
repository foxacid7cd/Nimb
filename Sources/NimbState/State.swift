// SPDX-License-Identifier: MIT

import DequeModule
import Foundation
import NimbCore
import NimbNeovim
import OrderedCollections

public struct State: Sendable {
  public struct Debug: Sendable, Codable, Equatable {
    /// Draw with CoreGraphics/CoreText instead of Metal, so the two can be
    /// compared on the same workload.
    public var isCoreGraphicsRenderingEnabled: Bool = false
    /// Accumulate per-stage render timings and log a summary every 120 frames,
    /// so a regression is visible without Instruments.
    public var isFrameStatsLoggingEnabled: Bool = false

    public init(
      isCoreGraphicsRenderingEnabled: Bool = false,
      isFrameStatsLoggingEnabled: Bool = false,
    ) {
      self.isCoreGraphicsRenderingEnabled = isCoreGraphicsRenderingEnabled
      self.isFrameStatsLoggingEnabled = isFrameStatsLoggingEnabled
    }

    /// Decoded field by field, treating anything absent as its default: the
    /// synthesised decoding throws on a missing key, and the caller swallows it.
    public init(from decoder: any Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      func flag(_ key: CodingKeys) throws -> Bool {
        try container.decodeIfPresent(Bool.self, forKey: key) ?? false
      }
      isCoreGraphicsRenderingEnabled = try flag(.isCoreGraphicsRenderingEnabled)
      isFrameStatsLoggingEnabled = try flag(.isFrameStatsLoggingEnabled)
    }
  }

  public struct Updates: Sendable {
    public var needFlush: Bool = false

    /// Set by every redraw batch, whether or not it ended in flush. Read with
    /// `needFlush`, it says whether the frame that batch belongs to is complete.
    public var isFromRedrawBatch: Bool = false
    public var isRawOptionsUpdated: Bool = false
    public var isDebugUpdated: Bool = false
    public var isModeUpdated: Bool = false
    public var isTitleUpdated: Bool = false
    public var isFontUpdated: Bool = false
    public var isAppearanceUpdated: Bool = false
    /// A highlight definition changed. Weaker than isAppearanceUpdated, and
    /// meant for renderers that bake colours into geometry ahead of time.
    public var isHighlightsUpdated: Bool = false
    public var updatedObservedHighlightNames: Set<
      Appearance
        .ObservedHighlightName,
    > = []
    public var isCursorUpdated: Bool = false
    public var tabline: TablineUpdate = .init()
    public var updatedLayoutGridIDs: Set<Grid.ID> = []
    public var updatedViewportGridIDs: Set<Grid.ID> = []
    public var gridUpdates: [Grid.ID: Grid.UpdateResult] = [:]
    public var gridScrolls: [Grid.ID: Grid.ScrollUpdate] = [:]
    /// Rows each window's text moved up by, while it showed the same lines.
    /// Unlike `gridScrolls`, also when Neovim redrew the window instead.
    public var viewportScrolls: [Grid.ID: Int] = [:]
    public var destroyedGridIDs: Set<Grid.ID> = []
    public var isGridsHierarchyUpdated: Bool = false
    public var isCursorBlinkingPhaseUpdated: Bool = false
    public var isBusyUpdated: Bool = false
    public var isMouseOnUpdated: Bool = false
    public var isApplicationActiveUpdated: Bool = false
    public var isWindowKeyUpdated: Bool = false
    public var isErrorExitStatusUpdated: Bool = false
    public var isPendingReattachUpdated: Bool = false
    public var isClosedChannelUpdated: Bool = false
    public var isDocumentUpdated: Bool = false
    public var isVimEnteredUpdated: Bool = false
    public var isBellRung: Bool = false
    public var isVisualBellRung: Bool = false
    public var isStatusUpdated: Bool = false
    public var isProgressUpdated: Bool = false
    public var isModifiedUpdated: Bool = false
    public var isImagesUpdated: Bool = false
    public var isMenuUpdated: Bool = false
    public var isCommandLinePanelUpdated: Bool = false
    public var isMessageCardsUpdated: Bool = false
    /// What `:messages` or `g<` asked to show, for the app to open.
    public var messageHistory: UIEvent.MsgHistoryShow? = nil

    public var isOuterGridLayoutUpdated: Bool {
      updatedLayoutGridIDs.contains(Grid.OuterID)
    }

    public var isMouseUserInteractionEnabledUpdated: Bool {
      isMouseOnUpdated || isBusyUpdated
    }

    public init(
      needFlush: Bool = false,
      isFromRedrawBatch: Bool = false,
      isRawOptionsUpdated: Bool = false,
      isDebugUpdated: Bool = false,
      isModeUpdated: Bool = false,
      isTitleUpdated: Bool = false,
      isFontUpdated: Bool = false,
      isAppearanceUpdated: Bool = false,
      isHighlightsUpdated: Bool = false,
      updatedObservedHighlightNames: Set<
        Appearance
          .ObservedHighlightName,
      > = [],
      isCursorUpdated: Bool = false,
      tabline: TablineUpdate = .init(),
      updatedLayoutGridIDs: Set<Grid.ID> = [],
      updatedViewportGridIDs: Set<Grid.ID> = [],
      gridUpdates: [Grid.ID: Grid.UpdateResult] = [:],
      gridScrolls: [Grid.ID: Grid.ScrollUpdate] = [:],
      viewportScrolls: [Grid.ID: Int] = [:],
      destroyedGridIDs: Set<Grid.ID> = [],
      isGridsHierarchyUpdated: Bool = false,
      isCursorBlinkingPhaseUpdated: Bool = false,
      isBusyUpdated: Bool = false,
      isMouseOnUpdated: Bool = false,
      isApplicationActiveUpdated: Bool = false,
      isWindowKeyUpdated: Bool = false,
      isErrorExitStatusUpdated: Bool = false,
      isPendingReattachUpdated: Bool = false,
      isClosedChannelUpdated: Bool = false,
      isDocumentUpdated: Bool = false,
      isVimEnteredUpdated: Bool = false,
      isBellRung: Bool = false,
      isVisualBellRung: Bool = false,
      isStatusUpdated: Bool = false,
      isProgressUpdated: Bool = false,
      isModifiedUpdated: Bool = false,
      isImagesUpdated: Bool = false,
      isMenuUpdated: Bool = false,
      isCommandLinePanelUpdated: Bool = false,
      isMessageCardsUpdated: Bool = false,
      messageHistory: UIEvent.MsgHistoryShow? = nil,
    ) {
      self.needFlush = needFlush
      self.isFromRedrawBatch = isFromRedrawBatch
      self.isRawOptionsUpdated = isRawOptionsUpdated
      self.isDebugUpdated = isDebugUpdated
      self.isModeUpdated = isModeUpdated
      self.isTitleUpdated = isTitleUpdated
      self.isFontUpdated = isFontUpdated
      self.isAppearanceUpdated = isAppearanceUpdated
      self.isHighlightsUpdated = isHighlightsUpdated
      self.updatedObservedHighlightNames = updatedObservedHighlightNames
      self.isCursorUpdated = isCursorUpdated
      self.tabline = tabline
      self.updatedLayoutGridIDs = updatedLayoutGridIDs
      self.updatedViewportGridIDs = updatedViewportGridIDs
      self.gridUpdates = gridUpdates
      self.gridScrolls = gridScrolls
      self.viewportScrolls = viewportScrolls
      self.destroyedGridIDs = destroyedGridIDs
      self.isGridsHierarchyUpdated = isGridsHierarchyUpdated
      self.isCursorBlinkingPhaseUpdated = isCursorBlinkingPhaseUpdated
      self.isBusyUpdated = isBusyUpdated
      self.isMouseOnUpdated = isMouseOnUpdated
      self.isApplicationActiveUpdated = isApplicationActiveUpdated
      self.isWindowKeyUpdated = isWindowKeyUpdated
      self.isErrorExitStatusUpdated = isErrorExitStatusUpdated
      self.isPendingReattachUpdated = isPendingReattachUpdated
      self.isClosedChannelUpdated = isClosedChannelUpdated
      self.isDocumentUpdated = isDocumentUpdated
      self.isVimEnteredUpdated = isVimEnteredUpdated
      self.isBellRung = isBellRung
      self.isVisualBellRung = isVisualBellRung
      self.isStatusUpdated = isStatusUpdated
      self.isProgressUpdated = isProgressUpdated
      self.isModifiedUpdated = isModifiedUpdated
      self.isImagesUpdated = isImagesUpdated
      self.isMenuUpdated = isMenuUpdated
      self.isCommandLinePanelUpdated = isCommandLinePanelUpdated
      self.isMessageCardsUpdated = isMessageCardsUpdated
      self.messageHistory = messageHistory
    }

    /// Merges in newer updates. A new stored property has to be added here too.
    public mutating func formUnion(_ other: Self) {
      mergeCustom(other)
      needFlush = other.needFlush
      isFromRedrawBatch = other.isFromRedrawBatch
      isRawOptionsUpdated = isRawOptionsUpdated || other.isRawOptionsUpdated
      isDebugUpdated = isDebugUpdated || other.isDebugUpdated
      isModeUpdated = isModeUpdated || other.isModeUpdated
      isTitleUpdated = isTitleUpdated || other.isTitleUpdated
      isFontUpdated = isFontUpdated || other.isFontUpdated
      isAppearanceUpdated = isAppearanceUpdated || other.isAppearanceUpdated
      isHighlightsUpdated = isHighlightsUpdated || other.isHighlightsUpdated
      updatedObservedHighlightNames.formUnion(other.updatedObservedHighlightNames)
      isCursorUpdated = isCursorUpdated || other.isCursorUpdated
      tabline.formUnion(other.tabline)
      updatedLayoutGridIDs.formUnion(other.updatedLayoutGridIDs)
      updatedViewportGridIDs.formUnion(other.updatedViewportGridIDs)
      gridUpdates.formUnion(other.gridUpdates)
      gridScrolls.formUnion(other.gridScrolls)
      viewportScrolls.merge(other.viewportScrolls, uniquingKeysWith: +)
      isGridsHierarchyUpdated = isGridsHierarchyUpdated || other.isGridsHierarchyUpdated
      isCursorBlinkingPhaseUpdated = isCursorBlinkingPhaseUpdated || other.isCursorBlinkingPhaseUpdated
      isBusyUpdated = isBusyUpdated || other.isBusyUpdated
      isMouseOnUpdated = isMouseOnUpdated || other.isMouseOnUpdated
      isApplicationActiveUpdated = isApplicationActiveUpdated || other.isApplicationActiveUpdated
      isWindowKeyUpdated = isWindowKeyUpdated || other.isWindowKeyUpdated
      isErrorExitStatusUpdated = isErrorExitStatusUpdated || other.isErrorExitStatusUpdated
      isPendingReattachUpdated = isPendingReattachUpdated || other.isPendingReattachUpdated
      isClosedChannelUpdated = isClosedChannelUpdated || other.isClosedChannelUpdated
      isDocumentUpdated = isDocumentUpdated || other.isDocumentUpdated
      isVimEnteredUpdated = isVimEnteredUpdated || other.isVimEnteredUpdated
      isBellRung = isBellRung || other.isBellRung
      isVisualBellRung = isVisualBellRung || other.isVisualBellRung
      isStatusUpdated = isStatusUpdated || other.isStatusUpdated
      isProgressUpdated = isProgressUpdated || other.isProgressUpdated
      isModifiedUpdated = isModifiedUpdated || other.isModifiedUpdated
      isImagesUpdated = isImagesUpdated || other.isImagesUpdated
      isMenuUpdated = isMenuUpdated || other.isMenuUpdated
      isCommandLinePanelUpdated = isCommandLinePanelUpdated || other.isCommandLinePanelUpdated
      isMessageCardsUpdated = isMessageCardsUpdated || other.isMessageCardsUpdated
      messageHistory = other.messageHistory ?? messageHistory
    }

    mutating func merge(_ gridUpdate: Grid.UpdateResult, forGridWithID gridID: Grid.ID) {
      if gridUpdates[gridID]?.formUnion(gridUpdate) == nil {
        gridUpdates[gridID] = gridUpdate
      }
    }

    /// A destroyed grid retracts whatever the frame had already accumulated for
    /// it, so this runs before the incoming layout and grid updates are merged.
    private mutating func mergeCustom(_ other: Self) {
      for gridID in other.destroyedGridIDs {
        updatedLayoutGridIDs.remove(gridID)
        gridUpdates.removeValue(forKey: gridID)
        gridScrolls.removeValue(forKey: gridID)
        viewportScrolls.removeValue(forKey: gridID)
        destroyedGridIDs.insert(gridID)
      }
    }
  }

  public struct TablineUpdate: Sendable {
    public var isTabpagesUpdated: Bool = false
    public var isTabpagesContentUpdated: Bool = false
    public var isBuffersUpdated: Bool = false
    public var isSelectedTabpageUpdated: Bool = false
    public var isSelectedBufferUpdated: Bool = false

    public var hasUpdates: Bool {
      isTabpagesUpdated || isTabpagesContentUpdated || isBuffersUpdated || isSelectedTabpageUpdated || isSelectedBufferUpdated
    }

    public init(
      isTabpagesUpdated: Bool = false,
      isTabpagesContentUpdated: Bool = false,
      isBuffersUpdated: Bool = false,
      isSelectedTabpageUpdated: Bool = false,
      isSelectedBufferUpdated: Bool = false,
    ) {
      self.isTabpagesUpdated = isTabpagesUpdated
      self.isTabpagesContentUpdated = isTabpagesContentUpdated
      self.isBuffersUpdated = isBuffersUpdated
      self.isSelectedTabpageUpdated = isSelectedTabpageUpdated
      self.isSelectedBufferUpdated = isSelectedBufferUpdated
    }

    public mutating func formUnion(_ other: Self) {
      isTabpagesUpdated = isTabpagesUpdated || other.isTabpagesUpdated
      isTabpagesContentUpdated = isTabpagesContentUpdated || other.isTabpagesContentUpdated
      isBuffersUpdated = isBuffersUpdated || other.isBuffersUpdated
      isSelectedTabpageUpdated = isSelectedTabpageUpdated || other.isSelectedTabpageUpdated
      isSelectedBufferUpdated = isSelectedBufferUpdated || other.isSelectedBufferUpdated
    }
  }

  public enum Progress: Sendable, Equatable {
    case indeterminate
    case fraction(Double)
  }

  public struct PendingFont: Sendable, Equatable {
    public var font: Font
    public var outerGridSize: IntegerSize
  }

  public struct PendingReattach: Sendable, Equatable {
    public var address: String
    /// Channel properties to set before attaching.
    public var channelConfig: [Value: Value] = [:]
    /// `:restart` stops the new server again when the old one does not quit.
    public var isRestart = false

    public init(
      address: String,
      channelConfig: [Value: Value] = [:],
      isRestart: Bool = false,
    ) {
      self.address = address
      self.channelConfig = channelConfig
      self.isRestart = isRestart
    }
  }

  public var debug: Debug = .init()
  public var rawOptions: OrderedDictionary<String, Value> = [:]
  public var title: String? = nil
  public var font: Font
  /// Fonts waiting for Neovim to resize the outer grid to fit them, oldest first.
  public internal(set) var pendingFonts = [PendingFont]()
  public var appearance: Appearance = .init()
  public var modeInfo: ModeInfo? = nil
  public var mode: Mode? = nil
  public var cursor: Cursor? = nil
  public var tabline: Tabline? = nil
  public var grids: [Grid.ID: Grid] = [:]
  public var viewports: [Grid.ID: Viewport] = [:]
  public var viewportMargins: [Grid.ID: ViewportMargins] = [:]
  public var gridsHierarchy: GridsHierarchy = .init()
  public var cursorBlinkingPhase: Bool = true
  public var isBusy: Bool = false
  public var isMouseOn: Bool = true
  public var isApplicationActive: Bool = false
  /// The grid window holding focus, which is not the same as the application
  /// being active: a settings window takes keys away from the grid.
  public var isWindowKey: Bool = false
  public var errorExitStatus: Int? = nil

  /// Cleared once the app has acted on it.
  public var pendingReattach: PendingReattach? = nil

  /// The RPC channel that last reached end of stream.
  public var closedChannelNumber: Int? = nil

  /// The file the current window shows, when it exists on this machine.
  public var documentURL: URL? = nil

  /// Whether a buffer has unsaved changes.
  public internal(set) var isModified = false

  /// What vim.ui.img shows, by its own numbers.
  public internal(set) var images: [Int: PlacedImage] = [:]
  public internal(set) var extraCursors = NimbCursors()
  /// Whether :lmap mappings apply, which the cursor can show by its colour.
  public internal(set) var isLanguageMappingOn = false

  /// Neovim's working directory, where file panels start.
  public var workingDirectory: String? = nil

  /// Whether Neovim has finished starting up, its config included.
  public var isVimEntered = false

  public internal(set) var messagesCorner: MessagesCorner

  /// nil while Neovim draws the command line itself or there is none.
  public internal(set) var commandLinePanel: CommandLinePanel? = nil
  public internal(set) var messageCards: MessageCards? = nil

  /// Where Neovim last put the cursor, which `cursor` leaves for the command
  /// line while that shows.
  var neovimCursor: Cursor? = nil
  var commandLine = CommandLine()
  var messages = Messages()

  /// Percentages of the tasks Neovim reports progress on, nil where unknown.
  var progressPercentages: [String: Int?] = [:]

  /// The font last asked for, whether or not it shows yet.
  public var latestFont: Font {
    pendingFonts.last?.font ?? font
  }

  /// Of all running tasks together, nil when there is none.
  public var progress: Progress? {
    guard !progressPercentages.isEmpty else {
      return nil
    }
    let known = progressPercentages.values.compactMap(\.self)
    return known.isEmpty ? .indeterminate : .fraction(Double(known.reduce(0, +)) / Double(known.count * 100))
  }

  public var outerGrid: Grid? {
    get {
      grids[Grid.OuterID]
    }
    set {
      grids[Grid.OuterID] = newValue
    }
  }

  public var currentCursorStyle: CursorStyle? {
    guard
      let modeInfo, let mode,
      mode.cursorStyleIndex < modeInfo.cursorStyles.count
    else {
      return nil
    }

    var style = modeInfo.cursorStyles[mode.cursorStyleIndex]
    if isLanguageMappingOn {
      style.attrID = style.attrIDLm ?? style.attrID
    }
    return style
  }

  public var isMouseUserInteractionEnabled: Bool {
    isMouseOn && !isBusy
  }

  public init(
    debug: Debug = .init(),
    rawOptions: OrderedDictionary<String, Value> = [:],
    title: String? = nil,
    font: Font,
    appearance: Appearance = .init(),
    modeInfo: ModeInfo? = nil,
    mode: Mode? = nil,
    cursor: Cursor? = nil,
    tabline: Tabline? = nil,
    grids: [Grid.ID: Grid] = [:],
    viewports: [Grid.ID: Viewport] = [:],
    viewportMargins: [Grid.ID: ViewportMargins] = [:],
    gridsHierarchy: GridsHierarchy = .init(),
    cursorBlinkingPhase: Bool = true,
    isBusy: Bool = false,
    isMouseOn: Bool = true,
    isApplicationActive: Bool = false,
    isWindowKey: Bool = false,
    errorExitStatus: Int? = nil,
    pendingReattach: PendingReattach? = nil,
    closedChannelNumber: Int? = nil,
    documentURL: URL? = nil,
    workingDirectory: String? = nil,
    messagesCorner: MessagesCorner = .right,
  ) {
    self.debug = debug
    self.rawOptions = rawOptions
    self.title = title
    self.font = font
    self.appearance = appearance
    self.modeInfo = modeInfo
    self.mode = mode
    self.cursor = cursor
    self.tabline = tabline
    self.grids = grids
    self.viewports = viewports
    self.viewportMargins = viewportMargins
    self.gridsHierarchy = gridsHierarchy
    self.cursorBlinkingPhase = cursorBlinkingPhase
    self.isBusy = isBusy
    self.isMouseOn = isMouseOn
    self.isApplicationActive = isApplicationActive
    self.isWindowKey = isWindowKey
    self.errorExitStatus = errorExitStatus
    self.pendingReattach = pendingReattach
    self.closedChannelNumber = closedChannelNumber
    self.documentURL = documentURL
    self.workingDirectory = workingDirectory
    self.messagesCorner = messagesCorner
  }

  public mutating func flushDrawRuns() {
    for gridID in Array(grids.keys) {
      grids[gridID]!.flushDrawRuns(font: font, appearance: appearance)
    }
  }

  /// Debug aid: names the fields that changed since `previous` without
  /// `updates` declaring them. Cheap fields only, since comparing grids and
  /// appearance costs more than the check is worth.
  public func undeclaredUpdates(since previous: State, updates: Updates) -> [String] {
    var undeclared = [String]()

    func check(_ name: String, _ isDeclared: Bool, _ hasChanged: Bool) {
      if hasChanged, !isDeclared {
        undeclared.append(name)
      }
    }

    check("rawOptions", updates.isRawOptionsUpdated, rawOptions != previous.rawOptions)
    check("debug", updates.isDebugUpdated, debug != previous.debug)
    check("title", updates.isTitleUpdated, title != previous.title)
    check("font", updates.isFontUpdated, font != previous.font)
    check("mode", updates.isModeUpdated, mode != previous.mode)
    check("cursor", updates.isCursorUpdated, cursor != previous.cursor)
    check("isLanguageMappingOn", updates.isCursorUpdated, isLanguageMappingOn != previous.isLanguageMappingOn)
    check("tabline", updates.tabline.hasUpdates, tabline != previous.tabline)
    check(
      "cursorBlinkingPhase",
      updates.isCursorBlinkingPhaseUpdated,
      cursorBlinkingPhase != previous.cursorBlinkingPhase,
    )
    check("isBusy", updates.isBusyUpdated, isBusy != previous.isBusy)
    check("isMouseOn", updates.isMouseOnUpdated, isMouseOn != previous.isMouseOn)
    check(
      "isApplicationActive",
      updates.isApplicationActiveUpdated,
      isApplicationActive != previous.isApplicationActive,
    )
    check("isWindowKey", updates.isWindowKeyUpdated, isWindowKey != previous.isWindowKey)
    check(
      "errorExitStatus",
      updates.isErrorExitStatusUpdated,
      errorExitStatus != previous.errorExitStatus,
    )
    check(
      "pendingReattach",
      updates.isPendingReattachUpdated,
      pendingReattach != previous.pendingReattach,
    )
    check(
      "closedChannelNumber",
      updates.isClosedChannelUpdated,
      closedChannelNumber != previous.closedChannelNumber,
    )
    check("documentURL", updates.isDocumentUpdated, documentURL != previous.documentURL)
    check("isVimEntered", updates.isVimEnteredUpdated, isVimEntered != previous.isVimEntered)
    check("status", updates.isStatusUpdated, status != previous.status)
    check("progress", updates.isProgressUpdated, progress != previous.progress)
    check("isModified", updates.isModifiedUpdated, isModified != previous.isModified)
    check("images", updates.isImagesUpdated, images != previous.images)
    check("commandLinePanel", updates.isCommandLinePanelUpdated, commandLinePanel != previous.commandLinePanel)
    check("messageCards", updates.isMessageCardsUpdated, messageCards != previous.messageCards)

    return undeclared
  }

  /// From the outer grid, an external window's or a detached float's.
  public func walkingGridFrames(
    from rootGridID: Grid.ID = Grid.OuterID,
    _ body: (_ id: Grid.ID, _ frame: CGRect, _ zPosition: Double) throws -> Void,
  ) rethrows {
    var queue: Deque<Grid.ID> = [rootGridID]
    var layouts = OrderedDictionary<Grid.ID, (size: IntegerSize, positionInParent: CGPoint, compositingIndex: Int?)>()
    while let id = queue.popFirst() {
      guard let grid = grids[id], let gridsHierarchyNode = gridsHierarchy.allNodes[id] else {
        continue
      }

      if layouts[id] != nil {
        logger.fault("walkingGridFrames: internal inconsistency, grid with id \(id) already layouted")
        continue
      }

      if id == rootGridID {
        layouts.updateValue(
          (
            size: grid.size,
            positionInParent: .init(),
            compositingIndex: nil,
          ),
          forKey: id,
          insertingAt: 0,
        )

      } else if let associatedWindow = grid.associatedWindow {
        switch associatedWindow {
        case let .plain(window):
          layouts.updateValue(
            (
              size: window.size,
              positionInParent: window.origin * font.cellSize,
              compositingIndex: nil,
            ),
            forKey: id,
            insertingAt: layouts.count,
          )

        case .floating where isDetached(id):
          break

        case let .floating(floatingWindow):
          // Positioned from screen_row/screen_col: Neovim has already resolved
          // the anchor corner and clamped the result to the screen.
          let gridSize = grid.size
          let gridColumn = Double(floatingWindow.screenColumn)
          let gridRow = Double(floatingWindow.screenRow)

          layouts.updateValue(
            (
              size: gridSize,
              // Already screen absolute, so unlike the plain-window case
              // there is no parent offset to add.
              positionInParent: .init(
                x: gridColumn * font.cellWidth,
                y: gridRow * font.cellHeight,
              ),
              compositingIndex: floatingWindow.compositingIndex,
            ),
            forKey: id,
            insertingAt: layouts.count,
          )

        case .external:
          continue
        }
      }

      // What hangs off a detached float is in the window unless detached itself.
      if id != rootGridID || !isDetached(id) {
        queue.append(contentsOf: gridsHierarchyNode.children)
      }
    }

    let screenSize = (grids[rootGridID]?.size ?? .init()) * font.cellSize

    let orderedLayouts = layouts.enumerated().sorted { lhs, rhs in
      switch (lhs.element.value.compositingIndex, rhs.element.value.compositingIndex) {
      case (nil, .some):
        true
      case (.some, nil):
        false
      case let (.some(lhsIndex), .some(rhsIndex)):
        lhsIndex == rhsIndex ? lhs.offset < rhs.offset : lhsIndex < rhsIndex
      case (nil, nil):
        lhs.offset < rhs.offset
      }
    }

    for (index, keyValues) in orderedLayouts.enumerated() {
      let (id, layout) = keyValues.element

      // Clipped to the screen the way Neovim's own compositor clips: the
      // message grid is allocated at full screen height and then positioned
      // near the bottom, so its unused rows hang below the last screen row.
      let origin = layout.positionInParent
      let size = layout.size * font.cellSize
      let frame = CGRect(
        origin: origin,
        size: .init(
          width: max(0, min(size.width, screenSize.width - origin.x)),
          height: max(0, min(size.height, screenSize.height - origin.y)),
        ),
      )
      try body(id, frame, Double(index))
    }
  }

  /// Has the rows with these highlights drawn anew.
  mutating func refreshDrawRuns(forHighlightIDs highlightIDs: Set<Highlight.ID>, updates: inout Updates) {
    let font = font
    let appearance = appearance
    for gridID in Array(grids.keys) where grids[gridID]!.refreshDrawRuns(
      forHighlightIDs: highlightIDs,
      font: font,
      appearance: appearance,
    ) {
      updates.merge(.needsDisplay, forGridWithID: gridID)
    }
  }

  /// Switches to the newest pending font that matches, dropping older ones.
  mutating func applyPendingFont(where matches: (PendingFont) -> Bool) -> Bool {
    guard let index = pendingFonts.lastIndex(where: matches) else {
      return false
    }
    font = pendingFonts[index].font
    pendingFonts.removeSubrange(...index)
    flushDrawRuns()
    return true
  }
}
