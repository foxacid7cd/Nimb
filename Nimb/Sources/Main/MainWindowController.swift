// SPDX-License-Identifier: MIT

import AppKit
import NimbCore
import NimbNeovim
import NimbState

public class MainWindowController: NSWindowController, Rendering {
  enum Placement {
    /// After the window it opens from, or by itself when nil.
    case following(MainWindowController?)
    case restoring(RestorableWindow)
  }

  public var renderContext: RenderContext! = nil

  var onBecameKey: (() -> Void)? = nil
  var onCloseRequested: (() -> Void)? = nil
  var onDisplayScaleChanged: (() -> Void)? = nil

  private let store: Store
  private let customWindow = EditorWindow(
    contentRect: .init(),
    styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
    backing: .buffered,
    defer: true,
  )
  private let viewController: MainViewController
  private var isWindowInitiallyShown = false
  private var canReportOuterGridSize = false

  private var externalWindowControllers = [Grid.ID: ExternalWindowController]()
  /// The outer grid, or the external window's the cursor was last in.
  private var focusedWindowGridID = Grid.OuterID
  /// The window the cursor was last in here.
  private var lastFocusedGridID: Grid.ID? = nil

  /// Outside full screen, so a snapshot taken in it restores to this frame.
  private var frameBeforeFullScreen: CGRect? = nil

  var displayScale: CGFloat {
    customWindow.backingScaleFactor
  }

  var isFullScreen: Bool {
    customWindow.styleMask.contains(.fullScreen)
  }

  /// What reopening this window at the next launch needs.
  var restorableWindow: RestorableWindow {
    .init(
      frame: isFullScreen ? frameBeforeFullScreen ?? customWindow.frame : customWindow.frame,
      isFullScreen: isFullScreen,
      workingDirectory: renderContext?.state.workingDirectory,
    )
  }

  private var hasKeyWindow: Bool {
    customWindow.isKeyWindow || externalWindowControllers.values.contains { $0.window?.isKeyWindow == true }
  }

