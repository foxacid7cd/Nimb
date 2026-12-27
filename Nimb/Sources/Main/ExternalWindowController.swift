// SPDX-License-Identifier: MIT

import AppKit
import NimbCore
import NimbNeovim
import NimbState

/// A window Neovim leaves to the UI to place, opened with `external = true`.
final class ExternalWindowController: NSWindowController, Rendering {
  /// Neovim answers a resize before it sends the grid resized.
  private static let resizeSettlingTime: Duration = .milliseconds(100)
  /// How long a busy Neovim may keep the window from showing.
  private static let kindTimeout: Duration = .milliseconds(200)
  private static let cascadeOffset: CGFloat = 24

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
  private var detachedFloatPanels = [Grid.ID: DetachedFloatPanel]()

  /// What its place and size are remembered by, once Neovim has said.
  private var kind: String? = nil
  private var isShown = false
  private var takesKeysOnceShown = false
  private var isFollowingGrid = false

  private var topLeft: NSPoint {
    .init(x: editorWindow.frame.minX, y: editorWindow.frame.maxY)
  }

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

  override func close() {
    for panel in detachedFloatPanels.values {
      panel.close()
    }
    detachedFloatPanels = [:]
    super.close()
  }

  /// What tells windows apart from one launch to the next, nil without an answer in time.
  private static func kind(of windowID: References.Window, api: API) async -> String? {
    await withTaskGroup(of: String?.self) { group in
      group.addTask {
        await (try? api.windowKind(of: windowID)) ?? nil
      }
      group.addTask {
        try? await Task.sleep(for: kindTimeout)
        return nil
      }
      defer { group.cancelAll() }
      return await group.next() ?? nil
    }
  }

  func render() {
    if updates.isAppearanceUpdated {
      editorWindow.follow(state.appearance)
    }
    // Neovim's title is about the current window.
    if state.cursorWindowGridID.map(state.windowGridID) == gridID, let title = state.title, editorWindow.title != title {
      editorWindow.title = title
    }
    if requestedSize == state.grids[gridID]?.size {
      requestedSize = nil
    }
    followGridSize()
    renderChildren(gridsView)
    renderDetachedFloats()
  }

  /// Shows the window for the first time: where one of its kind was left, or
  /// else over the main one.
  func show(over mainWindow: NSWindow) {
    Task { [weak self, weak mainWindow, windowID, api = store.api] in
      let kind = await Self.kind(of: windowID, api: api)
      guard let self, let mainWindow else {
        return
      }
      self.kind = kind
      place(over: mainWindow)
      isShown = true
      editorWindow.makeFirstResponder(gridsView)
      if takesKeysOnceShown {
        editorWindow.makeKeyAndOrderFront(nil)
      } else {
        editorWindow.orderFront(nil)
      }
      renderDetachedFloats()
    }
  }

  func takeKeys() {
    guard isShown else {
      takesKeysOnceShown = true
      return
    }
    if !editorWindow.isKeyWindow {
      editorWindow.makeKeyAndOrderFront(nil)
    }
  }

  /// Neovim closes the window, after asking about unsaved changes.
  @objc func closeWindow(_: Any?) {
    store.api.closeWindow(windowID)
  }

  private func place(over mainWindow: NSWindow) {
    let placement = kind.flatMap { UserDefaults.standard.externalWindowPlacements[$0] }
    if let size = placement?.size {
      resizeWindow(toFit: size)
    }
    var topLeft = NSPoint(
      x: (mainWindow.frame.midX - editorWindow.frame.width / 2).rounded(),
      y: (mainWindow.frame.midY + editorWindow.frame.height / 2).rounded(),
    )
    if let placement {
      let frame = NSRect(
        origin: .init(x: placement.topLeft.x, y: placement.topLeft.y - editorWindow.frame.height),
        size: editorWindow.frame.size,
      )
      // Its screen may have been disconnected since.
      if NSScreen.screens.contains(where: { $0.visibleFrame.intersects(frame) }) {
        topLeft = placement.topLeft
      }
    }
    let taken = NSApplication.shared.windows
      .compactMap { $0.windowController as? ExternalWindowController }
      .filter { $0 !== self && $0.isShown }
      .map(\.topLeft)
    while taken.contains(topLeft) {
      topLeft.x += Self.cascadeOffset
      topLeft.y -= Self.cascadeOffset
    }
    editorWindow.setFrameTopLeftPoint(topLeft)
  }

  /// The size only once the user has chosen one: until then it is up to whoever opens the window.
  private func savePlacement(includingSize: Bool) {
    guard isShown, let kind else {
      return
    }
    let size = includingSize ? fittingSize : UserDefaults.standard.externalWindowPlacements[kind]?.size
    UserDefaults.standard.externalWindowPlacements[kind] = .init(
      topLeft: topLeft,
      columnsCount: size?.columnsCount,
      rowsCount: size?.rowsCount,
    )
  }

  private func renderDetachedFloats() {
    guard isShown, !editorWindow.isMiniaturized else {
      return
    }
    let gridIDs = state.detachedGridIDs(ofWindowWithGridID: gridID)
    for (gridID, panel) in detachedFloatPanels where !gridIDs.contains(gridID) {
      editorWindow.removeChildWindow(panel)
      panel.close()
      detachedFloatPanels[gridID] = nil
    }
    for gridID in gridIDs {
      guard let frame = detachedFloatFrame(gridID: gridID) else {
        continue
      }
      if let panel = detachedFloatPanels[gridID] {
        panel.render(renderContext, frame: frame)
      } else {
        let panel = DetachedFloatPanel(store: store, gridID: gridID)
        panel.render(.init(state: state, updates: .everything(in: state)), frame: frame)
        editorWindow.addChildWindow(panel, ordered: .above)
        detachedFloatPanels[gridID] = panel
      }
    }
  }

  /// On the screen, in whole points.
  private func detachedFloatFrame(gridID: Grid.ID) -> NSRect? {
    guard let grid = state.grids[gridID], case let .floating(float) = grid.associatedWindow else {
      return nil
    }
    let size = grid.size * state.font.cellSize
    let frame = editorWindow.convertToScreen(gridsView.convert(.init(
      x: Double(float.screenColumn) * state.font.cellWidth,
      y: gridsView.bounds.height - Double(float.screenRow) * state.font.cellHeight - size.height,
      width: size.width,
      height: size.height,
    ), to: nil))
    let height = size.height.rounded(.up)
    return .init(
      x: frame.minX.rounded(),
      y: frame.maxY.rounded() - height,
      width: size.width.rounded(.up),
      height: height,
    )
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
    isFollowingGrid = true
    resizeWindow(toFit: size)
    isFollowingGrid = false
  }

  private func resizeWindow(toFit size: IntegerSize) {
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
    if !isFollowingGrid, !editorWindow.inLiveResize {
      savePlacement(includingSize: true)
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

  func windowDidMove(_: Notification) {
    if !isFollowingGrid {
      savePlacement(includingSize: false)
    }
  }

  func windowDidEndLiveResize(_: Notification) {
    savePlacement(includingSize: true)
    followGridSize()
  }
}
