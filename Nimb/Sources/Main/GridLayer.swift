// SPDX-License-Identifier: MIT

import Algorithms
import AppKit
import Collections
import CustomDump
import Metal
import NimbCore
import NimbState
import QuartzCore
import Synchronization

struct GridDrawSnapshot: Sendable {
  let size: IntegerSize
  let drawRuns: GridDrawRuns
  let upsideDownTransform: CGAffineTransform
  let font: Font
  let appearance: Appearance
  let cursorBlinkingPhase: Bool
  let isBusy: Bool
  let isWindowKey: Bool
}

struct GridRenderInput: Sendable {
  let snapshot: GridDrawSnapshot
  let updates: State.Updates
  let metalFrame: GridPreparedMetalFrame?
  var redrawReceivedAt: CFTimeInterval? = nil
  /// Order of the snapshot, so a frame built late cannot replace a newer one.
  /// Zero for inputs that are never built out of order.
  var sequence = 0
}

/// Stays off the main actor: CALayer's initialisers and draw(in:) are
/// nonisolated in the SDK, so an isolated subclass cannot override them.
public nonisolated class GridLayer: CAMetalLayer {
  private struct MetalUniforms {
    var viewportSize: SIMD2<Float>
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

  /// When this layer's last frame reached the screen.
  private final class PresentClock: Sendable {
    /// Longer gaps mean the grid stopped changing, not that a frame was late.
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

  private final class FirstFrameState: Sendable {
    private let value = Mutex((generation: 0, hasSignalled: false))

    var generation: Int {
      value.withLock(\.generation)
    }

    func reset() {
      value.withLock { state in
        state.generation += 1
        state.hasSignalled = false
      }
    }

    func shouldSignal(generation: Int) -> Bool {
      value.withLock { state in
        guard state.generation == generation, !state.hasSignalled else {
          return false
        }
        state.hasSignalled = true
        return true
      }
    }
  }

  private struct Presentation {
    var isActive = false
    var hasPendingFrame = false
    var isPresenting = false
  }

  private static let metalRenderer = GridMetalRenderer.shared
  private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
  /// Two, since frames arriving at display rate otherwise queue a third drawable
  /// and a frame of latency. Also the depth of the instance buffer ring.
  private static let maximumFramesInFlight = 2

  @MainActor private static var hasUncommittedPresent = Set<ObjectIdentifier>()

  /// Called after this layer's first frame finishes rendering.
  nonisolated(unsafe) var onFirstFrameReady: (@MainActor @Sendable () -> Void)? = nil

  private let gridID: Grid.ID
  private let store: Store
  private nonisolated let isolatedRenderInput = Mutex<GridRenderInput?>(nil)
  private var metalBufferCache: MetalBufferCache? = nil
  private let firstFrameState = FirstFrameState()
  private let presentClock = PresentClock()
  private let presentation = Mutex(Presentation())
  /// nextDrawable() blocks until the compositor frees a drawable, which paces
  /// presentation without holding up the main thread.
  private let presentationQueue = DispatchQueue(label: "foxacid7cd.Nimb.GridLayer.presentation", qos: .userInteractive)

  override public init(layer: Any) {
    let gridLayer = layer as! GridLayer
    gridID = gridLayer.gridID
    store = gridLayer.store
    super.init(layer: layer)

    configureMetalLayer()
  }

  @MainActor
  init(
    store: Store,
    gridID: Grid.ID,
  ) {
    self.store = store
    self.gridID = gridID
    super.init()

    configureMetalLayer()

    masksToBounds = true
    // Until the frame for a new size arrives, the last one stays at scale in
    // the top-left, where row 0 is, rather than being stretched to fit.
    contentsGravity = .topLeft
    drawsAsynchronously = true
    needsDisplayOnBoundsChange = Self.metalRenderer == nil
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override public func draw(in ctx: CGContext) {
    guard let snapshot = makeDrawSnapshot() else {
      return
    }

    GridCoreGraphicsRenderer.draw(
      snapshot: snapshot,
      in: ctx,
      clipRect: ctx.boundingBoxOfClipPath,
    )
  }

  /// Commits what this pass presented together with the frame changes, so the
  /// next pass starts a transaction of its own.
  @MainActor
  static func commitSynchronousPresents() {
    guard !hasUncommittedPresent.isEmpty else {
      return
    }
    CATransaction.flush()
    hasUncommittedPresent.removeAll()
  }

  @MainActor
  func setPresentationActive(_ active: Bool) {
    presentation.withLock { $0.isActive = active }
    schedulePresentation()
  }

  @MainActor
  func render() {
    guard let input = currentRenderInput() else {
      return
    }
    guard input.metalFrame != nil else {
      presentation.withLock { $0.hasPendingFrame = false }
      setNeedsDisplay()
      return
    }

    let isCoalesced = presentation.withLock { state in
      defer { state.hasPendingFrame = true }
      return state.hasPendingFrame
    }
    if isCoalesced {
      renderStats.count(.coalescedMetalFrames)
    }
    schedulePresentation()
  }

  func resetFirstFrame() {
    firstFrameState.reset()
  }

  nonisolated func update(renderInput: GridRenderInput?) {
    isolatedRenderInput.withLock { current in
      if let renderInput, let current, renderInput.sequence != 0, renderInput.sequence < current.sequence {
        return
      }
      current = renderInput
    }
  }

  /// A frame change leaves presenting to the render that follows it, which
  /// does so in step with the change.
  @MainActor
  func updateDrawableSize(presenting: Bool = true) {
    let scale = max(contentsScale, 1)
    drawableSize = .init(
      width: ceil(bounds.width * scale),
      height: ceil(bounds.height * scale),
    )
    if presenting {
      schedulePresentation()
    }
  }

  /// For frames that change the layout: presented in the Core Animation
  /// transaction that moves and resizes the grids, so nothing stale shows
  /// between the two. Falls back to the queue when it cannot.
  @MainActor
  func presentSynchronously() {
    // A drawable presented this way stays unavailable until its transaction
    // commits, so a second one before then would wait out nextDrawable()'s
    // one-second timeout on this thread.
    guard !Self.hasUncommittedPresent.contains(ObjectIdentifier(self)) else {
      render()
      return
    }
    presentation.withLock { $0.hasPendingFrame = false }
    presentationQueue.sync { }
    guard
      presentation.withLock(\.isActive),
      drawableSize.width > 0,
      drawableSize.height > 0,
      let renderer = Self.metalRenderer,
      let input = currentRenderInput(),
      let metalFrame = input.metalFrame,
      let drawable = nextDrawable()
    else {
      render()
      return
    }

    presentsWithTransaction = true
    defer { presentsWithTransaction = false }
    let didRender = measuringRenderStage("display", .display) {
      renderWithMetal(
        metalFrame: metalFrame,
        renderer: renderer,
        drawable: drawable,
        redrawReceivedAt: input.redrawReceivedAt,
        waitsUntilScheduled: true,
      )
    }
    if didRender {
      renderStats.count(.presentedMetalFrames)
      Self.hasUncommittedPresent.insert(ObjectIdentifier(self))
    } else {
      render()
    }
  }

  /// Painted behind the drawable, so the only moments it shows -- before the
  /// first frame, and gaps during a resize -- are not transparent.
  func setBackground(_ color: Color) {
    backgroundColor = color.appKit.cgColor
  }

  private func schedulePresentation() {
    let shouldStart = presentation.withLock { state in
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
  /// the latest one.
  private func presentPendingFrames() {
    while
      presentation.withLock({ state in
        guard state.isActive, state.hasPendingFrame else {
          state.isPresenting = false
          return false
        }
        state.hasPendingFrame = false
        return true
      })
    {
      guard
        drawableSize.width > 0,
        drawableSize.height > 0,
        let renderer = Self.metalRenderer,
        let input = currentRenderInput(),
        let metalFrame = input.metalFrame
      else {
        deferPresentation()
        return
      }

      let didRender = measuringRenderStage("display", .display) {
        guard let drawable = nextDrawable() else {
          return false
        }
        return renderWithMetal(
          metalFrame: metalFrame,
          renderer: renderer,
          drawable: drawable,
          redrawReceivedAt: input.redrawReceivedAt,
        )
      }
      guard didRender else {
        deferPresentation()
        return
      }
      renderStats.count(.presentedMetalFrames)
    }
  }

  /// Keeps the frame for the next trigger, such as the resize a size mismatch
  /// implies, instead of retrying it in a loop.
  private func deferPresentation() {
    presentation.withLock { state in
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

  private func makeDrawSnapshot() -> GridDrawSnapshot? {
    isolatedRenderInput.withLock { $0?.snapshot }
  }

  private func currentRenderInput() -> GridRenderInput? {
    isolatedRenderInput.withLock { $0 }
  }

  private func renderWithMetal(
    metalFrame: GridPreparedMetalFrame,
    renderer: GridMetalRenderer,
    drawable: CAMetalDrawable,
    redrawReceivedAt: CFTimeInterval?,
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

    let renderPassDescriptor = MTLRenderPassDescriptor()
    renderPassDescriptor.colorAttachments[0].texture = drawable.texture
    renderPassDescriptor.colorAttachments[0].loadAction = .clear
    renderPassDescriptor.colorAttachments[0].storeAction = .store
    renderPassDescriptor.colorAttachments[0].clearColor = metalFrame.clearColor

    guard let renderEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: renderPassDescriptor) else {
      return false
    }

    // The drawable rounds up to whole pixels, so its size in points is what
    // maps one point to exactly `scale` pixels. Taking bounds instead stretches
    // the scene by the rounded-up fraction, and every glyph quad the scene
    // builder snapped to the pixel grid lands off it, blurred by the sampler.
    let scale = max(contentsScale, 1)
    let uniforms = MetalUniforms(
      viewportSize: .init(
        Float(CGFloat(drawable.texture.width) / scale),
        Float(CGFloat(drawable.texture.height) / scale),
      ),
    )
    let bufferCache = prepareBufferCache(renderer: renderer)
    bufferCache.advance()

    // One float per row slot; the shader adds it to every instance carrying
    // that slot, so a scrolled row keeps the instances it already had.
    let rowOffsetsBuffer = bufferCache.buffer(
      for: metalFrame.scene.rowOffsets,
      kind: .rowOffsets,
      revision: metalFrame.staticRevision,
    )

    encodeQuadInstances(
      metalFrame.scene.backgroundQuads,
      kind: .backgroundQuads,
      uniforms: uniforms,
      renderer: renderer,
      bufferCache: bufferCache,
      revision: metalFrame.staticRevision,
      rowOffsetsBuffer: rowOffsetsBuffer,
      encoder: renderEncoder,
    )
    encodeQuadInstances(
      metalFrame.scene.decorationQuads,
      kind: .decorationQuads,
      uniforms: uniforms,
      renderer: renderer,
      bufferCache: bufferCache,
      revision: metalFrame.staticRevision,
      rowOffsetsBuffer: rowOffsetsBuffer,
      encoder: renderEncoder,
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
      encoder: renderEncoder,
    )
    encodeQuadInstances(metalFrame.scene.cursorQuads, kind: .cursorQuads, uniforms: uniforms, renderer: renderer, bufferCache: bufferCache, rowOffsetsBuffer: rowOffsetsBuffer, encoder: renderEncoder)
    encodeGlyphInstances(
      metalFrame.scene.cursorGlyphs,
      kind: .cursorGlyphs,
      uniforms: uniforms,
      renderer: renderer,
      bufferCache: bufferCache,
      rowOffsetsBuffer: rowOffsetsBuffer,
      atlasTextures: metalFrame.atlasTextures,
      encoder: renderEncoder,
    )
    renderEncoder.endEncoding()

    let firstFrameState = firstFrameState
    let generation = firstFrameState.generation
    let onFirstFrameReady = onFirstFrameReady
    commandBuffer.addCompletedHandler { buffer in
      guard
        buffer.status == .completed,
        firstFrameState.shouldSignal(generation: generation),
        let onFirstFrameReady
      else {
        return
      }
      Task { @MainActor in
        onFirstFrameReady()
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

  private func prepareBufferCache(renderer: GridMetalRenderer) -> MetalBufferCache {
    if let metalBufferCache {
      return metalBufferCache
    }

    let bufferCache = MetalBufferCache(
      device: renderer.device,
      depth: Self.maximumFramesInFlight,
    )
    metalBufferCache = bufferCache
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
  ) {
    guard
      !glyphs.instances.isEmpty,
      let rowOffsetsBuffer,
      let buffer = bufferCache.buffer(for: glyphs.instances, kind: kind, revision: revision)
    else {
      return
    }

    var uniforms = uniforms
    encoder.setRenderPipelineState(renderer.glyphPipelineState)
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
