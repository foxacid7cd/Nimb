// SPDX-License-Identifier: MIT

import AppKit
import Metal
import NimbCore
import NimbRendering
import NimbState
import QuartzCore
import Synchronization

/// Hosts the one Metal layer every grid is drawn into, behind the grid views.
final class GridsSurfaceView: NSView {
  let surfaceLayer = GridsSurfaceLayer()

  private var backingScale: CGFloat = 0
  private var screenObserver: (any NSObjectProtocol)? = nil

  override init(frame frameRect: NSRect) {
    super.init(frame: frameRect)
    wantsLayer = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func makeBackingLayer() -> CALayer {
    surfaceLayer
  }

  override func hitTest(_: NSPoint) -> NSView? {
    nil
  }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    surfaceLayer.updateDrawableSize(pointSize: newSize, scale: backingScale, presenting: false)
  }

  override func viewDidMoveToWindow() {
    super.viewDidMoveToWindow()
    if let scale = window?.backingScaleFactor {
      apply(backingScale: scale)
    }
    surfaceLayer.setActive(window != nil)
    if let screenObserver {
      NotificationCenter.default.removeObserver(screenObserver)
    }
    screenObserver = window.map { window in
      NotificationCenter.default.addObserver(
        forName: NSWindow.didChangeScreenNotification,
        object: window,
        queue: .main,
      ) { [weak self] _ in
        MainActor.assumeIsolated {
          self?.updateRefreshPeriod()
        }
      }
    }
    updateRefreshPeriod()
  }

  override func viewDidChangeBackingProperties() {
    super.viewDidChangeBackingProperties()
    if let scale = window?.backingScaleFactor {
      apply(backingScale: scale)
    }
  }

  private func updateRefreshPeriod() {
    if let framesPerSecond = window?.screen?.maximumFramesPerSecond, framesPerSecond > 0 {
      surfaceLayer.setRefreshPeriod(1 / Double(framesPerSecond))
    }
  }

  private func apply(backingScale scale: CGFloat) {
    guard backingScale != scale else {
      return
    }
    backingScale = scale
    surfaceLayer.contentsScale = scale
    surfaceLayer.updateDrawableSize(pointSize: bounds.size, scale: scale)
  }
}

