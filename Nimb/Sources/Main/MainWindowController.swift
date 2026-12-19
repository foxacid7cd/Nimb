// SPDX-License-Identifier: MIT

import AppKit
import NimbCore
import NimbNeovim
import NimbState

public class MainWindowController: NSWindowController, Rendering {
  private class CustomWindow: NSWindow {
    override var canBecomeMain: Bool {
      true
    }

    override var canBecomeKey: Bool {
      true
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

    if updates.isDocumentUpdated, let url = state.documentURL {
      NSDocumentController.shared.noteNewRecentDocumentURL(url)
    }

    renderChildren(viewController)

    if !canReportOuterGridSize, state.outerGrid != nil {
      canReportOuterGridSize = true
      viewController.reportOuterGridSizeChanged()
    }
  }

  public func showInitialWindow(outerGridSize: IntegerSize, font: Font, cascadingFrom previousWindow: NSWindow?) {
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
    if let previousWindow {
      let previousTopLeft = NSPoint(x: previousWindow.frame.minX, y: previousWindow.frame.maxY)
      customWindow.setFrameTopLeftPoint(customWindow.cascadeTopLeft(from: previousTopLeft))
    }
    isWindowInitiallyShown = true
    customWindow.makeMain()
    customWindow.makeKeyAndOrderFront(nil)
    customWindow.makeFirstResponder(viewController.gridsView)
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
