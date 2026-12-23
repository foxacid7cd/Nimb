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

  private class CustomWindow: NSWindow {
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

  public var renderContext: RenderContext! = nil

  var onBecameKey: (() -> Void)? = nil
  var onCloseRequested: (() -> Void)? = nil

  private let store: Store
  private let customWindow = CustomWindow(
    contentRect: .init(),
    styleMask: [.titled, .closable, .miniaturizable, .fullSizeContentView],
    backing: .buffered,
    defer: true,
  )
  private let viewController: MainViewController
  private var isWindowInitiallyShown = false
  private var canReportOuterGridSize = false

  /// Outside full screen, so a snapshot taken in it restores to this frame.
  private var frameBeforeFullScreen: CGRect? = nil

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

  public func render() {
    if updates.isMouseUserInteractionEnabledUpdated {
      renderIsMouseUserInteractionEnabled()
    }
    if updates.isAppearanceUpdated {
      let backgroundColor = state.appearance.defaultBackgroundColor
      if backgroundColor.alpha == 0 {
        customWindow.isOpaque = true
        customWindow.backgroundColor = .windowBackgroundColor
        customWindow.appearance = nil
      } else {
        customWindow.isOpaque = backgroundColor.alpha == 1
        customWindow.backgroundColor = backgroundColor.appKit
        // Title bar, menus and scrollers follow the colorscheme rather than the system.
        let luminance = 0.2126 * backgroundColor.red + 0.7152 * backgroundColor.green
          + 0.0722 * backgroundColor.blue
        customWindow.appearance = NSAppearance(named: luminance < 0.5 ? .darkAqua : .aqua)
      }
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

  @objc func closeWindow(_: Any?) {
    onCloseRequested?()
  }

  func showInitialWindow(outerGridSize: IntegerSize, font: Font, placement: Placement) {
    guard !isWindowInitiallyShown else {
      return
    }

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
        width: gridSize.width,
        height: gridSize.height + titlebarHeight + 1,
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
    store.dispatch(Actions.SetWindowKey(value: true))
    onBecameKey?()
  }

  public func windowDidResignKey(_: Notification) {
    store.dispatch(Actions.SetWindowKey(value: false))
  }

  /// Minimized, hidden or covered, nothing would show the frames, so building
  /// them waits until the window shows again.
  public func windowDidChangeOcclusionState(_: Notification) {
    guard !UserDefaults.standard.rendersWhileHidden else {
      return
    }
    viewController.gridsView.sceneBuildQueue.setPaused(!customWindow.occlusionState.contains(.visible))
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
