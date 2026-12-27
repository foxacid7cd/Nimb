// SPDX-License-Identifier: MIT

import AppKit
import Carbon
import NimbCore
import NimbNeovim
import NimbRendering
import NimbState

private final class MessageSeparatorView: NSView {
  override var isFlipped: Bool {
    true
  }

  var character = " " {
    didSet { needsDisplay = true }
  }

  var font = Font() {
    didSet { needsDisplay = true }
  }

  var nvimAppearance = Appearance() {
    didSet { needsDisplay = true }
  }

  override func draw(_ dirtyRect: NSRect) {
    let name = Appearance.ObservedHighlightName.msgSeparator
    nvimAppearance.backgroundColor(for: name).appKit.setFill()
    dirtyRect.fill()

    guard !character.isEmpty, font.cellWidth > 0 else {
      return
    }

    let attributes: [NSAttributedString.Key: Any] = [
      .font: font.appKit(
        isBold: nvimAppearance.isBold(for: name),
        isItalic: nvimAppearance.isItalic(for: name),
      ),
      .foregroundColor: nvimAppearance.foregroundColor(for: name).appKit,
    ]
    let string = character as NSString
    let textSize = string.size(withAttributes: attributes)
    let columnsCount = Int(ceil(bounds.width / font.cellWidth))
    let y = (bounds.height - textSize.height) / 2
    for column in 0 ..< columnsCount {
      let cellX = Double(column) * font.cellWidth
      let x = cellX + (font.cellWidth - textSize.width) / 2
      string.draw(at: .init(x: x, y: y), withAttributes: attributes)
    }
  }
}

public class GridsView: NSView, Rendering {
  override public var intrinsicContentSize: NSSize {
    guard isRendered, let rootGrid = state.grids[rootGridID] else {
      return .zero
    }
    return rootGrid.size * state.font.cellSize
  }

  override public var acceptsFirstResponder: Bool {
    true
  }

  public var renderContext: RenderContext! = nil

  var onOuterGridFirstFramePresented: (() -> Void)? = nil

  let sceneBuildQueue = GridSceneBuildQueue()

  let store: Store
  /// The outer grid, or the external window's this view shows.
  let rootGridID: Grid.ID
  let markedTextView = MarkedTextView()
  var markedText = NSAttributedString()
  var markedSelectionRange = NSRange(location: NSNotFound, length: 0)
  var didInterpretKeyEvent = false
  var lookupRow: LookupRow? = nil
  private(set) var arrangedGridViews = [Grid.ID: GridView]()

  private let surfaceView = GridsSurfaceView()
  private lazy var scrollSender = ScrollSender(api: store.api)
  private let messageSeparatorView = MessageSeparatorView()
  /// Until then the cursor moves only because Neovim is starting up, which is
  /// not worth animating.
  private var hasReceivedInput = false
  private var leftMouseInteractionTarget: GridView? = nil
  private var rightMouseInteractionTarget: GridView? = nil
  private var otherMouseInteractionTarget: GridView? = nil
  private var otherMouseButton = "middle"
  private var lastMouseMoveCell: (gridID: Grid.ID, cell: IntegerPoint)? = nil
  private var lastPointerGridID: Grid.ID? = nil
  private var interpretingKeyEvent: NSEvent? = nil
  /// Fetched rather than pushed, and refreshed at most once a second, since the
  /// number column widens with the buffer and only matters under the pointer.
  private lazy var textOffsets = AnswerCache<References.Window, Int>(lifetime: 1) { [api = store.api] windowID in
    await (try? api.textOffset(of: windowID)) ?? 0
  } onAnswer: { [weak self] in
    self?.updateMouseCursorUnderPointer()
  }

  /// Asked of Neovim, which knows the window's directories, and kept briefly
  /// so hovering does not ask again on every move.
  private lazy var resolvedPaths = AnswerCache<PathKey, String?>(lifetime: 2) { [api = store.api] key in
    try? await api.resolvePath(key.path, in: key.windowID)
  } onAnswer: { [weak self] in
    self?.updateMouseCursorUnderPointer()
  }