/// Draws every visible grid into one drawable per frame, back to front, each
/// clipped to its frame, so the window composites one surface however many
/// grids changed. Stays off the main actor: CALayer's initialisers are
/// nonisolated in the SDK.
public final nonisolated class GridsSurfaceLayer: CAMetalLayer, GridRenderTarget {
  /// When the surface's last frame reached the screen.
  private final class PresentClock: Sendable {
    /// Longer gaps mean the grids stopped changing, not that a frame was late.
    private static let continuityLimit: CFTimeInterval = 0.25

    private let lastPresentedTime = Mutex<CFTimeInterval>(0)

    func record(presentedTime: CFTimeInterval) {
      let previous = lastPresentedTime.withLock { value in
        defer { value = presentedTime }
        return value
      }
      let interval = presentedTime - previous
      if previous > 0, interval > 0, interval < Self.continuityLimit {
        renderStats.recordPresentInterval(seconds: interval)
      }
    }
  }

  private struct State {
    var surface = GridSurfaceState()
    var isActive = false
    var isPresenting = false
  }

  private static let metalRenderer = GridMetalRenderer.shared
  private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
  /// Two, since frames arriving at display rate otherwise queue a third drawable
  /// and a frame of latency. Also the depth of the instance buffer ring.
  private static let maximumFramesInFlight = 2

  /// Called once a grid's first frame has finished rendering.
  nonisolated(unsafe) var onFirstFrameReady: (@MainActor @Sendable (Grid.ID) -> Void)? = nil

  private let state = Mutex(State())
  /// Only touched while presenting, which the presentation queue serialises.
  private nonisolated(unsafe) let surfaceRenderer = GridSurfaceRenderer(framesInFlight: maximumFramesInFlight)
  private let presentClock = PresentClock()
  @MainActor private var isSynchronousPresentRequested = false
  /// nextDrawable() blocks until the compositor frees a drawable, which paces
  /// presentation without holding up the main thread.
  private let presentationQueue = DispatchQueue(label: "foxacid7cd.Nimb.GridsSurfaceLayer.presentation", qos: .userInteractive)

  override public init(layer: Any) {
    super.init(layer: layer)
    configureMetalLayer()
  }

  override init() {
    super.init()
    configureMetalLayer()

    masksToBounds = true
    // Until the frame for a new size arrives, the last one stays at scale in
    // the top-left, where row 0 is, rather than being stretched to fit.
    contentsGravity = .topLeft
    drawsAsynchronously = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  public nonisolated func update(gridID: Grid.ID, renderInput: GridRenderInput?) {
    state.withLock { $0.surface.update(gridID: gridID, with: renderInput, at: CACurrentMediaTime()) }
  }

  /// Presents the latest frames on the presentation queue.
  @MainActor
  public func render() {
    let isCoalesced = state.withLock { state in
      defer { state.surface.hasPendingFrame = true }
      return state.surface.hasPendingFrame
    }
    if isCoalesced {
      renderStats.count(.coalescedMetalFrames)
    }
    schedulePresentation()
  }

  func setRefreshPeriod(_ period: CFTimeInterval) {
    state.withLock { $0.surface.refreshPeriod = period }
  }

  func setMotionBlurred(_ isBlurred: Bool) {
    state.withLock { $0.surface.isMotionBlurred = isBlurred }
  }

  func setFloatEffects(_ effects: GridSurfaceState.FloatEffects) {
    state.withLock { $0.surface.floatEffects = effects }
  }

  /// Off, the cursor jumps straight to where it goes.
  func setCursorAnimated(_ isAnimated: Bool) {
    state.withLock { $0.surface.isCursorAnimated = isAnimated }
  }

  func setCursorShader(_ shader: CursorShader) {
    state.withLock { $0.surface.cursorShader = shader }
  }

  @MainActor
  func setActive(_ active: Bool) {
    state.withLock { $0.isActive = active }
    schedulePresentation()
  }

  /// The setters below leave presenting to flush(), so a layout change shows
  /// its new frames together with the scenes built for them.
  @MainActor
  func setGrid(_ gridID: Grid.ID, frame: CGRect) {
    state.withLock { $0.surface.setGrid(gridID, frame: frame) }
  }

  @MainActor
  func setGrid(_ gridID: Grid.ID, isActive: Bool) {
    state.withLock { $0.surface.setGrid(gridID, isActive: isActive) }
  }

  @MainActor
  func setOrder(_ order: [Grid.ID], floats: [Grid.ID: GridSurfaceState.FloatKind], cellSize: CGSize) {
    state.withLock { $0.surface.setOrder(order, floats: floats, cellSize: cellSize) }
  }

  func resetFirstFrame(gridID: Grid.ID) {
    state.withLock { $0.surface.resetFirstFrame(gridID: gridID) }
  }

  /// For frames that change the layout: the next flush() presents in the
  /// transaction that moves and resizes the grid views.
  @MainActor
  func requestSynchronousPresent() {
    isSynchronousPresentRequested = true
  }

  /// Presents what this render pass changed: synchronously, in the Core
  /// Animation transaction that moves and resizes the grid views, when a layout
  /// change asked for it, so nothing stale shows between the two. Otherwise, or
  /// when it cannot, on the queue. `jumpingCursor` puts the cursor in place at
  /// once, for a resize that moves it without it leaving its text.
  @MainActor
  func flush(jumpingCursor: Bool = false) {
    guard isSynchronousPresentRequested else {
      schedulePresentation()
      return
    }
    isSynchronousPresentRequested = false
    // On the queue, or the frames of a running animation take every drawable
    // until it ends.
    let didPresent = presentationQueue.sync {
      presentInTransaction(jumpingCursor: jumpingCursor)
    }
    if didPresent {
      // Carries on a scroll animation this frame started.
      schedulePresentation()
    } else {
      render()
    }
  }

  /// A frame change leaves presenting to the render that follows it, which
  /// does so in step with the change.
  @MainActor
  func updateDrawableSize(pointSize: CGSize, scale: CGFloat, presenting: Bool = true) {
    let scale = max(scale, 1)
    drawableSize = .init(
      width: ceil(pointSize.width * scale),
      height: ceil(pointSize.height * scale),
    )
    if presenting {
      render()
    }
  }

  /// Painted behind the drawable, so the only moments it shows -- before the
  /// first frame, and gaps during a resize -- are not transparent.
  func setBackground(_ color: Color) {
    backgroundColor = color.appKit.cgColor
  }

  private func presentInTransaction(jumpingCursor: Bool) -> Bool {
    state.withLock { state in
      state.surface.hasPendingFrame = false
      if jumpingCursor {
        state.surface.resetCursorAnimation()
      }
    }
    guard
      state.withLock(\.isActive),
      drawableSize.width > 0,
      drawableSize.height > 0,
      let renderer = Self.metalRenderer,
      let drawable = nextDrawable()
    else {
      return false
    }

    presentsWithTransaction = true
    let didRender = measuringRenderStage("display", .display) {
      renderWithMetal(renderer: renderer, drawable: drawable, waitsUntilScheduled: true)
    }
    presentsWithTransaction = false
    guard didRender else {
      return false
    }
    renderStats.count(.presentedMetalFrames)
    CATransaction.flush()
    return true
  }

  private func schedulePresentation() {
    let shouldStart = state.withLock { state in
      guard state.isActive, state.surface.hasPendingFrame, !state.isPresenting else {
        return false
      }
      state.isPresenting = true
      return true
    }
    if shouldStart {
      nonisolated(unsafe) let layer = self
      presentationQueue.async {
        layer.presentPendingFrames()
      }
    }
  }

  /// Presents as soon as a scene is ready rather than on a display link, which
  /// added several frames of latency. Scenes arriving meanwhile collapse into
  /// the latest ones. One frame per turn of the queue, so a synchronous
  /// present can get in between the frames of a scroll animation.
  private func presentPendingFrames() {
    let hasPendingFrame = state.withLock { state in
      guard state.isActive, state.surface.hasPendingFrame else {
        state.isPresenting = false
        return false
      }
      state.surface.hasPendingFrame = false
      return true
    }
    guard hasPendingFrame else {
      return
    }
    guard
      drawableSize.width > 0,
      drawableSize.height > 0,
      let renderer = Self.metalRenderer
    else {
      deferPresentation()
      return
    }

    let didRender = measuringRenderStage("display", .display) {
      guard let drawable = nextDrawable() else {
        return false
      }
      return renderWithMetal(renderer: renderer, drawable: drawable)
    }
    guard didRender else {
      deferPresentation()
      return
    }
    renderStats.count(.presentedMetalFrames)
    nonisolated(unsafe) let layer = self
    presentationQueue.async {
      layer.presentPendingFrames()
    }
  }

  /// Keeps the frame for the next trigger, such as the resize a size mismatch
  /// implies, instead of retrying it in a loop.
  private func deferPresentation() {
    state.withLock { state in
      state.surface.hasPendingFrame = true
      state.isPresenting = false
    }
  }

  private func configureMetalLayer() {
    guard let metalRenderer = Self.metalRenderer else {
      return
    }

    device = metalRenderer.device
    pixelFormat = .bgra8Unorm
    // Stated rather than left to the default, because the renderer's buffer ring
    // is sized to match it.
    maximumDrawableCount = Self.maximumFramesInFlight
    // The drawable is only ever a render target, so it can stay
    // framebuffer-only and keep lossless compression.
    framebufferOnly = true
    colorspace = Self.colorSpace
    isOpaque = false
  }

  private func renderWithMetal(
    renderer: GridMetalRenderer,
    drawable: CAMetalDrawable,
    waitsUntilScheduled: Bool = false,
  )
  -> Bool {
    guard
      drawable.texture.width == Int(drawableSize.width),
      drawable.texture.height == Int(drawableSize.height),
      let commandBuffer = renderer.commandQueue.makeCommandBuffer()
    else {
      return false
    }

    let scale = max(contentsScale, 1)
    // The drawable rounds up to whole pixels, so its size in points is what
    // maps one point to exactly `scale` pixels. Taking bounds instead stretches
    // the scene by the rounded-up fraction, and every glyph quad the scene
    // builder snapped to the pixel grid lands off it, blurred by the sampler.
    let width = drawable.texture.width
    let height = drawable.texture.height
    let surfaceSize = CGSize(width: CGFloat(width) / scale, height: CGFloat(height) / scale)
    let frame = state.withLock { $0.surface.takeFrame(at: CACurrentMediaTime(), scale: scale, surfaceSize: surfaceSize) }
    guard surfaceRenderer.encode(
      frame,
      into: drawable.texture,
      scale: scale,
      renderer: renderer,
      commandBuffer: commandBuffer,
    ) else {
      return false
    }

    let redrawReceivedAt = frame.redrawReceivedAt
    let firstFrames = frame.allGrids.compactMap { grid in grid.firstFrameGeneration.map { (id: grid.id, generation: $0) } }
    if !firstFrames.isEmpty {
      nonisolated(unsafe) let layer = self
      commandBuffer.addCompletedHandler { buffer in
        guard buffer.status == .completed else {
          return
        }
        layer.signalFirstFrames(firstFrames)
      }
    }
    if renderStats.isEnabled {
      let presentClock = presentClock
      let submittedAt = CACurrentMediaTime()
      drawable.addPresentedHandler { drawable in
        let presentedTime = drawable.presentedTime
        guard presentedTime > 0 else {
          renderStats.count(.droppedMetalFrames)
          return
        }
        presentClock.record(presentedTime: presentedTime)
        if let redrawReceivedAt, presentedTime > redrawReceivedAt {
          renderStats.recordPresentationLatency(
            seconds: presentedTime - redrawReceivedAt,
            submittedAfter: submittedAt - redrawReceivedAt,
          )
        }
      }
    }
    commandBuffer.commit()
    // presentsWithTransaction requires the work to be scheduled first.
    if waitsUntilScheduled {
      commandBuffer.waitUntilScheduled()
    }
    drawable.present()

    return true
  }

  private func signalFirstFrames(_ firstFrames: [(id: Grid.ID, generation: Int)]) {
    let signalled = state.withLock { $0.surface.signalFirstFrames(firstFrames) }
    guard !signalled.isEmpty, let onFirstFrameReady else {
      return
    }
    Task { @MainActor in
      for id in signalled {
        onFirstFrameReady(id)
      }
    }
  }
}