  public init(
    store: Store,
    minOuterGridSize: IntegerSize,
  ) {
    self.store = store
    viewController = .init(
      store: store,
      minOuterGridSize: minOuterGridSize,
    )
    customWindow.contentViewController = viewController
    customWindow.titlebarAppearsTransparent = true
    // Named for the Window menu and Mission Control, not drawn over the grid.
    customWindow.titleVisibility = .hidden
    customWindow.title = ""
    customWindow.isMovable = false
    customWindow.isOpaque = true
    customWindow.backgroundColor = .windowBackgroundColor
    customWindow.allowsConcurrentViewDrawing = true
    customWindow.isReleasedWhenClosed = false
    super.init(window: customWindow)

    customWindow.delegate = self
    customWindow.onPerformClose = { store.api.nimbFast(method: "close") }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override public func close() {
    for controller in externalWindowControllers.values {
      controller.close()
    }
    externalWindowControllers = [:]
    super.close()
  }

  public func render() {
    if updates.isMouseUserInteractionEnabledUpdated {
      renderIsMouseUserInteractionEnabled()
    }
    if updates.isAppearanceUpdated {
      customWindow.follow(state.appearance)
    }

    if updates.isTitleUpdated {
      customWindow.title = state.title ?? ""
    }

    if updates.isModifiedUpdated {
      customWindow.isDocumentEdited = state.isModified
    }

    if updates.isDocumentUpdated, let url = state.documentURL {
      NSDocumentController.shared.noteNewRecentDocumentURL(url)
    }

    renderChildren(viewController)
    renderExternalWindows()
    followCursor()

    if !canReportOuterGridSize, state.outerGrid != nil {
      canReportOuterGridSize = true
      viewController.reportOuterGridSizeChanged()
    }
  }

  /// Brings back the window that closing it hid, with the session it left.
  public func showWindow() {
    guard isWindowInitiallyShown else {
      return
    }
    if customWindow.isMiniaturized {
      customWindow.deminiaturize(nil)
    }
    for controller in externalWindowControllers.values where controller.window?.isMiniaturized == false {
      controller.window?.orderFront(nil)
    }
    customWindow.makeKeyAndOrderFront(nil)
  }

  public func saveWindowGeometry(outerGridSize: IntegerSize) {
    guard
      isWindowInitiallyShown,
      !customWindow.inLiveResize,
      let contentSize = customWindow.contentView?.frame.size
    else {
      return
    }
    UserDefaults.standard.savedWindowGeometry = .init(
      contentSize: contentSize,
      outerGridSize: outerGridSize,
    )
  }

  /// Leaves the session running.
  func hideWindow() {
    for controller in externalWindowControllers.values {
      controller.window?.orderOut(nil)
    }
    customWindow.orderOut(nil)
  }

  @objc func closeWindow(_: Any?) {
    onCloseRequested?()
  }

  func showInitialWindow(outerGridSize: IntegerSize, font: Font, appearance: Appearance, placement: Placement) {
    guard !isWindowInitiallyShown else {
      return
    }
    customWindow.follow(appearance)
    viewController.showBackground(of: appearance)

    let contentSize: CGSize
    if let savedContentSize = UserDefaults.standard.savedWindowGeometry?.contentSize {
      contentSize = savedContentSize
    } else {
      let gridSize = outerGridSize * font.cellSize
      customWindow.setContentSize(gridSize)
      customWindow.contentView?.layoutSubtreeIfNeeded()
      let titlebarHeight = customWindow.contentView!.frame.height
        - customWindow.contentLayoutRect.height
      contentSize = .init(
        width: gridSize.width.rounded(.up),
        height: (gridSize.height + titlebarHeight).rounded(.up),
      )
    }

    customWindow.setContentSize(contentSize)
    var entersFullScreen = false
    switch placement {
    case let .following(previous?):
      entersFullScreen = previous.isFullScreen
      let previousFrame = previous.restorableWindow.frame
      customWindow.setFrame(previousFrame, display: false)
      // One filling the screen, in full screen or zoomed, is matched rather
      // than cascaded from, which would cover it a step down and cut off.
      if !entersFullScreen, previousFrame != previous.customWindow.screen?.visibleFrame {
        let previousTopLeft = NSPoint(x: previousFrame.minX, y: previousFrame.maxY)
        customWindow.setFrameTopLeftPoint(customWindow.cascadeTopLeft(from: previousTopLeft))
      }

    case .following(nil):
      break

    case let .restoring(restorable):
      if NSScreen.screens.contains(where: { $0.visibleFrame.intersects(restorable.frame) }) {
        customWindow.setFrame(restorable.frame, display: false)
      } else if let screen = NSScreen.main {
        // Its screen since disconnected: same size, centered on this one.
        let visibleFrame = screen.visibleFrame
        let size = CGSize(
          width: min(restorable.frame.width, visibleFrame.width),
          height: min(restorable.frame.height, visibleFrame.height),
        )
        customWindow.setFrame(.init(
          x: visibleFrame.midX - size.width / 2,
          y: visibleFrame.midY - size.height / 2,
          width: size.width,
          height: size.height,
        ), display: false)
      }
      entersFullScreen = restorable.isFullScreen
    }
    customWindow.contentView?.layoutSubtreeIfNeeded()
    isWindowInitiallyShown = true
    customWindow.makeMain()
    customWindow.makeKeyAndOrderFront(nil)
    customWindow.makeFirstResponder(viewController.gridsView)
    if entersFullScreen {
      customWindow.toggleFullScreen(nil)
    }
  }

  /// The outer grid the window fits at `font`, for Neovim to attach at.
  func fittingOuterGridSize(font: Font) -> IntegerSize? {
    viewController.fittingOuterGridSize(font: font)
  }

  func requestOuterGridSize(_ size: IntegerSize) {
    viewController.requestOuterGridSize(size)
  }

  private func renderExternalWindows() {
    let gridIDs = state.externalGridIDs
    for (gridID, controller) in externalWindowControllers where !gridIDs.contains(gridID) {
      externalWindowControllers[gridID] = nil
      let wasKey = controller.window?.isKeyWindow == true
      controller.close()
      if wasKey {
        customWindow.makeKeyAndOrderFront(nil)
      }
    }
    renderChildren(externalWindowControllers.values.lazy.map(\.self))
    for gridID in gridIDs where externalWindowControllers[gridID] == nil {
      guard let windowID = state.grids[gridID]?.textWindowID else {
        continue
      }
      let controller = ExternalWindowController(store: store, gridID: gridID, windowID: windowID)
      controller.onBecameKey = { [weak self] in
        self?.becameKey(windowGridID: gridID)
      }
      controller.onResignedKey = { [weak self] in
        self?.resignedKey()
      }
      controller.update(renderContext: .init(state: state, updates: .everything(in: state)))
      controller.render()
      controller.show(over: customWindow)
      externalWindowControllers[gridID] = controller
    }
  }

  /// Gives keys to the window Neovim moved the cursor to, if one of these has them.
  private func followCursor() {
    guard let gridID = state.cursorWindowGridID else {
      return
    }
    let windowGridID = state.windowGridID(of: gridID)
    if windowGridID == Grid.OuterID {
      lastFocusedGridID = gridID
    }
    guard windowGridID != focusedWindowGridID else {
      return
    }
    focusedWindowGridID = windowGridID
    guard hasKeyWindow else {
      return
    }
    if windowGridID != Grid.OuterID {
      externalWindowControllers[windowGridID]?.takeKeys()
    } else if !customWindow.isKeyWindow {
      customWindow.makeKeyAndOrderFront(nil)
    }
  }

  private func becameKey(windowGridID: Grid.ID) {
    store.dispatch(Actions.SetWindowKey(value: true))
    onBecameKey?()
    guard isRendered, let currentGridID = state.cursorWindowGridID, state.windowGridID(of: currentGridID) != windowGridID else {
      return
    }
    let gridID = windowGridID == Grid.OuterID ? state.gridToFocus(preferring: lastFocusedGridID) : windowGridID
    if let gridID, let windowID = state.grids[gridID]?.textWindowID {
      store.api.fastCall(APIFunctions.NvimSetCurrentWin(windowID: windowID))
    }
  }

  /// Another window of this session becomes key only after this one stops being it.
  private func resignedKey() {
    Task {
      store.dispatch(Actions.SetWindowKey(value: hasKeyWindow))
    }
  }

  private func renderIsMouseUserInteractionEnabled() {
    if state.isMouseUserInteractionEnabled {
      customWindow.styleMask.insert(.resizable)
    } else {
      customWindow.styleMask.remove(.resizable)
    }
  }
}

extension MainWindowController: NSWindowDelegate {
  /// Closed by the session once its Neovim exits, never directly.
  public func windowShouldClose(_: NSWindow) -> Bool {
    onCloseRequested?()
    return false
  }