  private var hoveredLink: HoveredLink? = nil
  private var pressureMonitor: Any? = nil
  private var pressureStage = 0
  private let imagesView = ImagesView()
  private var arrangement: GridArrangement? = nil
  private let linkUnderlineView = NSView()
  private let dropHintView = DropHintView()
  private var draggedFilesCount = 0

  private var backingScale: CGFloat {
    window?.backingScaleFactor ?? 1
  }

  private var opensDroppedFiles: Bool {
    NSEvent.modifierFlags.contains(.option)
  }

  init(store: Store, rootGridID: Grid.ID = Grid.OuterID) {
    self.store = store
    self.rootGridID = rootGridID
    super.init(frame: .init())

    canDrawConcurrently = true
    surfaceView.surfaceLayer.onFirstFrameReady = { [weak self] gridID in
      self?.arrangedGridViews[gridID]?.markPresented()
    }
    addSubview(surfaceView)
    messageSeparatorView.isHidden = true
    messageSeparatorView.clipsToBounds = true
    addSubview(messageSeparatorView)
    addSubview(imagesView)
    markedTextView.isHidden = true
    addSubview(markedTextView)
    linkUnderlineView.wantsLayer = true
    linkUnderlineView.isHidden = true
    addSubview(linkUnderlineView)
    addSubview(dropHintView)
    dropHintView.centerXToSuperview()
    dropHintView.bottomToSuperview(offset: -32)
    registerForDraggedTypes([.fileURL, .string])

    // Pressure events never reach this view, though mouse-downs on it carry
    // them, so a force click is caught on its way through the app.
    pressureMonitor = NSEvent.addLocalMonitorForEvents(matching: .pressure) { [weak self] event in
      guard let self, event.window === self.window else {
        return event
      }
      if event.stage == 2, pressureStage < 2 {
        showDefinition(at: event.locationInWindow)
      }
      pressureStage = event.stage
      return event
    }
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  isolated deinit {
    if let pressureMonitor {
      NSEvent.removeMonitor(pressureMonitor)
    }
  }

  /// Mouse events off a scroller are handled here rather than by the grid views.
  /// Reordering subviews drops AppKit's mouse-down view, so a drag started on
  /// a separator would be re-hit-tested onto whichever grid slid under the
  /// cursor and report coordinates in that grid's space instead.
  override public func hitTest(_ point: NSPoint) -> NSView? {
    let localPoint = superview.map { convert(point, from: $0) } ?? point
    guard bounds.contains(localPoint) else {
      return nil
    }
    return scroller(at: localPoint) ?? self
  }

  /// A panel that never gets the keyboard takes clicks right away.
  override public func acceptsFirstMouse(for _: NSEvent?) -> Bool {
    window?.canBecomeKey == false
  }

  override public func updateTrackingAreas() {
    super.updateTrackingAreas()

    for trackingArea in trackingAreas {
      removeTrackingArea(trackingArea)
    }
    addTrackingArea(.init(
      rect: bounds,
      options: [.inVisibleRect, .activeInKeyWindow, .mouseMoved, .mouseEnteredAndExited, .cursorUpdate],
      owner: self,
      userInfo: nil,
    ))
  }

  override public func mouseMoved(with event: NSEvent) {
    let target = gridView(for: event)
    updateMouseCursor(at: event.locationInWindow)
    reportMouseMove(with: event, over: target)
    focusWindow(under: target)
  }

  override public func cursorUpdate(with event: NSEvent) {
    updateMouseCursor(at: event.locationInWindow)
  }

  override public func mouseExited(with _: NSEvent) {
    lastPointerGridID = nil
    hoveredLink = nil
    updateLinkUnderline()
  }

  override public func flagsChanged(with event: NSEvent) {
    super.flagsChanged(with: event)
    updateMouseCursorUnderPointer()
  }

  override public func mouseDown(with event: NSEvent) {
    hasReceivedInput = true
    GridView.cancelMomentumScroll()
    window?.makeFirstResponder(self)
    if hasMarkedText() {
      inputContext?.discardMarkedText()
      clearMarkedText()
    }
    if event.modifierFlags.contains(.command), let link = link(at: event.locationInWindow) {
      open(link)
      leftMouseInteractionTarget = nil
      return
    }
    dismissMessages()
    leftMouseInteractionTarget = gridView(for: event)
    leftMouseInteractionTarget?
      .report(mouseButton: "left", action: "press", with: event)
  }

  override public func mouseDragged(with event: NSEvent) {
    leftMouseInteractionTarget?
      .report(mouseButton: "left", action: "drag", with: event)
  }

  override public func mouseUp(with event: NSEvent) {
    leftMouseInteractionTarget?
      .report(mouseButton: "left", action: "release", with: event)
    leftMouseInteractionTarget = nil
  }

  override public func rightMouseDown(with event: NSEvent) {
    hasReceivedInput = true
    rightMouseInteractionTarget = gridView(for: event)
    rightMouseInteractionTarget?
      .report(mouseButton: "right", action: "press", with: event)
  }

  override public func rightMouseDragged(with event: NSEvent) {
    rightMouseInteractionTarget?
      .report(mouseButton: "right", action: "drag", with: event)
  }

  override public func rightMouseUp(with event: NSEvent) {
    rightMouseInteractionTarget?
      .report(mouseButton: "right", action: "release", with: event)
    rightMouseInteractionTarget = nil
  }

  /// Buttons 4 and 5, back and forward on most mice, are Neovim's X1 and X2,
  /// which move through the jump list by default.
  override public func otherMouseDown(with event: NSEvent) {
    let button: String? =
      switch event.buttonNumber {
      case 2:
        "middle"
      case 3:
        "x1"
      case 4:
        "x2"
      default:
        nil
      }
    guard let button else {
      return
    }
    otherMouseButton = button
    otherMouseInteractionTarget = gridView(for: event)
    otherMouseInteractionTarget?
      .report(mouseButton: button, action: "press", with: event)
  }

  override public func otherMouseDragged(with event: NSEvent) {
    otherMouseInteractionTarget?
      .report(mouseButton: otherMouseButton, action: "drag", with: event)
  }

  override public func otherMouseUp(with event: NSEvent) {
    otherMouseInteractionTarget?
      .report(mouseButton: otherMouseButton, action: "release", with: event)
    otherMouseInteractionTarget = nil
  }

  override public func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
    draggedFilesCount = droppedFiles(sender).count
    return draggingUpdated(sender)
  }

