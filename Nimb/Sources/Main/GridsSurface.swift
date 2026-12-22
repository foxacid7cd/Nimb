// SPDX-License-Identifier: MIT

import AppKit
import Metal
import NimbCore
import NimbRendering
import NimbState
import QuartzCore
import Synchronization

struct GridRenderInput: Sendable {
  let snapshot: GridDrawSnapshot
  let updates: State.Updates
  let metalFrame: GridPreparedMetalFrame?
  var redrawReceivedAt: CFTimeInterval? = nil
  /// Order of the snapshot, so a frame built late cannot replace a newer one.
  /// Zero for inputs that are never built out of order.
  var sequence = 0
}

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
public final nonisolated class GridsSurfaceLayer: CAMetalLayer {
  private struct MetalUniforms {
    var viewportSize: SIMD2<Float>
    var origin: SIMD2<Float>
    var scrollOffset: Float = 0
    var pass = Pass.atRest.rawValue
  }

  private enum Pass: Float {
    case atRest = 0
    case scrollRegion = 1
    case margins = 2
  }

  /// Eases a grid's text from where it was to where a scroll put it: a
  /// critically damped spring, so a scroll arriving mid-way carries on smoothly.
  private struct ScrollSpring {
    private static let scrollFrequency = 40.0
    private static let jumpFrequency = 30.0
    /// Seconds of motion a blurred frame gathers.
    private static let blurExposure = 0.016

    var offset: Double = 0
    var velocity: Double = 0
    var time: CFTimeInterval = 0
    var frequency = Self.scrollFrequency
    var isJump = false

    var isAtRest: Bool {
      offset == 0 && velocity == 0
    }

    /// Arrives at full speed and only slows down, as if the text had flown all the way.
    static func jump(from offset: Double, at now: CFTimeInterval) -> Self {
      .init(offset: offset, velocity: -jumpFrequency * offset, time: now, frequency: jumpFrequency, isJump: true)
    }

    func sample(at now: CFTimeInterval) -> (offset: Double, velocity: Double) {
      let elapsed = max(0, now - time)
      let decay = exp(-frequency * elapsed)
      let drift = velocity + frequency * offset
      return ((offset + drift * elapsed) * decay, (velocity - frequency * elapsed * drift) * decay)
    }

    /// How far a jump smears the text at `now`.
    func blurTravel(at now: CFTimeInterval) -> Double {
      isJump ? abs(sample(at: now).velocity) * Self.blurExposure : 0
    }

    mutating func move(by delta: Double, limit: Double, at now: CFTimeInterval) {
      let current = sample(at: now)
      offset = max(-limit, min(limit, current.offset + delta))
      velocity = current.velocity
      time = now
      frequency = Self.scrollFrequency
      isJump = false
    }

    /// The offset to draw now, in whole pixels. Comes to rest once it rounds
    /// to nothing and has slowed down.
    mutating func offset(at now: CFTimeInterval, scale: Double) -> Double {
      guard !isAtRest else {
        return 0
      }
      let current = sample(at: now)
      if abs(current.offset) * scale < 0.5, abs(current.velocity) * scale < 60 {
        self = .init()
        return 0
      }
      return (current.offset * scale).rounded() / scale
    }
  }

  /// One buffer per (kind, in-flight frame), so a frame cannot rewrite instance
  /// data the GPU is still reading. Depth matches the drawable pool.
  private final class MetalBufferCache {
    enum Kind: Int, CaseIterable {
      case backgroundQuads
      case decorationQuads
      case glyphs
      case cursorQuads
      case cursorGlyphs
      case rowOffsets
    }

    private struct Entry {
      let buffer: MTLBuffer
      let capacity: Int
      var revision: UInt64? = nil
    }

    private let device: MTLDevice
    private let depth: Int
    private var frameIndex = 0
    /// Indexed by `kind.rawValue * depth + frameIndex`.
    private var entries: [Entry?]

    init(device: MTLDevice, depth: Int) {
      self.device = device
      self.depth = depth
      entries = .init(repeating: nil, count: Kind.allCases.count * depth)
    }

    /// Moves to the next set of buffers. Call once per frame, before writing
    /// anything.
    func advance() {
      frameIndex = (frameIndex + 1) % depth
    }

    func buffer<T>(for values: [T], kind: Kind, revision: UInt64? = nil) -> MTLBuffer? {
      let length = MemoryLayout<T>.stride * values.count
      guard length > 0 else {
        return nil
      }

      let slot = kind.rawValue * depth + frameIndex
      if entries[slot]?.capacity ?? 0 < length {
        var capacity = max(4 * 1024, MemoryLayout<T>.stride)
        while capacity < length {
          capacity *= 2
        }

        guard let buffer = device.makeBuffer(length: capacity, options: .storageModeShared) else {
          return nil
        }
        entries[slot] = Entry(buffer: buffer, capacity: capacity)
      }

      guard var entry = entries[slot] else {
        return nil
      }

      if let revision, entry.revision == revision {
        renderStats.count(.metalBuffersReused)
        return entry.buffer
      }

      values.withUnsafeBytes { bytes in
        guard let baseAddress = bytes.baseAddress else {
          return
        }
        _ = measuringRenderStage("metal upload", .metalUpload) {
          memcpy(entry.buffer.contents(), baseAddress, length)
        }
      }
      renderStats.count(.uploadedBytes, by: length)
      entry.revision = revision
      entries[slot] = entry

      return entry.buffer
    }
  }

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

  private struct GridEntry {
    var input: GridRenderInput? = nil
    /// In the surface's points, origin at the bottom left.
    var frame = CGRect.zero
    var isActive = false
    var firstFrameGeneration = 0
    var hasSignalledFirstFrame = false
    var scrollSpring = ScrollSpring()
  }

  private struct State {
    var grids = [Grid.ID: GridEntry]()
    /// Back to front.
    var order = [Grid.ID]()
    var isActive = false
    var hasPendingFrame = false
    var isPresenting = false
    var redrawReceivedAt: CFTimeInterval? = nil
    var frameClock = GridFrameClock()
    var cursorAnimation = GridCursorAnimation()
    var cursorGridID: Grid.ID? = nil
    var isMotionBlurred = true
    var isCursorAnimated = true
    var cursorShader = CursorShader.glide
  }

  private struct DrawnCursor {
    let gridID: Grid.ID
    /// Bottom left, bottom right, top right and top left, in the surface's
    /// points, origin at the bottom left.
    let corners: [SIMD2<Double>]
    let color: SIMD4<Float>
    /// Where its trail ends, and how thick the trail is, in the same points.
    let tail: SIMD2<Double>
    let effectRadius: Double
    /// Mid-scroll, the offset it rides along with its text, and the scrolling
    /// rows it stays inside.
    let scrollOffset: CGFloat
    let scrollClip: CGRect?
    let shader: CursorShader
    let shaderTime: Float
  }

  private struct DrawnGrid {
    let id: Grid.ID
    let metalFrame: GridPreparedMetalFrame
    let frame: CGRect
    let firstFrameGeneration: Int?
    let scrollOffset: CGFloat
    /// How far to smear the scrolling rows, or 0.
    let blurTravel: CGFloat

    var isBlurred: Bool {
      blurTravel > 0 && scrollOffset != 0 && metalFrame.scrollRegion != nil
    }
  }

  /// The shader's MotionBlur.
  private struct MotionBlur {
    var top: Float
    var bottom: Float
    var travel: Float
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
  private nonisolated(unsafe) var bufferCaches = [Grid.ID: MetalBufferCache]()
  /// As large as the drawable, kept only while something is blurred.
  private nonisolated(unsafe) var blurSource: MTLTexture? = nil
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

  func setRefreshPeriod(_ period: CFTimeInterval) {
    state.withLock { $0.frameClock.refreshPeriod = period }
  }

  func setMotionBlurred(_ isBlurred: Bool) {
    state.withLock { $0.isMotionBlurred = isBlurred }
  }

  /// Off, the cursor jumps straight to where it goes.
  func setCursorAnimated(_ isAnimated: Bool) {
    state.withLock { $0.isCursorAnimated = isAnimated }
  }

  func setCursorShader(_ shader: CursorShader) {
    state.withLock { $0.cursorShader = shader }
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
    state.withLock { state in
      guard state.grids[gridID, default: .init()].frame != frame else {
        return
      }
      state.grids[gridID, default: .init()].frame = frame
      state.hasPendingFrame = true
    }
  }

  @MainActor
  func setGrid(_ gridID: Grid.ID, isActive: Bool) {
    state.withLock { state in
      guard state.grids[gridID, default: .init()].isActive != isActive else {
        return
      }
      state.grids[gridID, default: .init()].isActive = isActive
      state.hasPendingFrame = true
    }
  }

  @MainActor
  func setOrder(_ order: [Grid.ID]) {
    state.withLock { state in
      guard state.order != order else {
        return
      }
      state.order = order
      state.hasPendingFrame = true
    }
  }

  func resetFirstFrame(gridID: Grid.ID) {
    state.withLock { state in
      state.grids[gridID, default: .init()].firstFrameGeneration += 1
      state.grids[gridID, default: .init()].hasSignalledFirstFrame = false
    }
  }

  nonisolated func update(gridID: Grid.ID, renderInput: GridRenderInput?) {
    state.withLock { state in
      var entry = state.grids[gridID, default: .init()]
      if let renderInput, let current = entry.input, renderInput.sequence != 0, renderInput.sequence < current.sequence {
        return
      }
      entry.input = renderInput
      if let metalFrame = renderInput?.metalFrame {
        if let scrolledBy = metalFrame.scrolledBy, let region = metalFrame.scrollRegion {
          if metalFrame.isJump {
            entry.scrollSpring = .jump(from: -scrolledBy, at: CACurrentMediaTime())
          } else if scrolledBy != 0 {
            entry.scrollSpring.move(
              by: -scrolledBy,
              limit: region.upperBound - region.lowerBound,
              at: CACurrentMediaTime(),
            )
          }
        } else {
          entry.scrollSpring = .init()
        }
      }
      state.grids[gridID] = entry
      // Carries the cursor with the text it sits on, so only a move across the
      // text animates.
      if
        let textScroll = renderInput?.metalFrame?.textScroll,
        state.cursorGridID == gridID,
        let target = state.cursorAnimation.target,
        textScroll.rect.contains(CGPoint(x: target.midX - entry.frame.minX, y: target.midY - entry.frame.minY))
      {
        state.cursorAnimation.shift(by: .init(0, textScroll.shift))
      }
      if let redrawReceivedAt = renderInput?.redrawReceivedAt {
        state.redrawReceivedAt = min(state.redrawReceivedAt ?? redrawReceivedAt, redrawReceivedAt)
      }
    }
  }

  /// Presents the latest frames on the presentation queue.
  @MainActor
  func render() {
    let isCoalesced = state.withLock { state in
      defer { state.hasPendingFrame = true }
      return state.hasPendingFrame
    }
    if isCoalesced {
      renderStats.count(.coalescedMetalFrames)
    }
    schedulePresentation()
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
    state.withLock { $0.hasPendingFrame = false }
    presentationQueue.sync { }
    if jumpingCursor {
      state.withLock { $0.cursorAnimation = .init() }
    }
    guard
      state.withLock(\.isActive),
      drawableSize.width > 0,
      drawableSize.height > 0,
      let renderer = Self.metalRenderer,
      let drawable = nextDrawable()
    else {
      render()
      return
    }

    presentsWithTransaction = true
    let didRender = measuringRenderStage("display", .display) {
      renderWithMetal(renderer: renderer, drawable: drawable, waitsUntilScheduled: true)
    }
    presentsWithTransaction = false
    if didRender {
      renderStats.count(.presentedMetalFrames)
      CATransaction.flush()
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

  private func schedulePresentation() {
    let shouldStart = state.withLock { state in
      guard state.isActive, state.hasPendingFrame, !state.isPresenting else {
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
      guard state.isActive, state.hasPendingFrame else {
        state.isPresenting = false
        return false
      }
      state.hasPendingFrame = false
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
      state.hasPendingFrame = true
      state.isPresenting = false
    }
  }

  private func configureMetalLayer() {
    guard let metalRenderer = Self.metalRenderer else {
      return
    }

    device = metalRenderer.device
    pixelFormat = .bgra8Unorm
    // Stated rather than left to the default, because the buffer ring below is
    // sized to match it.
    maximumDrawableCount = Self.maximumFramesInFlight
    // The drawable is only ever a render target, so it can stay
    // framebuffer-only and keep lossless compression.
    framebufferOnly = true
    colorspace = Self.colorSpace
    isOpaque = false
  }

  /// The grids to draw, back to front, with the first frames this pass shows,
  /// and the cursor. Asks for another frame while anything is mid-animation.
  private func takeDrawnGrids(
    scale: CGFloat,
  )
    -> (grids: [DrawnGrid], cursor: DrawnCursor?, redrawReceivedAt: CFTimeInterval?)
  {
    state.withLock { state in
      let now = state.frameClock.nextFrameTime(at: CACurrentMediaTime())
      defer { state.redrawReceivedAt = nil }
      let grids = state.order.compactMap { id -> DrawnGrid? in
        guard
          var entry = state.grids[id],
          entry.isActive,
          let metalFrame = entry.input?.metalFrame,
          !entry.frame.isEmpty
        else {
          return nil
        }
        let blurTravel = state.isMotionBlurred ? entry.scrollSpring.blurTravel(at: now) : 0
        let scrollOffset = entry.scrollSpring.offset(at: now, scale: scale)
        state.grids[id] = entry
        if !entry.scrollSpring.isAtRest {
          state.hasPendingFrame = true
        }
        return .init(
          id: id,
          metalFrame: metalFrame,
          frame: entry.frame,
          firstFrameGeneration: entry.hasSignalledFirstFrame ? nil : entry.firstFrameGeneration,
          scrollOffset: scrollOffset,
          blurTravel: blurTravel * scale < 1 ? 0 : blurTravel,
        )
      }

      var cursor: DrawnCursor? = nil
      if
        let grid = grids.last(where: { $0.metalFrame.scene.cursor != nil }),
        let quad = grid.metalFrame.scene.cursor?.quad
      {
        let rowOffset = CGFloat(grid.metalFrame.scene.rowOffsets[GridMetalScene.cursorSlot].x)
        let minX = grid.frame.minX + CGFloat(quad.origin.x)
        let minY = grid.frame.minY + CGFloat(quad.origin.y) + rowOffset
        // Edges on whole pixels, so at rest it covers the pixels the quad did.
        let snapped = { (value: CGFloat) in (value * scale).rounded() / scale }
        let rect = CGRect(
          x: snapped(minX),
          y: snapped(minY),
          width: snapped(minX + CGFloat(quad.size.x)) - snapped(minX),
          height: snapped(minY + CGFloat(quad.size.y)) - snapped(minY),
        )
        state.cursorAnimation.move(to: rect, at: now, isAnimated: state.isCursorAnimated)
        state.cursorGridID = grid.id
        var corners = state.cursorAnimation.corners(at: now)
        if !state.cursorAnimation.isAtRest {
          state.hasPendingFrame = true
        }
        // A blink or busy_start hides it only once it has landed.
        guard grid.metalFrame.scene.cursor?.isHidden != true || !state.cursorAnimation.isAtRest else {
          return (grids, nil, state.redrawReceivedAt)
        }
        let isRiding = grid.scrollOffset != 0
          && grid.metalFrame.scene.rowOffsets[GridMetalScene.cursorSlot].y == GridMetalRowKind.scrolling.rawValue
        var scrollClip: CGRect? = nil
        var tail = state.cursorAnimation.tail
        if isRiding, let region = grid.metalFrame.scrollRegion {
          corners = corners.map { $0 + .init(0, grid.scrollOffset) }
          tail += .init(0, grid.scrollOffset)
          scrollClip = .init(
            x: grid.frame.minX,
            y: grid.frame.minY + region.lowerBound,
            width: grid.frame.width,
            height: region.upperBound - region.lowerBound,
          )
        }
        cursor = .init(
          gridID: grid.id,
          corners: corners,
          color: quad.color,
          tail: tail,
          effectRadius: min(rect.width, rect.height) / 2,
          scrollOffset: scrollClip == nil ? 0 : grid.scrollOffset,
          scrollClip: scrollClip,
          shader: state.cursorShader,
          shaderTime: Float(now.truncatingRemainder(dividingBy: 4096)),
        )
      }
      return (grids, cursor, state.redrawReceivedAt)
    }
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
    let (grids, cursor, redrawReceivedAt) = takeDrawnGrids(scale: scale)
    for grid in grids {
      bufferCache(for: grid.id, renderer: renderer).advance()
    }
    // The drawable rounds up to whole pixels, so its size in points is what
    // maps one point to exactly `scale` pixels. Taking bounds instead stretches
    // the scene by the rounded-up fraction, and every glyph quad the scene
    // builder snapped to the pixel grid lands off it, blurred by the sampler.
    let width = drawable.texture.width
    let height = drawable.texture.height
    let viewportSize = SIMD2<Float>(Float(CGFloat(width) / scale), Float(CGFloat(height) / scale))
    encodeBlurSource(
      grids.filter(\.isBlurred),
      viewportSize: viewportSize,
      scale: scale,
      textureSize: (width, height),
      renderer: renderer,
      commandBuffer: commandBuffer,
    )
    let renderPassDescriptor = MTLRenderPassDescriptor()
    renderPassDescriptor.colorAttachments[0].texture = drawable.texture
    renderPassDescriptor.colorAttachments[0].loadAction = .clear
    renderPassDescriptor.colorAttachments[0].storeAction = .store
    renderPassDescriptor.colorAttachments[0].clearColor = grids.first?.metalFrame.clearColor ?? .init()

    guard let renderEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: renderPassDescriptor) else {
      return false
    }

    for grid in grids {
      encode(
        grid,
        viewportSize: viewportSize,
        scale: scale,
        textureSize: (width, height),
        renderer: renderer,
        encoder: renderEncoder,
      )
    }
    if let cursor, let grid = grids.last(where: { $0.id == cursor.gridID }) {
      encode(
        cursor,
        in: grid,
        viewportSize: viewportSize,
        scale: scale,
        textureSize: (width, height),
        renderer: renderer,
        encoder: renderEncoder,
      )
    }
    renderEncoder.endEncoding()

    let firstFrames = grids.compactMap { grid in grid.firstFrameGeneration.map { (grid.id, $0) } }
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

  private func signalFirstFrames(_ firstFrames: [(Grid.ID, Int)]) {
    let signalled = state.withLock { state in
      firstFrames.compactMap { id, generation -> Grid.ID? in
        guard
          let entry = state.grids[id],
          entry.firstFrameGeneration == generation,
          !entry.hasSignalledFirstFrame
        else {
          return nil
        }
        state.grids[id]?.hasSignalledFirstFrame = true
        return id
      }
    }
    guard !signalled.isEmpty, let onFirstFrameReady else {
      return
    }
    Task { @MainActor in
      for id in signalled {
        onFirstFrameReady(id)
      }
    }
  }

  /// Fills the grid's frame with its background, replacing whatever is below,
  /// then draws its scene on top, clipped to the frame. Mid-scroll, the region
  /// is drawn offset and clipped to itself, and the margins around it apart.
  /// `onlyRegion` leaves the margins out, for the blur's source.
  private func encode(
    _ grid: DrawnGrid,
    onlyRegion: Bool = false,
    viewportSize: SIMD2<Float>,
    scale: CGFloat,
    textureSize: (width: Int, height: Int),
    renderer: GridMetalRenderer,
    encoder: MTLRenderCommandEncoder,
  ) {
    let regionRect = grid.metalFrame.scrollRegion.map { region in
      CGRect(
        x: grid.frame.minX,
        y: grid.frame.minY + region.lowerBound,
        width: grid.frame.width,
        height: region.upperBound - region.lowerBound,
      )
      .intersection(grid.frame)
    }
    let filledRect = onlyRegion ? regionRect ?? .null : grid.frame
    guard let frameScissor = scissorRect(filledRect, scale: scale, textureSize: textureSize) else {
      return
    }
    encoder.setScissorRect(frameScissor)

    let metalFrame = grid.metalFrame
    let uniforms = MetalUniforms(
      viewportSize: viewportSize,
      origin: .init(Float(grid.frame.minX), Float(grid.frame.minY)),
    )
    let bufferCache = bufferCache(for: grid.id, renderer: renderer)

    // One offset and kind per row slot; the shader adds the offset to every
    // instance carrying that slot, so a scrolled row keeps the instances it
    // already had.
    guard let rowOffsetsBuffer = bufferCache.buffer(
      for: metalFrame.scene.rowOffsets,
      kind: .rowOffsets,
      revision: metalFrame.staticRevision,
    ) else {
      return
    }

    let clearColor = metalFrame.clearColor
    var fill = GridMetalQuadInstance(
      origin: .zero,
      size: .init(Float(grid.frame.width), Float(grid.frame.height)),
      color: .init(Float(clearColor.red), Float(clearColor.green), Float(clearColor.blue), Float(clearColor.alpha)),
      rowSlot: 0,
    )
    var fillUniforms = uniforms
    encoder.setRenderPipelineState(renderer.fillPipelineState)
    encoder.setVertexBytes(&fill, length: MemoryLayout<GridMetalQuadInstance>.stride, index: 0)
    encoder.setVertexBytes(&fillUniforms, length: MemoryLayout<MetalUniforms>.stride, index: 1)
    encoder.setVertexBuffer(rowOffsetsBuffer, offset: 0, index: 2)
    encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)

    func encodeScene(_ pass: Pass) {
      var uniforms = uniforms
      uniforms.pass = pass.rawValue
      uniforms.scrollOffset = Float(grid.scrollOffset)
      encodeSceneInstances(
        metalFrame,
        uniforms: uniforms,
        renderer: renderer,
        bufferCache: bufferCache,
        rowOffsetsBuffer: rowOffsetsBuffer,
        encoder: encoder,
      )
    }

    guard grid.scrollOffset != 0, let region = metalFrame.scrollRegion, let regionRect else {
      encodeScene(.atRest)
      return
    }
    if let scissor = scissorRect(regionRect, scale: scale, textureSize: textureSize) {
      encoder.setScissorRect(scissor)
      if !onlyRegion, grid.isBlurred, let blurSource {
        var blur = MotionBlur(
          top: Float(scissor.y),
          bottom: Float(scissor.y + scissor.height),
          travel: Float(grid.blurTravel * scale),
        )
        // The fill above set up a quad over the whole grid.
        encoder.setRenderPipelineState(renderer.motionBlurPipelineState)
        encoder.setFragmentTexture(blurSource, index: 0)
        encoder.setFragmentBytes(&blur, length: MemoryLayout<MotionBlur>.stride, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
      } else {
        encodeScene(.scrollRegion)
      }
    }
    guard !onlyRegion else {
      return
    }
    let frame = grid.frame
    let margins: [CGRect] = [
      .init(x: frame.minX, y: frame.minY, width: frame.width, height: region.lowerBound),
      .init(x: frame.minX, y: frame.minY + region.upperBound, width: frame.width, height: frame.height - region.upperBound),
    ]
    for rect in margins {
      guard let scissor = scissorRect(rect.intersection(frame), scale: scale, textureSize: textureSize) else {
        continue
      }
      encoder.setScissorRect(scissor)
      encodeScene(.margins)
    }
  }

  /// Draws the scrolling rows of `grids` into `blurSource`, where the blur
  /// reads them from: a pass cannot sample the drawable it draws into.
  private func encodeBlurSource(
    _ grids: [DrawnGrid],
    viewportSize: SIMD2<Float>,
    scale: CGFloat,
    textureSize: (width: Int, height: Int),
    renderer: GridMetalRenderer,
    commandBuffer: MTLCommandBuffer,
  ) {
    guard !grids.isEmpty else {
      blurSource = nil
      return
    }
    if blurSource?.width != textureSize.width || blurSource?.height != textureSize.height {
      let descriptor = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .bgra8Unorm,
        width: textureSize.width,
        height: textureSize.height,
        mipmapped: false,
      )
      descriptor.usage = [.renderTarget, .shaderRead]
      descriptor.storageMode = .private
      blurSource = renderer.device.makeTexture(descriptor: descriptor)
    }
    let renderPassDescriptor = MTLRenderPassDescriptor()
    renderPassDescriptor.colorAttachments[0].texture = blurSource
    renderPassDescriptor.colorAttachments[0].loadAction = .clear
    renderPassDescriptor.colorAttachments[0].storeAction = .store
    guard blurSource != nil, let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: renderPassDescriptor) else {
      blurSource = nil
      return
    }
    for grid in grids {
      encode(
        grid,
        onlyRegion: true,
        viewportSize: viewportSize,
        scale: scale,
        textureSize: textureSize,
        renderer: renderer,
        encoder: encoder,
      )
    }
    encoder.endEncoding()
  }

  /// Draws the cursor above every grid, so on its way from one to another it
  /// crosses both, then the text under it, swapped in colour where it covers.
  private func encode(
    _ cursor: DrawnCursor,
    in grid: DrawnGrid,
    viewportSize: SIMD2<Float>,
    scale: CGFloat,
    textureSize: (width: Int, height: Int),
    renderer: GridMetalRenderer,
    encoder: MTLRenderCommandEncoder,
  ) {
    func drawablePoint(_ point: SIMD2<Double>) -> SIMD2<Float> {
      .init(Float(point.x * scale), Float((Double(viewportSize.y) - point.y) * scale))
    }
    let corners = cursor.corners
    var shape = GridMetalCursorShape(
      corners: (drawablePoint(corners[0]), drawablePoint(corners[1]), drawablePoint(corners[2]), drawablePoint(corners[3])),
      color: cursor.color,
      textureSize: .init(Float(textureSize.width), Float(textureSize.height)),
      tail: drawablePoint(cursor.tail),
      effectRadius: Float(cursor.effectRadius * scale),
      shader: cursor.shader,
      time: cursor.shaderTime,
    )
    var clipScissor: MTLScissorRect? = nil
    if let scrollClip = cursor.scrollClip {
      guard let scissor = scissorRect(scrollClip, scale: scale, textureSize: textureSize) else {
        return
      }
      clipScissor = scissor
    }
    encoder.setScissorRect(clipScissor ?? .init(x: 0, y: 0, width: textureSize.width, height: textureSize.height))
    encoder.setRenderPipelineState(renderer.cursorPipelineState)
    encoder.setVertexBytes(&shape, length: MemoryLayout<GridMetalCursorShape>.stride, index: 0)
    encoder.setFragmentBytes(&shape, length: MemoryLayout<GridMetalCursorShape>.stride, index: 0)
    encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)

    let metalFrame = grid.metalFrame
    let bufferCache = bufferCache(for: grid.id, renderer: renderer)
    guard
      let scissor = clipScissor ?? scissorRect(grid.frame, scale: scale, textureSize: textureSize),
      let rowOffsetsBuffer = bufferCache.buffer(
        for: metalFrame.scene.rowOffsets,
        kind: .rowOffsets,
        revision: metalFrame.staticRevision,
      )
    else {
      return
    }
    encoder.setScissorRect(scissor)
    var uniforms = MetalUniforms(viewportSize: viewportSize, origin: .init(Float(grid.frame.minX), Float(grid.frame.minY)))
    if cursor.scrollClip != nil {
      uniforms.scrollOffset = Float(cursor.scrollOffset)
      uniforms.pass = Pass.scrollRegion.rawValue
    }
    encodeGlyphInstances(
      metalFrame.scene.cursorGlyphs,
      kind: .cursorGlyphs,
      uniforms: uniforms,
      renderer: renderer,
      bufferCache: bufferCache,
      rowOffsetsBuffer: rowOffsetsBuffer,
      atlasTextures: metalFrame.atlasTextures,
      encoder: encoder,
      cursorShape: shape,
    )
  }

  /// A rect in the surface's points, origin at the bottom left, as a scissor in
  /// the drawable's pixels, origin at the top left.
  private func scissorRect(
    _ rect: CGRect,
    scale: CGFloat,
    textureSize: (width: Int, height: Int),
  )
  -> MTLScissorRect? {
    guard !rect.isNull else {
      return nil
    }
    let surfaceHeight = CGFloat(textureSize.height) / scale
    let minX = max(0, Int((rect.minX * scale).rounded()))
    let maxX = min(textureSize.width, Int((rect.maxX * scale).rounded()))
    let minY = max(0, Int(((surfaceHeight - rect.maxY) * scale).rounded()))
    let maxY = min(textureSize.height, Int(((surfaceHeight - rect.minY) * scale).rounded()))
    guard maxX > minX, maxY > minY else {
      return nil
    }
    return .init(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
  }

  private func encodeSceneInstances(
    _ metalFrame: GridPreparedMetalFrame,
    uniforms: MetalUniforms,
    renderer: GridMetalRenderer,
    bufferCache: MetalBufferCache,
    rowOffsetsBuffer: MTLBuffer,
    encoder: MTLRenderCommandEncoder,
  ) {
    encodeQuadInstances(
      metalFrame.scene.backgroundQuads,
      kind: .backgroundQuads,
      uniforms: uniforms,
      renderer: renderer,
      bufferCache: bufferCache,
      revision: metalFrame.staticRevision,
      rowOffsetsBuffer: rowOffsetsBuffer,
      encoder: encoder,
    )
    encodeQuadInstances(
      metalFrame.scene.decorationQuads,
      kind: .decorationQuads,
      uniforms: uniforms,
      renderer: renderer,
      bufferCache: bufferCache,
      revision: metalFrame.staticRevision,
      rowOffsetsBuffer: rowOffsetsBuffer,
      encoder: encoder,
    )
    encodeGlyphInstances(
      metalFrame.scene.glyphs,
      kind: .glyphs,
      uniforms: uniforms,
      renderer: renderer,
      bufferCache: bufferCache,
      revision: metalFrame.staticRevision,
      rowOffsetsBuffer: rowOffsetsBuffer,
      atlasTextures: metalFrame.atlasTextures,
      encoder: encoder,
    )
    // A filled cursor is drawn after every grid instead.
    guard metalFrame.scene.cursor == nil else {
      return
    }
    encodeQuadInstances(
      metalFrame.scene.cursorQuads,
      kind: .cursorQuads,
      uniforms: uniforms,
      renderer: renderer,
      bufferCache: bufferCache,
      rowOffsetsBuffer: rowOffsetsBuffer,
      encoder: encoder,
    )
    encodeGlyphInstances(
      metalFrame.scene.cursorGlyphs,
      kind: .cursorGlyphs,
      uniforms: uniforms,
      renderer: renderer,
      bufferCache: bufferCache,
      rowOffsetsBuffer: rowOffsetsBuffer,
      atlasTextures: metalFrame.atlasTextures,
      encoder: encoder,
    )
  }

  /// Per grid, so an unchanged grid's instance buffers stay uploaded.
  private func bufferCache(for gridID: Grid.ID, renderer: GridMetalRenderer) -> MetalBufferCache {
    if let bufferCache = bufferCaches[gridID] {
      return bufferCache
    }
    let bufferCache = MetalBufferCache(device: renderer.device, depth: Self.maximumFramesInFlight)
    bufferCaches[gridID] = bufferCache
    return bufferCache
  }

  private func encodeQuadInstances(
    _ instances: [GridMetalQuadInstance],
    kind: MetalBufferCache.Kind,
    uniforms: MetalUniforms,
    renderer: GridMetalRenderer,
    bufferCache: MetalBufferCache,
    revision: UInt64? = nil,
    rowOffsetsBuffer: MTLBuffer?,
    encoder: MTLRenderCommandEncoder,
  ) {
    guard
      !instances.isEmpty,
      let rowOffsetsBuffer,
      let buffer = bufferCache.buffer(for: instances, kind: kind, revision: revision)
    else {
      return
    }

    var uniforms = uniforms
    encoder.setRenderPipelineState(renderer.quadPipelineState)
    encoder.setVertexBuffer(buffer, offset: 0, index: 0)
    encoder.setVertexBytes(&uniforms, length: MemoryLayout<MetalUniforms>.stride, index: 1)
    encoder.setVertexBuffer(rowOffsetsBuffer, offset: 0, index: 2)
    encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: instances.count)
  }

  private func encodeGlyphInstances(
    _ glyphs: GridMetalGlyphs,
    kind: MetalBufferCache.Kind,
    uniforms: MetalUniforms,
    renderer: GridMetalRenderer,
    bufferCache: MetalBufferCache,
    revision: UInt64? = nil,
    rowOffsetsBuffer: MTLBuffer?,
    atlasTextures: [Int: MTLTexture],
    encoder: MTLRenderCommandEncoder,
    cursorShape: GridMetalCursorShape? = nil,
  ) {
    guard
      !glyphs.instances.isEmpty,
      let rowOffsetsBuffer,
      let buffer = bufferCache.buffer(for: glyphs.instances, kind: kind, revision: revision)
    else {
      return
    }

    var uniforms = uniforms
    if var cursorShape {
      encoder.setRenderPipelineState(renderer.cursorGlyphPipelineState)
      encoder.setFragmentBytes(&cursorShape, length: MemoryLayout<GridMetalCursorShape>.stride, index: 1)
    } else {
      encoder.setRenderPipelineState(renderer.glyphPipelineState)
    }
    encoder.setVertexBuffer(buffer, offset: 0, index: 0)
    encoder.setVertexBytes(&uniforms, length: MemoryLayout<MetalUniforms>.stride, index: 1)
    encoder.setVertexBuffer(rowOffsetsBuffer, offset: 0, index: 2)
    encoder.setFragmentSamplerState(renderer.glyphSamplerState, index: 0)
    for batch in glyphs.batches {
      guard let texture = atlasTextures[batch.page] else {
        continue
      }
      var isColor: UInt32 = texture.pixelFormat == .rgba8Unorm ? 1 : 0
      encoder.setFragmentTexture(texture, index: 0)
      encoder.setFragmentBytes(&isColor, length: MemoryLayout<UInt32>.size, index: 0)
      encoder.drawPrimitives(
        type: .triangleStrip,
        vertexStart: 0,
        vertexCount: 4,
        instanceCount: batch.count,
        baseInstance: batch.start,
      )
    }
  }
}
