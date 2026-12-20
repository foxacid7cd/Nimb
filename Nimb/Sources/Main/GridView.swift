// SPDX-License-Identifier: MIT

import AppKit
import NimbCore
import NimbNeovim
import NimbState

public class GridView: NSView, CALayerDelegate, Rendering {
  /// Which way the current gesture has committed to, if it has. Pinning to one
  /// axis keeps a crooked swipe from drifting sideways as it accumulates.
  private enum ScrollAxis {
    /// Not enough travel yet to tell.
    case undecided
    case vertical
    case horizontal
    /// Deliberately diagonal, so neither axis is suppressed.
    case free
  }

  /// How far a gesture must travel before it is pinned to an axis, so the
  /// first event alone does not decide it.
  private static let scrollAxisLockThreshold = 6.0

  /// How much one axis must lead the other to pin the gesture. Only a
  /// genuinely diagonal one stays unpinned.
  private static let scrollAxisLockRatio = 2.0

  /// What a wheel notch scrolls: Neovim's own 'mousescroll' default, which Nimb
  /// replaces with single steps.
  private static let wheelNotchLines = 3
  private static let wheelNotchColumns = 6

  /// Set by a key press or click, so the momentum of the gesture before it
  /// stops instead of scrolling on, as in native scroll views.
  private static var isMomentumCancelled = false

  override public var frame: NSRect {
    didSet {
      surface.setGrid(gridID, frame: frame)
      coreGraphicsLayer.frame = bounds
    }
  }

  public var renderContext: RenderContext! = nil

  let gridID: Grid.ID
  var onFirstFramePresented: (() -> Void)? = nil

  private let store: Store
  private let surface: GridsSurfaceLayer
  private let sceneBuildQueue: GridSceneBuildQueue
  private let scrollSender: ScrollSender
  private var backingScale: CGFloat = 1
  private let coreGraphicsLayer: GridCoreGraphicsLayer
  private let scrollbar: GridScrollbar
  /// nil until the first render, so the first pass always applies visibility.
  private var renderingMode: Bool? = nil
  /// Bounds the last frame was built for. A resize changes every rect in the
  /// scene without producing a grid update. nil means nothing built yet.
  private var builtBounds: CGRect? = nil
  private let metalSceneBuilder: GridMetalSceneBuilder?
  /// What the state says about this grid's visibility, kept apart from
  /// whether the view has anything to show yet.
  private var isHiddenByState = false
  /// Whether the surface has drawn this grid yet. Until then the view stays
  /// hidden, so its scrollbar and hit testing wait for its first frame.
  private var hasPresentedFrame = false

  private var scrollAxis: ScrollAxis = .undecided
  /// Travel since the gesture began, for deciding its axis.
  private var xScrollTravel: Double = 0
  private var yScrollTravel: Double = 0
  /// Travel not yet sent as a whole step, within half a step of zero.
  private var xScrollRemainder: Double = 0
  private var yScrollRemainder: Double = 0

  public var grid: Grid? {
    guard isRendered else {
      return nil
    }
    return state.grids[gridID]
  }

  /// Anchored to the view's own height, not the grid's: a grid clipped to the
  /// screen keeps its first row at the top of what is left of it.
  private var upsideDownTransform: CGAffineTransform? {
    guard grid != nil else {
      return nil
    }
    return .init(scaleX: 1, y: -1)
      .translatedBy(x: 0, y: -bounds.height)
  }

  /// Whether this frame can change what this grid looks like. Both layers keep
  /// what they last drew, so false leaves the correct pixels on screen.
  private var isAffectedByCurrentUpdates: Bool {
    if builtBounds != bounds {
      return true
    }
    // Font and appearance reshape or recolour every run in every grid.
    if updates.isFontUpdated || updates.isAppearanceUpdated {
      return true
    }
    // The cursor is drawn from the snapshot rather than from a grid update, so
    // anything that gates it has to invalidate on its own.
    if updates.isBusyUpdated || updates.isCursorBlinkingPhaseUpdated || updates.isWindowKeyUpdated {
      return true
    }
    // Both halves of a cursor move arrive here too: .clearCursor to the old
    // grid and .cursor to the new one.
    if updates.gridUpdates[gridID] != nil {
      return true
    }
    // Size or visibility changed; the frame may not have been applied yet, so
    // builtBounds alone would not catch it.
    return updates.updatedLayoutGridIDs.contains(gridID)
  }

  private var scrollbarGeometry: GridScrollbarGeometry? {
    guard
      gridID != Grid.OuterID,
      let grid = state.grids[gridID],
      case .some(.plain) = grid.associatedWindow,
      let viewport = state.viewports[gridID],
      viewport.lineCount > 0
    else {
      return nil
    }

    let margins = state.viewportMargins[gridID]
    return .init(
      bounds: bounds,
      gridRows: grid.rowsCount,
      cellHeight: state.font.cellHeight,
      topMarginRows: margins?.top ?? 0,
      bottomMarginRows: margins?.bottom ?? 0,
      lineCount: viewport.lineCount,
      topLine: viewport.topLine,
    )
  }

