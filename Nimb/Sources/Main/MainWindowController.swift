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

  private let store: Store
  private let customWindow = CustomWindow(
    contentRect: .init(),
    styleMask: [.titled, .miniaturizable, .fullSizeContentView],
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
    customWindow.title = ""
    customWindow.isMovable = false
    customWindow.isOpaque = true
    customWindow.backgroundColor = .windowBackgroundColor
    customWindow.allowsConcurrentViewDrawing = true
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
      } else {
        customWindow.isOpaque = backgroundColor.alpha == 1
        customWindow.backgroundColor = backgroundColor.appKit
      }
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

  public func showInitialWindow(outerGridSize: IntegerSize, font: Font) {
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
    isWindowInitiallyShown = true
    customWindow.makeMain()
    customWindow.makeKeyAndOrderFront(nil)
    customWindow.makeFirstResponder(viewController.gridsView)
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
  public func windowDidBecomeKey(_: Notification) {
    customWindow.makeFirstResponder(viewController.gridsView)
    store.dispatch(Actions.SetWindowKey(value: true))
  }

  public func windowDidResignKey(_: Notification) {
    store.dispatch(Actions.SetWindowKey(value: false))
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
