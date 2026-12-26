// SPDX-License-Identifier: MIT

import AppKit
import NimbCore
import NimbNeovim
import NimbState

/// A window Neovim leaves to the UI to place, opened with `external = true`.
final class ExternalWindowController: NSWindowController, Rendering {
  /// Neovim answers a resize before it sends the grid resized.
  private static let resizeSettlingTime: Duration = .milliseconds(100)

  var renderContext: RenderContext! = nil

  let gridID: Grid.ID
  let windowID: References.Window
  let gridsView: GridsView

  var onBecameKey: (() -> Void)? = nil
  var onResignedKey: (() -> Void)? = nil

  private let store: Store
  private let editorWindow = EditorWindow(
    contentRect: .init(),
    styleMask: [.titled, .closable, .miniaturizable, .resizable],
    backing: .buffered,
    defer: true,
  )
  /// Asked of Neovim, whose grid does not have it yet.
  private var requestedSize: IntegerSize? = nil

  private var fittingSize: IntegerSize {
    let contentSize = editorWindow.contentLayoutRect.size
    // The window has whole points, which the grid's size need not come to.
    return .init(
      columnsCount: max(1, Int(contentSize.width / state.font.cellWidth + 0.01)),
      rowsCount: max(1, Int(contentSize.height / state.font.cellHeight + 0.01)),
    )
  }

  init(store: Store, gridID: Grid.ID, windowID: References.Window) {
    self.store = store
    self.gridID = gridID
    self.windowID = windowID
    gridsView = .init(store: store, rootGridID: gridID)
    super.init(window: editorWindow)

    let contentView = NSView()
    contentView.wantsLayer = true
    contentView.clipsToBounds = true
    contentView.addSubview(gridsView)
    gridsView.centerXToSuperview()
    gridsView.topToSuperview()
    editorWindow.contentView = contentView
    editorWindow.titlebarAppearsTransparent = true
    editorWindow.allowsConcurrentViewDrawing = true
    editorWindow.isReleasedWhenClosed = false
    editorWindow.tabbingMode = .disallowed
    // Beside a main window in full screen rather than in a space of its own.
    editorWindow.collectionBehavior = .fullScreenAuxiliary
    editorWindow.delegate = self
    editorWindow.onPerformClose = { [weak self] in
      self?.closeWindow(nil)
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  func render() {
    if updates.isAppearanceUpdated {
      editorWindow.follow(state.appearance)
    }
    // Neovim's title is about the current window.
    if state.cursorWindowGridID.map(state.rootGridID) == gridID, let title = state.title, editorWindow.title != title {
      editorWindow.title = title
    }
    if requestedSize == state.grids[gridID]?.size {
      requestedSize = nil
    }
    followGridSize()
    renderChildren(gridsView)
  }

  /// Shows the window for the first time, over the main one.
  func show(over mainWindow: NSWindow, cascadedBy index: Int) {
    let offset = CGFloat(index) * 24
    editorWindow.setFrameOrigin(.init(
      x: (mainWindow.frame.midX - editorWindow.frame.width / 2 + offset).rounded(),
      y: (mainWindow.frame.midY - editorWindow.frame.height / 2 - offset).rounded(),
    ))
    editorWindow.orderFront(nil)
    editorWindow.makeFirstResponder(gridsView)
  }

  /// Neovim closes the window, after asking about unsaved changes.
  @objc func closeWindow(_: Any?) {
    store.api.closeWindow(windowID)
  }

  private func followGridSize() {
    guard
      requestedSize == nil,
      !editorWindow.inLiveResize,
      let size = state.grids[gridID]?.size
    else {
      return
    }
    editorWindow.contentResizeIncrements = state.font.cellSize
    guard fittingSize != size else {
      return
    }
    let contentSize = size * state.font.cellSize
    var frame = editorWindow.frameRect(forContentRect: .init(
      origin: .zero,
      size: .init(width: contentSize.width.rounded(.up), height: contentSize.height.rounded(.up)),
    ))
    frame.origin = .init(x: editorWindow.frame.minX, y: editorWindow.frame.maxY - frame.height)
    editorWindow.setFrame(frame, display: true)
  }

  private func requestFittingSize() {
    let size = fittingSize
    guard size != requestedSize ?? state.grids[gridID]?.size else {
      return
    }
    requestedSize = size
    Task { [weak self, store, gridID] in
      _ = try? await store.api.call(APIFunctions.NvimUITryResizeGrid(
        grid: gridID,
        width: size.columnsCount,
        height: size.rowsCount,
      ))
      try? await Task.sleep(for: Self.resizeSettlingTime)
      guard let self, requestedSize == size else {
        return
      }
      requestedSize = nil
      followGridSize()
    }
  }
}

extension ExternalWindowController: NSWindowDelegate {
  /// Closed once Neovim has closed its window, never directly.
  func windowShouldClose(_: NSWindow) -> Bool {
    closeWindow(nil)
    return false
  }

  func windowDidBecomeKey(_: Notification) {
    editorWindow.makeFirstResponder(gridsView)
    onBecameKey?()
  }

  func windowDidResignKey(_: Notification) {
    onResignedKey?()
  }

  func windowDidChangeOcclusionState(_: Notification) {
    gridsView.pauseWhileHidden(in: editorWindow)
  }

  func windowDidResize(_: Notification) {
    if isRendered {
      requestFittingSize()
    }
  }

  func windowDidEndLiveResize(_: Notification) {
    followGridSize()
  }
}