  @available(*, unavailable)
  public required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  init(
    frame frameRect: NSRect,
    store: Store,
    gridID: Grid.ID,
    surface: GridsSurfaceLayer,
    sceneBuildQueue: GridSceneBuildQueue,
    scrollSender: ScrollSender,
  ) {
    self.store = store
    self.gridID = gridID
    self.surface = surface
    self.sceneBuildQueue = sceneBuildQueue
    self.scrollSender = scrollSender
    metalSceneBuilder = GridMetalRenderer.shared.map(GridMetalSceneBuilder.init(renderer:))
    coreGraphicsLayer = .init(gridID: gridID)
    scrollbar = .init { windowID, topLine in
      store.api.scrollWindow(windowID, toTopLine: topLine)
    }
    super.init(frame: frameRect)

    wantsLayer = true
    canDrawConcurrently = true
    layer!.isOpaque = false
    layer!.drawsAsynchronously = true
    layer!.delegate = self
    layer!.masksToBounds = true

    surface.setGrid(gridID, frame: frameRect)

    // Hidden until the surface first draws the grid.
    isHidden = true

    coreGraphicsLayer.frame = bounds
    coreGraphicsLayer.delegate = self
    coreGraphicsLayer.isHidden = true
    layer!.addSublayer(coreGraphicsLayer)

    layer!.addSublayer(scrollbar.layer)
  }

  override public func viewWillMove(toWindow newWindow: NSWindow?) {
    super.viewWillMove(toWindow: newWindow)

    guard let newWindow else {
      return
    }
    apply(backingScale: newWindow.backingScaleFactor)
  }

