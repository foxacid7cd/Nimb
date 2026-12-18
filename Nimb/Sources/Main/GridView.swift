// SPDX-License-Identifier: MIT

import Algorithms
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

  /// Most lines or columns one wheel event may ask Neovim to scroll. The
  /// remainder is dropped, so a hard flick cannot commit to a long redraw.
  static let maxScrollStep = 15

  /// How far a gesture must travel before it is pinned to an axis, so the
  /// first event alone does not decide it.
  private static let scrollAxisLockThreshold = 6.0

  /// How much one axis must lead the other to pin the gesture. Only a
  /// genuinely diagonal one stays unpinned.
  private static let scrollAxisLockRatio = 2.0

  /// Lines of content per cell of finger travel. Tuned by feel.
  private static let scrollLinesPerCell = 2.0

  /// Columns of content per cell of finger travel. One to one, as before.
  private static let scrollColumnsPerCell = 1.0

  /// Mirrors what `mousescroll` was last set to, so it is pushed only on
  /// change. Shared, since the option is global; nil until Nimb has set it.
  private static var appliedMouseScroll: (lines: Int, columns: Int)? = nil

  override public var frame: NSRect {
    didSet {
      gridLayer.frame = bounds
      gridLayer.updatePixelSize(presenting: false)
      coreGraphicsLayer.frame = bounds
    }
  }

  public var renderContext: RenderContext! = nil

  let gridID: Grid.ID
  var onFirstFramePresented: (() -> Void)? = nil

  private let store: Store
  private let gridLayer: GridLayer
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
  /// Whether the Metal layer has a frame to draw yet. A new grid is composited
  /// before its first drawable exists, which shows as a hole.
  private var hasPresentedFrame = false

  private var scrollAxis: ScrollAxis = .undecided
  private var xScrollingAccumulator: Double = 0
  private var xScrollingReported: Double = 0
  private var yScrollingAccumulator: Double = 0
  private var yScrollingReported: Double = 0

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

  public init(frame frameRect: NSRect, store: Store, gridID: Grid.ID) {
    self.store = store
    self.gridID = gridID
    metalSceneBuilder = GridMetalRenderer.shared.map(GridMetalSceneBuilder.init(renderer:))
    gridLayer = .init(store: store, gridID: gridID)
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

    gridLayer.frame = bounds
    gridLayer.updatePixelSize()
    gridLayer.delegate = self
    gridLayer.onFirstFrameReady = { [weak self] in
      self?.markPresented()
    }
    layer!.addSublayer(gridLayer)

    // Hidden until the first frame lands. Without this a new grid is on screen
    // for at least one compositor pass with no frame behind it.
    isHidden = true

    coreGraphicsLayer.frame = bounds
    coreGraphicsLayer.delegate = self
    coreGraphicsLayer.isHidden = true
    layer!.addSublayer(coreGraphicsLayer)

    layer!.addSublayer(scrollbar.layer)
  }

  @available(*, unavailable)
  public required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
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
  /// takes contentsScale as gospel for glyph rasterisation and drawable size.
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

    // One wheel event per gesture step, distance carried by `mousescroll`: a
    // redraw costs Neovim the same whatever the distance.
    let linePoints = state.font.cellHeight / Self.scrollLinesPerCell
    let columnPoints = state.font.cellWidth / Self.scrollColumnsPerCell

    if event.phase == .began {
      scrollAxis = .undecided
      xScrollingAccumulator = 0
      xScrollingReported = 0
      yScrollingAccumulator = 0
      yScrollingReported = 0
    }

    let momentumPhaseScrollingSpeedMultiplier = event.momentumPhase
      .rawValue == 0 ? 1 : 0.9
    xScrollingAccumulator -= event
      .scrollingDeltaX * momentumPhaseScrollingSpeedMultiplier
    yScrollingAccumulator -= event
      .scrollingDeltaY * momentumPhaseScrollingSpeedMultiplier

    // Only trackpads get pinned. A mouse wheel reports no gesture phases, so
    // there is nothing to scope a lock to, and its axes are discrete anyway.
    if event.hasPreciseScrollingDeltas, scrollAxis == .undecided {
      let travelledX = abs(xScrollingAccumulator)
      let travelledY = abs(yScrollingAccumulator)

      if max(travelledX, travelledY) >= Self.scrollAxisLockThreshold {
        if travelledY >= travelledX * Self.scrollAxisLockRatio {
          scrollAxis = .vertical
        } else if travelledX >= travelledY * Self.scrollAxisLockRatio {
          scrollAxis = .horizontal
        } else {
          scrollAxis = .free
        }
      }
    }

    // Whatever the pinned axis discards is marked as reported, so it cannot
    // accumulate quietly and lurch the moment the next gesture begins.
    switch scrollAxis {
    case .vertical:
      xScrollingReported = xScrollingAccumulator
    case .horizontal:
      yScrollingReported = yScrollingAccumulator
    case .free,
         .undecided:
      break
    }

    let xScrollingDelta = xScrollingAccumulator - xScrollingReported
    let yScrollingDelta = yScrollingAccumulator - yScrollingReported

    // Whole steps only; the remainder stays in the accumulator for the next
    // event rather than being rounded away.
    var columnsToScroll = Int(xScrollingDelta / columnPoints)
    var linesToScroll = Int(yScrollingDelta / linePoints)

    // Capped so one violent flick cannot ask for a scroll that takes Neovim
    // seconds to draw. The remainder is dropped, not queued.
    columnsToScroll = max(-Self.maxScrollStep, min(Self.maxScrollStep, columnsToScroll))
    linesToScroll = max(-Self.maxScrollStep, min(Self.maxScrollStep, linesToScroll))

    guard columnsToScroll != 0 || linesToScroll != 0 else {
      return
    }

    xScrollingReported += Double(columnsToScroll) * columnPoints
    yScrollingReported += Double(linesToScroll) * linePoints

    let modifier = event.modifierFlags.makeModifiers(isSpecialKey: false).joined()
    let point = point(for: event)

    // The option and the events go out in one write, in this order, so Neovim
    // has the distance before the step it applies to.
    var calls = [any APIFunction]()

    let verticalDistance = max(abs(linesToScroll), 1)
    let horizontalDistance = max(abs(columnsToScroll), 1)
    if Self.appliedMouseScroll.map({ $0 != (verticalDistance, horizontalDistance) }) ?? true {
      Self.appliedMouseScroll = (verticalDistance, horizontalDistance)
      calls.append(APIFunctions.NvimSetOptionValue(
        name: "mousescroll",
        value: .string("ver:\(verticalDistance),hor:\(horizontalDistance)"),
        opts: [:],
      ))
    }

    if columnsToScroll != 0 {
      calls.append(APIFunctions.NvimInputMouse(
        button: "wheel",
        action: columnsToScroll < 0 ? "left" : "right",
        modifier: modifier,
        grid: gridID,
        row: point.row,
        col: point.column,
      ))
    }
    if linesToScroll != 0 {
      calls.append(APIFunctions.NvimInputMouse(
        button: "wheel",
        action: linesToScroll < 0 ? "up" : "down",
        modifier: modifier,
        grid: gridID,
        row: point.row,
        col: point.column,
      ))
    }

    store.api.fastCallsTransaction(with: calls)
  }

  /// A new server starts from its own `mousescroll`.
  static func resetAppliedMouseScroll() {
    appliedMouseScroll = nil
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
    gridLayer.resetFirstFrame()
    updateVisibility()
  }

  public nonisolated func action(for layer: CALayer, forKey event: String) -> (any CAAction)? {
    NSNull()
  }

  public func render() {
    renderStats.count(.gridsVisited)
    let isCoreGraphics = state.debug.isCoreGraphicsRenderingEnabled
    gridLayer.setMaximumFramesPerSecond(window?.screen?.maximumFramesPerSecond ?? 60)

    // Kept in step with the editor background, so any moment the frame does
    // not cover shows the right colour instead of nothing.
    if updates.isAppearanceUpdated || !hasPresentedFrame {
      gridLayer.setBackground(state.appearance.defaultBackgroundColor)
    }
    renderScrollbar()

    // Only the Metal layer has nothing to show until it presents. The
    // CoreGraphics layer would wait for a frame that never comes.
    if isCoreGraphics || metalSceneBuilder == nil {
      markPresented()
    }

    // Compared against the mode in effect, not updates.isDebugUpdated, which is
    // false on the first render: the flag is restored, not toggled.
    let didSwitchRenderingMode = renderingMode != isCoreGraphics
    if didSwitchRenderingMode {
      renderingMode = isCoreGraphics
      // Each layer keeps what it last drew, so hide the outgoing one and make
      // the incoming one repaint from scratch.
      gridLayer.isHidden = isCoreGraphics
      coreGraphicsLayer.isHidden = !isCoreGraphics
      updateMetalPresentation()
    }

    guard let renderInput = makeRenderInput() else {
      builtBounds = nil
      gridLayer.update(renderInput: nil)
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
      gridLayer.update(renderInput: renderInput)
      gridLayer.render()
      return
    }

    if isLayoutChange {
      gridLayer.update(renderInput: GridSceneBuildQueue.shared.buildNow(
        gridID: gridID,
        builder: metalSceneBuilder,
        snapshot: renderInput.snapshot,
        updates: renderInput.updates,
        bounds: bounds,
        scale: max(gridLayer.contentsScale, 1),
        redrawReceivedAt: renderContext.redrawReceivedAt,
      ))
      gridLayer.presentSynchronously()
      return
    }

    GridSceneBuildQueue.shared.submit(
      gridID: gridID,
      target: gridLayer,
      builder: metalSceneBuilder,
      snapshot: renderInput.snapshot,
      updates: renderInput.updates,
      bounds: bounds,
      scale: max(gridLayer.contentsScale, 1),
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
    gridLayer.setPresentationActive(window != nil && !isHiddenByState && renderingMode == false)
  }

  private func markPresented() {
    guard !hasPresentedFrame else {
      return
    }
    hasPresentedFrame = true
    updateVisibility()
    onFirstFramePresented?()
  }

  private func apply(backingScale scale: CGFloat) {
    guard gridLayer.contentsScale != scale else {
      return
    }

    layer!.contentsScale = scale
    gridLayer.contentsScale = scale
    gridLayer.updatePixelSize()
    coreGraphicsLayer.contentsScale = scale

    // The atlas is keyed by scale, and a scale change produces no grid update
    // of its own, so force a rebuild.
    builtBounds = nil
    setNeedsDisplay(bounds)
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
      ),
      updates: renderContext.updates,
      metalFrame: nil,
    )
  }
}
