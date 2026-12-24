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

private final class MarkedTextView: NSView {
  override var isFlipped: Bool {
    true
  }

  var text = NSAttributedString() {
    didSet { needsDisplay = true }
  }

  var backgroundColor = NSColor.clear {
    didSet { needsDisplay = true }
  }

  override func draw(_ dirtyRect: NSRect) {
    backgroundColor.setFill()
    dirtyRect.fill()
    text.draw(at: .zero)
  }
}

public class GridsView: NSView, Rendering {
  override public var intrinsicContentSize: NSSize {
    guard isRendered, let outerGrid = state.outerGrid else {
      return .zero
    }
    return outerGrid.size * state.font.cellSize
  }

  override public var acceptsFirstResponder: Bool {
    true
  }

  public var renderContext: RenderContext! = nil

  var onOuterGridFirstFramePresented: (() -> Void)? = nil

  let sceneBuildQueue = GridSceneBuildQueue()

  private var store: Store
  private var arrangedGridViews = [Grid.ID: GridView]()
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
  private let markedTextView = MarkedTextView()
  private var markedText = NSAttributedString()
  private var markedSelectionRange = NSRange(location: NSNotFound, length: 0)
  private var interpretingKeyEvent: NSEvent? = nil
  private var textOffsets: [References.Window: (columns: Int, fetchedAt: TimeInterval)] = [:]
  private var textOffsetRequests: Set<References.Window> = []
  private var resolvedPaths: [PathKey: (path: String?, fetchedAt: TimeInterval)] = [:]
  private var pathRequests: Set<PathKey> = []
  private var hoveredLink: HoveredLink? = nil
  private var lookupRow: LookupRow? = nil
  private var pressureMonitor: Any? = nil
  private var pressureStage = 0
  private let linkUnderlineView = NSView()
  private let dropHintView = DropHintView()
  private var draggedFilesCount = 0
  private var didInterpretKeyEvent = false

  public var upsideDownTransform: CGAffineTransform? {
    guard let outerGrid = state.outerGrid else {
      return nil
    }
    return .init(scaleX: 1, y: -1)
      .translatedBy(
        x: 0,
        y: -Double(outerGrid.rowsCount) * state.font.cellHeight,
      )
  }

  private var opensDroppedFiles: Bool {
    NSEvent.modifierFlags.contains(.option)
  }

  init(store: Store) {
    self.store = store
    super.init(frame: .init())

    canDrawConcurrently = true
    surfaceView.surfaceLayer.onFirstFrameReady = { [weak self] gridID in
      self?.arrangedGridViews[gridID]?.markPresented()
    }
    addSubview(surfaceView)
    messageSeparatorView.isHidden = true
    messageSeparatorView.clipsToBounds = true
    addSubview(messageSeparatorView)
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
  }

  override public func cursorUpdate(with event: NSEvent) {
    updateMouseCursor(at: event.locationInWindow)
  }