  override public func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    updateMetalPresentation()
    scrollbar.updateColor(for: effectiveAppearance)
  }

  override public func viewDidChangeEffectiveAppearance() {
    super.viewDidChangeEffectiveAppearance()
    scrollbar.updateColor(for: effectiveAppearance)
  }

  /// Backing scale can change without the view changing window. The Metal path
  /// takes contentsScale as gospel for glyph rasterisation.
  override public func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()

    guard let scale = window?.backingScaleFactor else {
      return
    }
    apply(backingScale: scale)
  }

  override public func scrollWheel(with event: NSEvent) {
    guard state.isMouseUserInteractionEnabled else {
      return
    }

    if event.phase == .began || event.phase == .mayBegin {
      Self.isMomentumCancelled = false
    }
    if Self.isMomentumCancelled, !event.momentumPhase.isEmpty {
      return
    }

    let lines: Int
    let columns: Int
    if event.hasPreciseScrollingDeltas {
      guard let steps = preciseScrollSteps(for: event) else {
        return
      }
      (lines, columns) = steps
    } else {
      // A wheel reports notches, not points, and every notch moves.
      lines = Int((-event.scrollingDeltaY).rounded(.awayFromZero)) * Self.wheelNotchLines
      columns = Int((-event.scrollingDeltaX).rounded(.awayFromZero)) * Self.wheelNotchColumns
    }

    guard columns != 0 || lines != 0 else {
      return
    }

    let point = point(for: event)
    scrollSender.send(.init(
      lines: lines,
      columns: columns,
      gridID: gridID,
      row: point.row,
      column: point.column,
      modifier: event.modifierFlags.makeModifiers(isSpecialKey: false).joined(),
    ))
  }

  static func cancelMomentumScroll() {
    isMomentumCancelled = true
  }

  /// Set by GridsView from the state. The view stays hidden until it has also
  /// drawn once.
  public func setHiddenByState(_ isHidden: Bool) {
    isHiddenByState = isHidden
    updateVisibility()
    updateMetalPresentation()
  }

  public func resetPresentedFrame() {
    hasPresentedFrame = false
    surface.resetFirstFrame(gridID: gridID)
    updateVisibility()
  }

  public nonisolated func action(for layer: CALayer, forKey event: String) -> (any CAAction)? {
    NSNull()
  }

  public func render() {
    renderStats.count(.gridsVisited)
    let isCoreGraphics = state.debug.isCoreGraphicsRenderingEnabled || metalSceneBuilder == nil
    renderScrollbar()

    // Only the surface has nothing to show until it presents. The CoreGraphics
    // layer would wait for a frame that never comes.
    if isCoreGraphics {
      markPresented()
    }

    // Compared against the mode in effect, not updates.isDebugUpdated, which is
    // false on the first render: the flag is restored, not toggled.
    let didSwitchRenderingMode = renderingMode != isCoreGraphics
    if didSwitchRenderingMode {
      renderingMode = isCoreGraphics
      // Each keeps what it last drew, so drop the outgoing one and make the
      // incoming one repaint from scratch.
      coreGraphicsLayer.isHidden = !isCoreGraphics
      updateMetalPresentation()
    }

    guard let renderInput = makeRenderInput() else {
      builtBounds = nil
      surface.update(gridID: gridID, renderInput: nil)
      coreGraphicsLayer.update(renderInput: nil)
      return
    }

    guard didSwitchRenderingMode || isAffectedByCurrentUpdates else {
      return
    }
    renderStats.count(.gridsBuilt)
    // Any split layout change in this frame, this grid's or another's, so
    // grids, separators and status lines reach the screen together. Floats
    // move with every completion keystroke and stay on the queue.
    let isLayoutChange = builtBounds != bounds || updates.isFontUpdated
      || updates.updatedLayoutGridIDs.contains { id in
        if id == Grid.OuterID {
          return true
        }
        if case .plain = state.grids[id]?.associatedWindow {
          return true
        }
        return false
      }
    builtBounds = bounds

    // The CoreGraphics path stays synchronous: its work happens inside
    // draw(in:), and it is the control the Metal path is measured against.
    guard !isCoreGraphics else {
      coreGraphicsLayer.update(renderInput: renderInput)
      coreGraphicsLayer.render()
      return
    }

    guard let metalSceneBuilder else {
      return
    }

    if isLayoutChange {
      surface.update(gridID: gridID, renderInput: sceneBuildQueue.buildNow(
        gridID: gridID,
        builder: metalSceneBuilder,
        snapshot: renderInput.snapshot,
        updates: renderInput.updates,
        bounds: bounds,
        scale: backingScale,
        redrawReceivedAt: renderContext.redrawReceivedAt,
      ))
      surface.requestSynchronousPresent()
      return
    }

    sceneBuildQueue.submit(
      gridID: gridID,
      target: surface,
      builder: metalSceneBuilder,
      snapshot: renderInput.snapshot,
      updates: renderInput.updates,
      bounds: bounds,
      scale: backingScale,
      redrawReceivedAt: renderContext.redrawReceivedAt,
    )
  }

  public func point(for event: NSEvent) -> IntegerPoint {
    point(at: event.locationInWindow)
  }

  public func point(at locationInWindow: NSPoint) -> IntegerPoint {
    guard let upsideDownTransform else {
      return .init()
    }
    let upsideDownLocation = convert(locationInWindow, from: nil)
      .applying(upsideDownTransform)
    return .init(
      // floor, not Int(): a drag past this view's edge produces negative
      // coordinates, and Int() truncates toward zero instead of down.
      column: Int((upsideDownLocation.x / state.font.cellWidth).rounded(.down)),
      row: Int((upsideDownLocation.y / state.font.cellHeight).rounded(.down)),
    )
  }

  public func windowFrame(forGridFrame gridFrame: IntegerRectangle) -> CGRect {
    guard let upsideDownTransform else {
      return .init()
    }
    let viewFrame = (gridFrame * state.font.cellSize)
      .applying(upsideDownTransform)
    return convert(viewFrame, to: nil)
  }

  public func report(
    mouseButton: String,
    action: String,
    with event: NSEvent,
  ) {
    guard state.isMouseUserInteractionEnabled else {
      return
    }
    let point = point(for: event)
    let modifier = event.modifierFlags.makeModifiers(isSpecialKey: false).joined()
    store.api.fastCall(APIFunctions.NvimInputMouse(
      button: mouseButton,
      action: action,
      modifier: modifier,
      grid: gridID,
      row: point.row,
      col: point.column,
    ))
  }

  public func beginScrollbarInteraction(with event: NSEvent) -> Bool {
    guard
      state.isMouseUserInteractionEnabled,
      let geometry = scrollbarGeometry,
      let windowID = state.viewports[gridID]?.windowID
    else {
      return false
    }
    return scrollbar.begin(
      at: convert(event.locationInWindow, from: nil),
      geometry: geometry,
      windowID: windowID,
    )
  }

  public func updateScrollbarHover(with event: NSEvent) -> Bool {
    guard state.isMouseUserInteractionEnabled, let geometry = scrollbarGeometry else {
      scrollbar.endHover()
      return false
    }
    return scrollbar.updateHover(
      at: convert(event.locationInWindow, from: nil),
      geometry: geometry,
    )
  }

  public func endScrollbarHover() {
    scrollbar.endHover()
  }

  public func updateScrollbarInteraction(with event: NSEvent) {
    guard let geometry = scrollbarGeometry, let windowID = state.viewports[gridID]?.windowID else {
      return
    }
    scrollbar.update(
      at: convert(event.locationInWindow, from: nil),
      geometry: geometry,
      windowID: windowID,
    )
  }

  public func endScrollbarInteraction() {
    scrollbar.endInteraction()
  }

  func markPresented() {
    guard !hasPresentedFrame else {
      return
    }
    hasPresentedFrame = true
    updateVisibility()
    onFirstFramePresented?()
  }

  /// Whole steps of trackpad travel. At speed 1, text follows the finger, as
  /// native scrolling does.
  private func preciseScrollSteps(for event: NSEvent) -> (lines: Int, columns: Int)? {
    let speed = UserDefaults.standard.scrollSpeed
    let linePoints = state.font.cellHeight / speed
    let columnPoints = state.font.cellWidth / speed

    if event.phase == .began {
      scrollAxis = .undecided
      xScrollTravel = 0
      yScrollTravel = 0
      xScrollRemainder = 0
      yScrollRemainder = 0
    }

    xScrollRemainder -= event.scrollingDeltaX
    yScrollRemainder -= event.scrollingDeltaY

    if scrollAxis == .undecided {
      xScrollTravel += abs(event.scrollingDeltaX)
      yScrollTravel += abs(event.scrollingDeltaY)
      if max(xScrollTravel, yScrollTravel) >= Self.scrollAxisLockThreshold {
        if yScrollTravel >= xScrollTravel * Self.scrollAxisLockRatio {
          scrollAxis = .vertical
        } else if xScrollTravel >= yScrollTravel * Self.scrollAxisLockRatio {
          scrollAxis = .horizontal
        } else {
          scrollAxis = .free
        }
      }
    }

    // What the pinned axis discards is not kept, so it cannot lurch the
    // moment the next gesture begins.
    switch scrollAxis {
    case .vertical:
      xScrollRemainder = 0
    case .horizontal:
      yScrollRemainder = 0
    case .free:
      break
    case .undecided:
      // Rounding would otherwise let a sideways twitch through before the
      // axis is known.
      return nil
    }

    // Rounded rather than truncated, so the text sits where the finger put it
    // to the nearest step, and turning back moves it back at once. What is
    // past the cap is dropped with the rest of the step.
    let columns = Int((xScrollRemainder / columnPoints).rounded())
    let lines = Int((yScrollRemainder / linePoints).rounded())
    xScrollRemainder -= Double(columns) * columnPoints
    yScrollRemainder -= Double(lines) * linePoints
    return (lines, columns)
  }

  private func renderScrollbar() {
    scrollbar.render(
      geometry: scrollbarGeometry,
      viewportUpdated: updates.updatedViewportGridIDs.contains(gridID),
    )
  }

  private func updateVisibility() {
    isHidden = isHiddenByState || !hasPresentedFrame
  }

  private func updateMetalPresentation() {
    surface.setGrid(gridID, isActive: window != nil && !isHiddenByState && renderingMode == false)
  }

  private func apply(backingScale scale: CGFloat) {
    guard backingScale != scale else {
      return
    }

    backingScale = scale
    layer!.contentsScale = scale
    coreGraphicsLayer.contentsScale = scale

    // The atlas is keyed by scale, and a scale change produces no grid update
    // of its own, so force a rebuild.
    builtBounds = nil
    setNeedsDisplay(bounds)
  }

  /// A window's text rows, between its margins. Side borders would scroll with
  /// the text, so a window with them does not animate.
  private func smoothScrollRows(of grid: Grid) -> Range<Int>? {
    guard UserDefaults.standard.isSmoothScrollingEnabled, grid.associatedWindow != nil else {
      return nil
    }
    let margins = renderContext.state.viewportMargins[gridID]
    guard margins?.left ?? 0 == 0, margins?.right ?? 0 == 0 else {
      return nil
    }
    let top = margins?.top ?? 0
    let bottom = grid.rowsCount - (margins?.bottom ?? 0)
    return top < bottom ? top ..< bottom : nil
  }

  private func makeRenderInput() -> GridRenderInput? {
    guard let grid = renderContext.state.grids[gridID] else {
      return nil
    }

    let upsideDownTransform = CGAffineTransform(scaleX: 1, y: -1)
      .translatedBy(x: 0, y: -bounds.height)

    return GridRenderInput(
      snapshot: .init(
        size: grid.size,
        drawRuns: grid.drawRuns,
        upsideDownTransform: upsideDownTransform,
        font: renderContext.state.font,
        appearance: renderContext.state.appearance,
        cursorBlinkingPhase: renderContext.state.cursorBlinkingPhase,
        isBusy: renderContext.state.isBusy,
        isWindowKey: renderContext.state.isWindowKey,
        scrollRows: smoothScrollRows(of: grid),
      ),
      updates: renderContext.updates,
      metalFrame: nil,
    )
  }
}