  public func windowDidBecomeKey(_: Notification) {
    customWindow.makeFirstResponder(viewController.gridsView)
    becameKey(windowGridID: Grid.OuterID)
  }

  public func windowDidResignKey(_: Notification) {
    resignedKey()
  }

  public func windowDidChangeBackingProperties(_: Notification) {
    onDisplayScaleChanged?()
  }

  public func windowDidChangeOcclusionState(_: Notification) {
    viewController.gridsView.pauseWhileHidden(in: customWindow)
    viewController.panelsView.commandLineView.gridsView.pauseWhileHidden(in: customWindow)
  }

  public func windowWillEnterFullScreen(_: Notification) {
    frameBeforeFullScreen = customWindow.frame
  }

  public func windowDidEnterFullScreen(_: Notification) {
    viewController.setTrafficLightsShown(false)
  }

  public func windowWillExitFullScreen(_: Notification) {
    viewController.setTrafficLightsShown(true)
  }

  public func windowDidExitFullScreen(_: Notification) {
    frameBeforeFullScreen = nil
  }

  public func windowDidResize(_: Notification) {
    if canReportOuterGridSize {
      let outerGridSize = viewController.reportOuterGridSizeChanged()
      if !customWindow.inLiveResize {
        saveWindowGeometry(outerGridSize: outerGridSize)
      }
    }
  }

  public func windowDidEndLiveResize(_: Notification) {
    guard canReportOuterGridSize else {
      return
    }
    saveWindowGeometry(
      outerGridSize: viewController.reportOuterGridSizeChanged(),
    )
  }
}