  override public func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
    if draggedFilesCount > 0 {
      dropHintView.show(filesCount: draggedFilesCount, isOpening: opensDroppedFiles)
      return .copy
    }
    return sender.draggingPasteboard.string(forType: .string) != nil ? .copy : []
  }

  override public func draggingExited(_: (any NSDraggingInfo)?) {
    dropHintView.hide()
  }

  override public func draggingEnded(_: any NSDraggingInfo) {
    dropHintView.hide()
  }

  /// Files and text are typed at the cursor, as a terminal does with a drop.
  /// With Option down, files open in the window they are dropped on.
  override public func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
    let paths = droppedFiles(sender).map { $0.path(percentEncoded: false) }
    if !paths.isEmpty {
      let windowID = windowID(at: sender.draggingLocation)
      if opensDroppedFiles {
        store.api.dropPaths(paths, on: windowID)
      } else {
        store.api.insertPaths(paths, in: windowID)
      }
      return true
    }
    if let text = sender.draggingPasteboard.string(forType: .string), !text.isEmpty {
      store.api.paste(text)
      return true
    }
    return false
  }

  override public func scrollWheel(with event: NSEvent) {
    hasReceivedInput = true
    gridView(for: event)?.scrollWheel(with: event)
  }

  override public func keyDown(with event: NSEvent) {
    hasReceivedInput = true
    GridView.cancelMomentumScroll()
    if isRendered, state.isQuestionScrollable, [kVK_PageUp, kVK_PageDown].contains(Int(event.keyCode)) {
      store.dispatch(Actions.ScrollQuestion(isBackwards: Int(event.keyCode) == kVK_PageUp))
      return
    }
    dismissMessages()
    let chord = KeyPress(
      chord: event,
      isMeta: UserDefaults.standard.optionAsMeta.isMeta(event.modifierFlags),
      asciiCharacter: KeyboardLayout.asciiCharacter(keyCode:isShifted:),
    )
    // No menu item took it, so it is Neovim's to map as <D-…>.
    if event.modifierFlags.contains(.command) {
      if let chord {
        store.api.keyPressed(chord)
      }
      return
    }
    if isRendered, state.hidesPointerWhileTyping {
      NSCursor.setHiddenUntilMouseMoves(true)
    }
    if let chord, !hasMarkedText() {
      store.api.keyPressed(chord)
      return
    }

    interpretingKeyEvent = event
    didInterpretKeyEvent = false
    interpretKeyEvents([event])
    interpretingKeyEvent = nil

    if !didInterpretKeyEvent {
      store.api.keyPressed(.init(event: event))
    }
  }

  override public func resignFirstResponder() -> Bool {
    inputContext?.discardMarkedText()
    clearMarkedText()
    return super.resignFirstResponder()
  }

  override public func doCommand(by _: Selector) {
    didInterpretKeyEvent = true
    if let event = interpretingKeyEvent {
      store.api.keyPressed(.init(event: event))
    }
  }

  override public func validRequestor(
    forSendType sendType: NSPasteboard.PasteboardType?,
    returnType: NSPasteboard.PasteboardType?,
  )
  -> Any? {
    let isSelecting = isRendered && state.mode?.name.hasPrefix("visual") == true
    if sendType == nil || (sendType == .string && isSelecting), returnType == nil || returnType == .string {
      return self
    }
    return super.validRequestor(forSendType: sendType, returnType: returnType)
  }

  override public func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    surfaceView.frame = bounds
    imagesView.frame = bounds
  }

  public func render() {
    if updates.destroyedGridIDs.contains(Grid.OuterID) {
      // A new server starts from its own `mousescroll`.
      scrollSender.reset()
      hasReceivedInput = false
    }
    for gridID in updates.destroyedGridIDs {
      guard gridID == rootGridID || (state.grids[gridID] != nil && state.rootGridID(of: gridID) == rootGridID) else {
        removeGridView(forGridWithID: gridID)
        continue
      }
      let view = arrangedGridView(forGridWithID: gridID)
      view.resetPresentedFrame()
      view.setHiddenByState(true)
    }

    var updatedLayoutGridIDs =
      if updates.isFontUpdated {
        Set(state.grids.keys)

      } else {
        updates.updatedLayoutGridIDs
      }

    if updates.isGridsHierarchyUpdated {
      // A float moves to or from an external window along with the one it hangs off.
      updatedLayoutGridIDs.formUnion(state.grids.keys.filter { gridID in
        (arrangedGridViews[gridID] != nil) != (state.rootGridID(of: gridID) == rootGridID)
      })
    }

    for gridID in updatedLayoutGridIDs {
      guard let grid = state.grids[gridID] else {
        continue
      }
      guard state.rootGridID(of: gridID) == rootGridID else {
        removeGridView(forGridWithID: gridID)
        continue
      }

      let gridView = arrangedGridView(forGridWithID: gridID)
      gridView.setHiddenByState(grid.isHidden)

      if gridID == rootGridID {
        invalidateIntrinsicContentSize()
      }
    }

    let isResized = updatedLayoutGridIDs.contains(rootGridID)
    if isResized {
      // The surface is sized with this view, and has to be before it presents below.
      superview?.layoutSubtreeIfNeeded()
    }

    if
      !updatedLayoutGridIDs.isEmpty
      || updates.isGridsHierarchyUpdated
      || updates.isAppearanceUpdated
      || updates.updatedObservedHighlightNames.contains(.msgSeparator)
    {
      guard let arrangement = GridArrangement(state: state, rootGridID: rootGridID, backingScale: backingScale) else {
        messageSeparatorView.isHidden = true
        markedTextView.isHidden = true
        arrangement = nil
        renderImages()
        return
      }
      self.arrangement = arrangement

      // The arrangement goes back to front, so this is the stacking order.
      var orderedGridViews = [NSView]()
      messageSeparatorView.isHidden = true

      for grid in arrangement.grids {
        guard let gridView = arrangedGridViews[grid.id] else {
          logger.warning("GridArrangement: gridView with id \(grid.id) not found")
          continue
        }

        if gridView.frame != grid.frame {
          gridView.frame = grid.frame
        }

        if let separator = grid.messageSeparator {
          messageSeparatorView.character = separator.character
          messageSeparatorView.font = state.font
          messageSeparatorView.nvimAppearance = state.appearance
          messageSeparatorView.frame = separator.frame
          messageSeparatorView.isHidden = false
          orderedGridViews.append(messageSeparatorView)
        }
        orderedGridViews.append(gridView)
      }
      surfaceView.surfaceLayer.setOrder(arrangement.order, floats: arrangement.floats, cellSize: state.font.cellSize)

      // Apply it. subviews[0] is the backmost view in AppKit, which matches
      // the order above. Anything the arrangement leaves out — hidden
      // grids — keeps its relative position underneath.
      let ordered = Set(orderedGridViews.map(ObjectIdentifier.init))
      let overlays: [NSView] = [imagesView, linkUnderlineView, markedTextView, dropHintView]
      let unvisited = subviews.filter { view in
        view !== surfaceView && !overlays.contains(view) && !ordered.contains(ObjectIdentifier(view))
      }
      let newSubviews = [surfaceView] + unvisited + orderedGridViews + overlays
      if subviews != newSubviews {
        subviews = newSubviews
      }
    }

    renderImages()

    if !markedTextView.isHidden {
      updateMarkedTextView()
    }

    if updates.isAppearanceUpdated {
      surfaceView.surfaceLayer.setBackground(state.appearance.defaultBackgroundColor)
    }
    let reducesMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    surfaceView.surfaceLayer.setCursorAnimated(
      UserDefaults.standard.isCursorAnimationEnabled && !reducesMotion && hasReceivedInput,
    )
    surfaceView.surfaceLayer.setMotionBlurred(!reducesMotion)
    surfaceView.surfaceLayer.setFloatEffects(.init(
      isEnabled: UserDefaults.standard.isFloatingWindowEffectsEnabled,
      isAnimated: !reducesMotion,
      isTranslucent: !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency,
    ))
    surfaceView.surfaceLayer.setCursorShader(UserDefaults.standard.cursorShader)
    renderChildren(arrangedGridViews.values.lazy.map(\.self))
    surfaceView.surfaceLayer.flush(jumpingCursor: isResized)

    if updates.isMouseOnUpdated || updates.isBusyUpdated || !updatedLayoutGridIDs.isEmpty || hoveredLink != nil {
      updateMouseCursorUnderPointer()
    }
  }

  public func windowFrame(
    forGridID gridID: Grid.ID,
    gridFrame: IntegerRectangle,
  )
    -> CGRect?
  {
    arrangedGridViews[gridID]?.windowFrame(forGridFrame: gridFrame)
  }

  public func arrangedGridView(forGridWithID id: Grid.ID) -> GridView {
    if let view = arrangedGridViews[id] {
      return view

    } else {
      let view = GridView(
        frame: .init(x: 0, y: 0, width: 200, height: 200),
        store: store,
        gridID: id,
        surface: surfaceView.surfaceLayer,
        sceneBuildQueue: sceneBuildQueue,
        scrollSender: scrollSender,
      )
      if id == Grid.OuterID {
        view.onFirstFramePresented = { [weak self] in
          self?.onOuterGridFirstFramePresented?()
        }
      }
      renderChildren(view)
      view.autoresizingMask = []
      view.translatesAutoresizingMaskIntoConstraints = false
      addSubview(view)
      arrangedGridViews[id] = view
      return view
    }
  }

  /// Minimized, hidden or covered, nothing would show the frames, so building
  /// them waits until the window shows again.
  func pauseWhileHidden(in window: NSWindow) {
    guard !UserDefaults.standard.rendersWhileHidden else {
      return
    }
    sceneBuildQueue.setPaused(!window.occlusionState.contains(.visible))
  }

  /// A cell of a window's text, outside its gutter, winbar and border.
  func textHit(at locationInWindow: NSPoint) -> TextHit? {
    guard
      scroller(at: convert(locationInWindow, from: nil)) == nil,
      let gridView = gridView(at: convert(locationInWindow, from: nil)),
      let grid = state.grids[gridView.gridID]
    else {
      return nil
    }

    let cell = gridView.point(at: locationInWindow)
    guard let windowID = state.windowOfText(at: cell, inGridWithID: grid.id, textOffset: textOffsets.answer(for:)) else {
      return nil
    }
    return .init(gridView: gridView, grid: grid, windowID: windowID, cell: cell)
  }

  private func renderImages() {
    // They are placed on the screen, not in a window.
    guard rootGridID == Grid.OuterID, updates.isImagesUpdated || !state.images.isEmpty else {
      return
    }
    let hasCards = UserDefaults.standard.isFloatingWindowEffectsEnabled
    imagesView.show(state.images, cellSize: state.font.cellSize, backingScale: backingScale) { placement in
      (arrangement?.grids(over: placement, in: state) ?? []).map { grid in
        let radius = hasCards && grid.floatKind == .window ? GridSurfaceRenderer.cardCornerRadius : 0
        return CGPath(
          roundedRect: grid.frame,
          cornerWidth: min(radius, grid.frame.width / 2),
          cornerHeight: min(radius, grid.frame.height / 2),
          transform: nil,
        )
      }
    }
  }

  /// Neovim numbers every new window's grid anew, so a kept view would never be used again.
  private func removeGridView(forGridWithID id: Grid.ID) {
    guard let view = arrangedGridViews.removeValue(forKey: id) else {
      return
    }
    // A mouse drag may still hold the view, and has to see that its grid is gone.
    view.update(renderContext: renderContext)
    view.removeFromSuperview()
    surfaceView.surfaceLayer.removeGrid(id)
  }

  private func droppedFiles(_ sender: any NSDraggingInfo) -> [URL] {
    sender.draggingPasteboard
      .readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
  }

  private func windowID(at locationInWindow: NSPoint) -> References.Window? {
    gridView(at: convert(locationInWindow, from: nil))
      .flatMap { state.grids[$0.gridID]?.textWindowID }
  }

  /// Only as the pointer enters another window, so one reached from the keyboard stays current.
  private func focusWindow(under target: GridView?) {
    guard let gridID = target?.gridID, gridID != lastPointerGridID else {
      return
    }
    lastPointerGridID = gridID
    if let windowID = state.windowFocusedByPointer(inGridWithID: gridID) {
      store.api.fastCall(APIFunctions.NvimSetCurrentWin(windowID: windowID))
    }
  }

  /// Only with 'mousemoveevent' set, and once per cell rather than per point.
  private func reportMouseMove(with event: NSEvent, over target: GridView?) {
    guard
      case .boolean(true)? = state.rawOptions["mousemoveevent"],
      scroller(at: convert(event.locationInWindow, from: nil)) == nil,
      let target
    else {
      lastMouseMoveCell = nil
      return
    }
    let cell = target.point(for: event)
    if let lastMouseMoveCell, lastMouseMoveCell.gridID == target.gridID, lastMouseMoveCell.cell == cell {
      return
    }
    lastMouseMoveCell = (target.gridID, cell)
    target.report(mouseButton: "move", action: "", with: event)
  }

  /// Frontmost visible grid under the event, or the outer grid: separators and
  /// status lines are drawn by Neovim on the outer grid, in the gaps window
  /// grids leave behind.
  private func gridView(for event: NSEvent) -> GridView? {
    gridView(at: convert(event.locationInWindow, from: nil))
  }

  private func scroller(at location: NSPoint) -> NSView? {
    guard isRendered, state.isMouseUserInteractionEnabled, let gridView = gridView(at: location) else {
      return nil
    }
    return gridView.scroller(at: gridView.convert(location, from: self))
  }

  private func gridView(at location: NSPoint) -> GridView? {
    for case let gridView as GridView in subviews.reversed()
      where !gridView.isHidden
      && state.grids[gridView.gridID]?.isFocusable == true
      && gridView.frame.contains(location)
    {
      return gridView
    }
    return arrangedGridViews[rootGridID]
  }

  private func updateMouseCursorUnderPointer() {
    guard let window, window.isKeyWindow else {
      return
    }
    let location = window.mouseLocationOutsideOfEventStream
    if bounds.contains(convert(location, from: nil)) {
      updateMouseCursor(at: location)
    }
  }

  private func updateMouseCursor(at locationInWindow: NSPoint) {
    hoveredLink = NSEvent.modifierFlags.contains(.command) ? link(at: locationInWindow) : nil
    updateLinkUnderline()
    let cursor: NSCursor = hoveredLink != nil ? .pointingHand : mouseCursor(at: locationInWindow)
    cursor.set()
  }

  /// Neovim leaves the pointer shape to the UI (mode_info's mouse_shape is
  /// unimplemented), so it is derived from what lies under the pointer.
  private func mouseCursor(at locationInWindow: NSPoint) -> NSCursor {
    guard
      state.isMouseUserInteractionEnabled,
      scroller(at: convert(locationInWindow, from: nil)) == nil,
      let gridView = gridView(at: convert(locationInWindow, from: nil))
    else {
      return .arrow
    }
    if gridView.gridID == Grid.OuterID {
      return switch state.windowEdge(at: gridView.point(at: locationInWindow)) {
      case .separator: .columnResize
      case .statusLine: .rowResize
      case nil: .arrow
      }
    }
    return textHit(at: locationInWindow) != nil ? .iBeam : .arrow
  }

  private func link(at locationInWindow: NSPoint) -> HoveredLink? {
    guard
      let hit = textHit(at: locationInWindow),
      let link = GridLink.find(in: hit.grid.layout, at: hit.cell, appearance: state.appearance)
    else {
      return nil
    }

    var hoveredLink = HoveredLink(gridView: hit.gridView, windowID: hit.windowID, row: hit.cell.row, link: link)
    if case let .path(path, _, _) = link.target {
      guard let resolvedPath = resolvedPaths.answer(for: .init(windowID: hit.windowID, path: path)) ?? nil else {
        return nil
      }
      hoveredLink.resolvedPath = resolvedPath
    }
    return hoveredLink
  }

  private func open(_ hoveredLink: HoveredLink) {
    switch hoveredLink.link.target {
    case let .url(url):
      NSWorkspace.shared.open(url)
    case let .path(_, line, column):
      if let path = hoveredLink.resolvedPath {
        store.api.openPath(path, line: line, column: column, in: hoveredLink.windowID)
      }
    }
  }

  private func updateLinkUnderline() {
    guard let hoveredLink else {
      linkUnderlineView.isHidden = true
      return
    }
    let gridFrame = IntegerRectangle(
      origin: .init(column: hoveredLink.link.columns.lowerBound, row: hoveredLink.row),
      size: .init(columnsCount: hoveredLink.link.columns.count, rowsCount: 1),
    )
    let frame = convert(hoveredLink.gridView.windowFrame(forGridFrame: gridFrame), from: nil)
    linkUnderlineView.frame = CGRect(x: frame.minX, y: frame.minY + 1, width: frame.width, height: 1)
      .snappedToDevicePixels(scale: backingScale)
    linkUnderlineView.layer?.backgroundColor = NSColor.linkColor.cgColor
    linkUnderlineView.isHidden = false
  }

  /// Waits a moment, since the key may open a command line, which keeps them.
  private func dismissMessages() {
    guard isRendered, state.hasMessagesAwaitingKey else {
      return
    }
    let number = state.lastMessageNumber
    Task { [store] in
      try? await Task.sleep(for: .milliseconds(100))
      store.dispatch(Actions.DismissMessages(through: number))
    }
  }
}

extension GridsView: @MainActor NSServicesMenuRequestor {
  public func writeSelection(to pasteboard: NSPasteboard, types _: [NSPasteboard.PasteboardType]) -> Bool {
    guard let text = store.api.selectedText() else {
      return false
    }
    pasteboard.clearContents()
    return pasteboard.setString(text, forType: .string)
  }

  /// Replaces the selection, as pasting does.
  public func readSelection(from pasteboard: NSPasteboard) -> Bool {
    guard let text = pasteboard.string(forType: .string) else {
      return false
    }
    store.api.paste(text)
    return true
  }
}

struct TextHit {
  var gridView: GridView
  var grid: Grid
  var windowID: References.Window
  var cell: IntegerPoint
}

private struct HoveredLink {
  var gridView: GridView
  var windowID: References.Window
  var row: Int
  var link: GridLink
  /// Where a path turned out to be.
  var resolvedPath: String? = nil
}

private nonisolated struct PathKey: Hashable {
  var windowID: References.Window
  var path: String
}