  override public func mouseExited(with _: NSEvent) {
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
    // No menu item took it, so it is Neovim's to map as <D-…>.
    if event.modifierFlags.contains(.command) {
      if let keys = chordKeys(for: event, modifiers: commandModifiers(of: event.modifierFlags)) {
        store.api.fastCall(APIFunctions.NvimInput(keys: keys))
      }
      return
    }
    NSCursor.setHiddenUntilMouseMoves(true)
    if event.modifierFlags.contains(.control), !hasMarkedText() {
      var keyPress = KeyPress(event: event)
      if let character = KeyboardLayout.asciiCharacter(keyCode: event.keyCode, isShifted: false) {
        keyPress.characters = character
      }
      store.api.keyPressed(keyPress)
      return
    }
    if let keys = metaKeys(for: event) {
      store.api.fastCall(APIFunctions.NvimInput(keys: keys))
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
  }

  public func render() {
    if updates.destroyedGridIDs.contains(Grid.OuterID) {
      // A new server starts from its own `mousescroll`.
      scrollSender.reset()
      hasReceivedInput = false
    }
    for gridID in updates.destroyedGridIDs {
      let view = arrangedGridView(forGridWithID: gridID)
      view.resetPresentedFrame()
      view.setHiddenByState(true)
    }

    let updatedLayoutGridIDs =
      if updates.isFontUpdated {
        Set(state.grids.keys)

      } else {
        updates.updatedLayoutGridIDs
      }

    for gridID in updatedLayoutGridIDs {
      guard let grid = state.grids[gridID] else {
        continue
      }

      let gridView = arrangedGridView(forGridWithID: gridID)
      gridView.setHiddenByState(grid.isHidden)

      if gridID == Grid.OuterID {
        invalidateIntrinsicContentSize()
      } else if let associatedWindow = grid.associatedWindow {
        switch associatedWindow {
        case .external:
          gridView.setHiddenByState(true)

        default:
          break
        }
      }
    }

    let isResized = updatedLayoutGridIDs.contains(Grid.OuterID)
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
      guard let upsideDownTransform else {
        messageSeparatorView.isHidden = true
        markedTextView.isHidden = true
        return
      }

      // walkingGridFrames yields back to front, so this is the stacking order.
      var orderedGridViews = [NSView]()
      var orderedGridIDs = [Grid.ID]()
      var floats = [Grid.ID: GridsSurfaceLayer.FloatKind]()
      messageSeparatorView.isHidden = true

      state.walkingGridFrames { id, frame, _ in
        guard let gridView = arrangedGridViews[id] else {
          logger.warning("walkingGridFrames: gridView with id \(id) not found")
          return
        }

        let newFrame = snappedToDevicePixels(frame.applying(upsideDownTransform))
        if gridView.frame != newFrame {
          gridView.frame = newFrame
        }

        if
          case let .floating(window) = state.grids[id]?.associatedWindow,
          let separator = window.messageSeparator
        {
          messageSeparatorView.character = separator
          messageSeparatorView.font = state.font
          messageSeparatorView.nvimAppearance = state.appearance
          messageSeparatorView.frame = snappedToDevicePixels(.init(
            x: newFrame.minX,
            y: newFrame.maxY,
            width: newFrame.width,
            height: state.font.cellHeight,
          ))
          messageSeparatorView.isHidden = false
          orderedGridViews.append(messageSeparatorView)
        }
        orderedGridViews.append(gridView)
        orderedGridIDs.append(id)
        if case let .floating(window) = state.grids[id]?.associatedWindow {
          floats[id] = window.id == .current && id > 0 ? .messages : .window
        }
      }
      surfaceView.surfaceLayer.setOrder(orderedGridIDs, floats: floats, cellSize: state.font.cellSize)

      // Apply it. subviews[0] is the backmost view in AppKit, which matches
      // the order above. Anything walkingGridFrames did not visit — hidden or
      // external grids — keeps its relative position underneath.
      let ordered = Set(orderedGridViews.map(ObjectIdentifier.init))
      let overlays: [NSView] = [linkUnderlineView, markedTextView, dropHintView]
      let unvisited = subviews.filter { view in
        view !== surfaceView && !overlays.contains(view) && !ordered.contains(ObjectIdentifier(view))
      }
      let newSubviews = [surfaceView] + unvisited + orderedGridViews + overlays
      if subviews != newSubviews {
        subviews = newSubviews
      }
    }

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

  private func droppedFiles(_ sender: any NSDraggingInfo) -> [URL] {
    sender.draggingPasteboard
      .readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
  }

  private func windowID(at locationInWindow: NSPoint) -> References.Window? {
    guard
      let gridView = gridView(at: convert(locationInWindow, from: nil)),
      let grid = state.grids[gridView.gridID]
    else {
      return nil
    }
    switch grid.associatedWindow {
    case let .plain(window):
      return window.id
    case let .floating(window) where !window.isPopupMenu:
      return window.id
    default:
      return nil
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

  /// An Option chord as Neovim's <M-…>, for the Option keys set to act as Meta.
  private func metaKeys(for event: NSEvent) -> String? {
    guard
      event.modifierFlags.contains(.option),
      UserDefaults.standard.optionAsMeta.isMeta(event.modifierFlags),
      !hasMarkedText()
    else {
      return nil
    }
    return chordKeys(for: event, modifiers: ["M"])
  }

  private func commandModifiers(of flags: NSEvent.ModifierFlags) -> [String] {
    var modifiers = [String]()
    if flags.contains(.control) {
      modifiers.append("C")
    }
    if flags.contains(.option) {
      modifiers.append("M")
    }
    modifiers.append("D")
    return modifiers
  }

  /// A chord in Neovim's notation, keeping the case Shift gives a character.
  /// Taken from the ASCII layout, so <C-w> is the same key on any layout.
  private func chordKeys(for event: NSEvent, modifiers: [String]) -> String? {
    guard
      let characters = KeyboardLayout.asciiCharacter(
        keyCode: event.keyCode,
        isShifted: event.modifierFlags.contains(.shift),
      ) ?? event.charactersIgnoringModifiers,
      let scalar = characters.unicodeScalars.first
    else {
      return nil
    }
    // Arrows, function keys and the like already go out with every modifier.
    if scalar.value < 0x20 || scalar.value == 0x7F || (0xF700 ... 0xF8FF).contains(scalar.value) {
      return KeyPress(event: event).makeNvimKeyCode()
    }
    let key =
      switch characters {
      case "<":
        "lt"
      case "\\":
        "Bslash"
      case "|":
        "Bar"
      case " ":
        "Space"
      default:
        characters
      }
    return "<\((modifiers + [key]).joined(separator: "-"))>"
  }

  /// A grid view's frame is a multiple of the cell size, which is fractional,
  /// so its layer would land between device pixels and be resampled onto them.
  /// The top-left corner is what the glyphs are laid out from, so that is the
  /// corner rounded to the nearest pixel; the rest grows outwards.
  private func snappedToDevicePixels(_ frame: CGRect) -> CGRect {
    let scale = window?.backingScaleFactor ?? 1
    guard scale > 0 else {
      return frame
    }
    let minX = (frame.minX * scale).rounded() / scale
    let maxY = (frame.maxY * scale).rounded() / scale
    let maxX = (frame.maxX * scale).rounded(.up) / scale
    let minY = (frame.minY * scale).rounded(.down) / scale
    return .init(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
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
    return arrangedGridViews[Grid.OuterID]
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
      return outerGridMouseCursor(at: gridView.point(at: locationInWindow))
    }
    return textHit(at: locationInWindow) != nil ? .iBeam : .arrow
  }

  /// A cell of a window's text, outside its gutter, winbar and border.
  private func textHit(at locationInWindow: NSPoint) -> TextHit? {
    guard
      scroller(at: convert(locationInWindow, from: nil)) == nil,
      let gridView = gridView(at: convert(locationInWindow, from: nil)),
      let grid = state.grids[gridView.gridID]
    else {
      return nil
    }

    let windowID: References.Window
    switch grid.associatedWindow {
    case let .plain(window):
      windowID = window.id
    case let .floating(window) where !window.isPopupMenu:
      windowID = window.id
    default:
      return nil
    }

    let cell = gridView.point(at: locationInWindow)
    let margins = state.viewportMargins[grid.id]
    let size = grid.windowSizeOrSize
    guard
      cell.row >= margins?.top ?? 0,
      cell.row < size.rowsCount - (margins?.bottom ?? 0),
      cell.column >= (margins?.left ?? 0) + (textOffset(of: windowID) ?? 0),
      cell.column < size.columnsCount - (margins?.right ?? 0)
    else {
      return nil
    }
    return .init(gridView: gridView, grid: grid, windowID: windowID, cell: cell)
  }

  private func link(at locationInWindow: NSPoint) -> HoveredLink? {
    guard
      let hit = textHit(at: locationInWindow),
      hit.cell.row < hit.grid.layout.rowsCount
    else {
      return nil
    }
    let cells = Array(hit.grid.layout.cells.rowSlice(hit.cell.row))
    guard
      let link = GridLink.find(in: cells, at: hit.cell.column, appearance: state.appearance)
      ?? GridLink.find(in: cells.map(\.character), at: hit.cell.column)
    else {
      return nil
    }

    var hoveredLink = HoveredLink(gridView: hit.gridView, windowID: hit.windowID, row: hit.cell.row, link: link)
    if case let .path(path, _, _) = link.target {
      guard let resolvedPath = resolvedPath(path, in: hit.windowID) else {
        return nil
      }
      hoveredLink.resolvedPath = resolvedPath
    }
    return hoveredLink
  }

  /// Looks up the word under the pointer, read from the grid's text, the way
  /// a force click does in a text view.
  private func showDefinition(at locationInWindow: NSPoint) {
    guard
      let hit = textHit(at: locationInWindow),
      hit.cell.row < hit.grid.layout.rowsCount
    else {
      return
    }
    let cells = Array(hit.grid.layout.cells.rowSlice(hit.cell.row))
    func isWordPart(_ column: Int) -> Bool {
      guard let character = cells[column].character else {
        return false
      }
      return character.isLetter || character.isNumber || character == "'"
    }
    guard cells.indices.contains(hit.cell.column), isWordPart(hit.cell.column) else {
      return
    }
    var start = hit.cell.column
    while start > 0, isWordPart(start - 1) {
      start -= 1
    }
    var end = hit.cell.column + 1
    while end < cells.count, isWordPart(end) {
      end += 1
    }

    let highlightID = cells[start].highlightID
    let font = state.font.appKit(
      isBold: state.appearance.isBold(for: highlightID),
      isItalic: state.appearance.isItalic(for: highlightID),
    )
    // No colour: the system draws the word on its own yellow highlight.
    let word = NSAttributedString(
      string: String(cells[start ..< end].compactMap(\.character)),
      attributes: [.font: font],
    )
    let gridFrame = IntegerRectangle(
      origin: .init(column: start, row: hit.cell.row),
      size: .init(columnsCount: end - start, rowsCount: 1),
    )
    let frame = convert(hit.gridView.windowFrame(forGridFrame: gridFrame), from: nil)
    let placement = GlyphPlacement(font: state.font)
    showDefinition(for: word, at: .init(x: frame.minX + placement.xOffset, y: frame.minY + placement.baseline))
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
    linkUnderlineView.frame = snappedToDevicePixels(.init(x: frame.minX, y: frame.minY + 1, width: frame.width, height: 1))
    linkUnderlineView.layer?.backgroundColor = NSColor.linkColor.cgColor
    linkUnderlineView.isHidden = false
  }

  /// Asked of Neovim, which knows the window's directories, and kept briefly
  /// so hovering does not ask again on every move.
  private func resolvedPath(_ path: String, in windowID: References.Window) -> String? {
    let key = PathKey(windowID: windowID, path: path)
    let cached = resolvedPaths[key]
    let isStale = cached.map { CACurrentMediaTime() - $0.fetchedAt > 2 } ?? true
    if isStale, !pathRequests.contains(key) {
      pathRequests.insert(key)
      Task {
        let resolvedPath = await (try? store.api.resolvePath(path, in: windowID)) ?? nil
        pathRequests.remove(key)
        if resolvedPaths.count > 512 {
          resolvedPaths.removeAll()
        }
        resolvedPaths[key] = (resolvedPath, CACurrentMediaTime())
        updateMouseCursorUnderPointer()
      }
    }
    return cached?.path
  }

  /// The outer grid holds what lies between windows: a separator in the
  /// column after a window, its status line in the row below it.
  private func outerGridMouseCursor(at cell: IntegerPoint) -> NSCursor {
    for grid in state.grids.values where !grid.isHidden {
      guard case let .plain(window) = grid.associatedWindow else {
        continue
      }
      let rows = window.origin.row ..< window.origin.row + window.size.rowsCount
      let columns = window.origin.column ..< window.origin.column + window.size.columnsCount
      if rows.contains(cell.row), cell.column == columns.upperBound {
        return .columnResize
      }
      if columns.contains(cell.column), cell.row == rows.upperBound {
        return .rowResize
      }
    }
    return .arrow
  }

  /// Fetched rather than pushed, and refreshed at most once a second, since the
  /// number column widens with the buffer and only matters under the pointer.
  private func textOffset(of windowID: References.Window) -> Int? {
    let cached = textOffsets[windowID]
    let isStale = cached.map { CACurrentMediaTime() - $0.fetchedAt > 1 } ?? true
    if isStale, !textOffsetRequests.contains(windowID) {
      textOffsetRequests.insert(windowID)
      Task {
        let columns = try? await store.api.textOffset(of: windowID)
        textOffsetRequests.remove(windowID)
        textOffsets[windowID] = (columns ?? 0, CACurrentMediaTime())
        updateMouseCursorUnderPointer()
      }
    }
    return cached?.columns
  }

  private func point(for event: NSEvent) -> IntegerPoint {
    guard let upsideDownTransform else {
      return .init()
    }
    let upsideDownLocation = convert(event.locationInWindow, from: nil)
      .applying(upsideDownTransform)
    return .init(
      column: Int((upsideDownLocation.x / state.font.cellWidth).rounded(.down)),
      row: Int((upsideDownLocation.y / state.font.cellHeight).rounded(.down)),
    )
  }

  private func updateMarkedTextView() {
    guard
      markedText.length > 0,
      let cursor = state.cursor,
      let gridView = arrangedGridViews[cursor.gridID]
    else {
      markedTextView.isHidden = true
      return
    }

    let cursorFrame = gridView.windowFrame(forGridFrame: .init(
      origin: cursor.position,
      size: .init(columnsCount: 1, rowsCount: 1),
    ))
    let localFrame = convert(cursorFrame, from: nil)
    let textWidth = max(markedText.size().width, state.font.cellWidth)
    markedTextView.frame = .init(
      x: localFrame.minX,
      y: localFrame.minY,
      width: textWidth,
      height: max(markedText.size().height, state.font.cellHeight),
    )
    markedTextView.backgroundColor = state.appearance.defaultBackgroundColor.appKit
    markedTextView.isHidden = false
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

  private func clearMarkedText() {
    markedText = .init()
    markedSelectionRange = .init(location: NSNotFound, length: 0)
    markedTextView.text = .init()
    markedTextView.isHidden = true
  }
}

extension GridsView: NSTextInputClient {
  public func insertText(_ string: Any, replacementRange _: NSRange) {
    didInterpretKeyEvent = true
    let text = (string as? NSAttributedString)?.string ?? string as? String ?? ""
    clearMarkedText()
    if !text.isEmpty {
      store.api.input(text: text)
    }
  }

  public func setMarkedText(
    _ string: Any,
    selectedRange: NSRange,
    replacementRange _: NSRange,
  ) {
    didInterpretKeyEvent = true
    let attributedText: NSAttributedString =
      if let value = string as? NSAttributedString {
        value
      } else {
        .init(string: string as? String ?? "")
      }

    guard attributedText.length > 0 else {
      clearMarkedText()
      return
    }

    let value = NSMutableAttributedString(
      string: attributedText.string,
      attributes: [
        .font: state.font.appKit(),
        .foregroundColor: state.appearance.defaultForegroundColor.appKit,
        .underlineStyle: NSUnderlineStyle.single.rawValue,
      ],
    )
    let range = NSRange(location: 0, length: value.length)
    attributedText.enumerateAttributes(in: range) { attributes, range, _ in
      value.addAttributes(attributes, range: range)
    }
    markedText = value
    markedSelectionRange = selectedRange
    markedTextView.text = value
    updateMarkedTextView()
  }

  public func unmarkText() {
    clearMarkedText()
  }

  public func selectedRange() -> NSRange {
    markedSelectionRange
  }

  public func markedRange() -> NSRange {
    markedText.length > 0
      ? .init(location: 0, length: markedText.length)
      : .init(location: NSNotFound, length: 0)
  }

  public func hasMarkedText() -> Bool {
    markedText.length > 0
  }

  public func attributedSubstring(
    forProposedRange range: NSRange,
    actualRange: NSRangePointer?,
  )
  -> NSAttributedString? {
    guard markedText.length > 0 else {
      return lookupRow?.attributedSubstring(range, actualRange: actualRange)
    }
    let intersection = NSIntersectionRange(range, markedRange())
    guard intersection.length > 0 else {
      return nil
    }
    actualRange?.pointee = intersection
    return markedText.attributedSubstring(from: intersection)
  }

  public func validAttributesForMarkedText() -> [NSAttributedString.Key] {
    [.underlineStyle, .underlineColor, .markedClauseSegment, .replacementIndex]
  }

  public func firstRect(
    forCharacterRange range: NSRange,
    actualRange: NSRangePointer?,
  )
  -> NSRect {
    if markedText.length == 0, let lookupRow, let window {
      actualRange?.pointee = range
      let frame = lookupRow.windowFrame(of: range)
        .offsetBy(dx: GlyphPlacement(font: state.font).xOffset, dy: 0)
      return window.convertToScreen(frame)
    }
    actualRange?.pointee = markedRange()
    guard
      let cursor = state.cursor,
      let gridView = arrangedGridViews[cursor.gridID],
      let window
    else {
      return .zero
    }
    let rect = gridView.windowFrame(forGridFrame: .init(
      origin: cursor.position,
      size: .init(columnsCount: 1, rowsCount: 1),
    ))
    return window.convertToScreen(rect)
  }

  public func attributedString() -> NSAttributedString {
    guard markedText.length == 0, let lookupRow else {
      return markedText
    }
    return lookupRow.text
  }

  /// Measured down from the top of the rect firstRect returns, despite what
  /// the documentation suggests.
  public func baselineDeltaForCharacter(at _: Int) -> CGFloat {
    state.font.cellHeight - GlyphPlacement(font: state.font).baseline
  }

  public func windowLevel() -> Int {
    window?.level.rawValue ?? 0
  }

  /// The dictionary lookup asks for the word under the pointer through these
  /// methods, so outside composition they describe the row under it.
  public func characterIndex(for screenPoint: NSPoint) -> Int {
    guard
      markedText.length == 0,
      let window,
      let hit = textHit(at: window.convertPoint(fromScreen: screenPoint)),
      hit.cell.row < hit.grid.layout.rowsCount
    else {
      lookupRow = nil
      return NSNotFound
    }
    let lookupRow = LookupRow(hit: hit, state: state)
    self.lookupRow = lookupRow
    return lookupRow.characterIndex(ofColumn: hit.cell.column)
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

private struct TextHit {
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

private struct PathKey: Hashable {
  var windowID: References.Window
  var path: String
}

/// One grid row as a string, for the text input client methods the system
/// dictionary lookup goes through.
@MainActor
private struct LookupRow {
  var gridView: GridView
  var row: Int
  var text: NSAttributedString
  /// UTF-16 offset each column starts at.
  var columnOffsets: [Int]

  init(hit: TextHit, state: State) {
    gridView = hit.gridView
    row = hit.cell.row
    var string = ""
    var columnOffsets = [Int]()
    for cell in hit.grid.layout.cells.rowSlice(hit.cell.row) {
      columnOffsets.append(string.utf16.count)
      if let character = cell.character {
        string.append(character)
      }
    }
    self.columnOffsets = columnOffsets
    text = NSAttributedString(string: string, attributes: [.font: state.font.appKit()])
  }

  func characterIndex(ofColumn column: Int) -> Int {
    columnOffsets.indices.contains(column) ? columnOffsets[column] : NSNotFound
  }

  func attributedSubstring(_ range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
    let clamped = NSIntersectionRange(range, NSRange(location: 0, length: text.length))
    guard clamped.length > 0 else {
      return nil
    }
    actualRange?.pointee = clamped
    return text.attributedSubstring(from: clamped)
  }

  func windowFrame(of range: NSRange) -> CGRect {
    let startColumn = columnOffsets.lastIndex { $0 <= range.location } ?? 0
    let endColumn = columnOffsets.firstIndex { $0 >= NSMaxRange(range) } ?? columnOffsets.count
    return gridView.windowFrame(forGridFrame: .init(
      origin: .init(column: startColumn, row: row),
      size: .init(columnsCount: max(endColumn - startColumn, 1), rowsCount: 1),
    ))
  }
}

/// Where the renderer puts a glyph within its cell, as GridDrawRuns lays out
/// a run, so overlays drawn by the system land on the grid's own text.
private struct GlyphPlacement {
  var xOffset: CGFloat
  /// Distance from the bottom of the cell to the baseline.
  var baseline: CGFloat

  init(font: Font) {
    let line = CTLineCreateWithAttributedString(
      CFAttributedStringCreate(nil, "M" as CFString, font.attributes())!,
    )
    var ascent: CGFloat = 0
    var descent: CGFloat = 0
    var leading: CGFloat = 0
    CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
    let bounds = CTLineGetBoundsWithOptions(line, [])
    xOffset = (font.cellWidth - bounds.width) / 2
    baseline = (font.cellHeight - bounds.height) / 2 + descent
  }
}
