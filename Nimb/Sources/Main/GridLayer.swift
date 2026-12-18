// SPDX-License-Identifier: MIT

import Algorithms
import AppKit
import Collections
import CustomDump
import IOSurface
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
/// Metal renders into IOSurfaces the layer then shows as its contents, rather
/// than into CAMetalLayer drawables, so presenting never waits on the
/// compositor and a frame for a layout change lands in the same transaction.
public nonisolated class GridLayer: CALayer {
  private struct MetalUniforms {
    var viewportSize: SIMD2<Float>
  }

  /// One buffer per (kind, in-flight frame), so a frame cannot rewrite instance
  /// data the GPU is still reading. Depth matches the frames in flight.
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

  private enum RenderResult {
    case rendered
    /// Every target is in flight, waiting to be shown, or still read by the
    /// compositor; one frees up shortly.
    case noFreeTarget
    case failed
  }

  private struct Presentation {
    var isActive = false
    var hasPendingFrame = false
    var isPresenting = false
    var lastRenderedAt: CFTimeInterval = 0
    var minimumFrameInterval: CFTimeInterval = 1.0 / 60
  }

  private final class RenderTarget: @unchecked Sendable {
    let surface: IOSurfaceRef
    let texture: MTLTexture
    let width: Int
    let height: Int

    init?(device: MTLDevice, width: Int, height: Int, colorSpace: CGColorSpace) {
      let properties: [CFString: Any] = [
        kIOSurfaceWidth: width,
        kIOSurfaceHeight: height,
        kIOSurfaceBytesPerElement: 4,
        kIOSurfacePixelFormat: 0x4247_5241, // 'BGRA'
      ]
      guard let surface = IOSurfaceCreate(properties as CFDictionary) else {
        return nil
      }
      if let colorSpaceProperties = colorSpace.copyPropertyList() {
        IOSurfaceSetValue(surface, kIOSurfaceColorSpace, colorSpaceProperties)
      }

      let descriptor = MTLTextureDescriptor.texture2DDescriptor(
        pixelFormat: .bgra8Unorm,
        width: width,
        height: height,
        mipmapped: false,
      )
      descriptor.usage = .renderTarget
      descriptor.storageMode = device.hasUnifiedMemory ? .shared : .managed
      guard let texture = device.makeTexture(descriptor: descriptor, iosurface: surface, plane: 0) else {
        return nil
      }

      self.surface = surface
      self.texture = texture
      self.width = width
      self.height = height
    }
  }

  /// A target is busy from encoding until the main thread has shown or
  /// dropped it, and the one shown is the layer's contents; neither is drawn
  /// into. Frame numbers keep a late frame from replacing a newer one.
  private struct Targets {
    var pool = [RenderTarget]()
    var busy = [RenderTarget]()
    var shown: RenderTarget? = nil
    var nextFrameNumber: UInt64 = 1
    var shownFrameNumber: UInt64 = 0

    func isFree(_ target: RenderTarget) -> Bool {
      target !== shown && !busy.contains { $0 === target }
    }

    mutating func release(_ target: RenderTarget) {
      busy.removeAll { $0 === target }
    }
  }

  private static let metalRenderer = GridMetalRenderer.shared
  private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
  /// Also the depth of the instance buffer ring.
  private static let maximumFramesInFlight = 2
  /// In flight, waiting to be shown, and shown.
  private static let maximumTargets = maximumFramesInFlight + 1

  /// Called after this layer's first frame finishes rendering.
  nonisolated(unsafe) var onFirstFrameReady: (@MainActor @Sendable () -> Void)? = nil

  private let gridID: Grid.ID
  private let store: Store
  private nonisolated let isolatedRenderInput = Mutex<GridRenderInput?>(nil)
  private var metalBufferCache: MetalBufferCache? = nil
  private let firstFrameState = FirstFrameState()
  private let presentation = Mutex(Presentation())
  private let targets = Mutex(Targets())
  private let pixelSize = Mutex((width: 0, height: 0))
  private let framesInFlight = DispatchSemaphore(value: maximumFramesInFlight)
  /// Encodes off the main thread; waiting for a frame slot happens here too.
  private let presentationQueue = DispatchQueue(label: "foxacid7cd.Nimb.GridLayer.presentation", qos: .userInteractive)

  override public init(layer: Any) {
    let gridLayer = layer as! GridLayer
    gridID = gridLayer.gridID
    store = gridLayer.store
    super.init(layer: layer)
  }

  @MainActor
  init(
    store: Store,
    gridID: Grid.ID,
  ) {
    self.store = store
    self.gridID = gridID
    super.init()

    isOpaque = false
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

  /// With Metal, contents are only ever the surfaces presented below.
  override public func display() {
    guard Self.metalRenderer == nil else {
      return
    }
    super.display()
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

  /// Frames arriving faster than the display refreshes are rendered at its
  /// rate; the first after a pause still goes out at once.
  @MainActor
  func setMaximumFramesPerSecond(_ framesPerSecond: Int) {
    let interval = 1.0 / Double(max(framesPerSecond, 1))
    // Just under the period, so jitter in frames arriving at display rate does
    // not push each one a whole refresh back.
    presentation.withLock { $0.minimumFrameInterval = interval * 0.9 }
  }

  @MainActor
  func setPresentationActive(_ active: Bool) {
    presentation.withLock { $0.isActive = active }
    if !active {
      targets.withLock { targets in
        let free = targets.pool.filter(targets.isFree)
        targets.pool.removeAll { target in free.contains { $0 === target } }
      }
    }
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
  func updatePixelSize(presenting: Bool = true) {
    let scale = max(contentsScale, 1)
    pixelSize.withLock { size in
      size = (Int(ceil(bounds.width * scale)), Int(ceil(bounds.height * scale)))
    }
    if presenting {
      schedulePresentation()
    }
  }

  /// For frames that change the layout: presented in the Core Animation
  /// transaction that moves and resizes the grids, so nothing stale shows
  /// between the two. Falls back to the queue when it cannot.
  @MainActor
  func presentSynchronously() {
    presentation.withLock { $0.hasPendingFrame = false }
    presentationQueue.sync { }
    guard
      presentation.withLock(\.isActive),
      let renderer = Self.metalRenderer,
      let input = currentRenderInput(),
      let metalFrame = input.metalFrame
    else {
      render()
      return
    }

    let result = measuringRenderStage("display", .display) {
      renderWithMetal(
        metalFrame: metalFrame,
        renderer: renderer,
        redrawReceivedAt: input.redrawReceivedAt,
        isSynchronous: true,
      )
    }
    if result == .rendered {
      markRendered()
      renderStats.count(.presentedMetalFrames)
    } else {
      render()
    }
  }

  /// Painted behind the contents, so the only moments it shows -- before the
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
    while true {
      let delay: CFTimeInterval? = presentation.withLock { state in
        guard state.isActive, state.hasPendingFrame else {
          state.isPresenting = false
          return nil
        }
        // Stays presenting while it waits, so no second loop starts meanwhile.
        let delay = state.lastRenderedAt + state.minimumFrameInterval - CACurrentMediaTime()
        if delay <= 0 {
          state.hasPendingFrame = false
        }
        return delay
      }
      guard let delay else {
        return
      }
      if delay > 0 {
        nonisolated(unsafe) let layer = self
        presentationQueue.asyncAfter(deadline: .now() + delay) {
          layer.presentPendingFrames()
        }
        return
      }

      guard
        let renderer = Self.metalRenderer,
        let input = currentRenderInput(),
        let metalFrame = input.metalFrame
      else {
        deferPresentation()
        return
      }

      let result = measuringRenderStage("display", .display) {
        renderWithMetal(
          metalFrame: metalFrame,
          renderer: renderer,
          redrawReceivedAt: input.redrawReceivedAt,
        )
      }
      switch result {
      case .rendered:
        markRendered()

      case .noFreeTarget:
        deferPresentation()
        // Frees with no notification while the compositor holds it.
        nonisolated(unsafe) let layer = self
        presentationQueue.asyncAfter(deadline: .now() + .milliseconds(4)) {
          layer.schedulePresentation()
        }
        return

      case .failed:
        deferPresentation()
        return
      }
      renderStats.count(.presentedMetalFrames)
    }
  }

  private func markRendered() {
    let now = CACurrentMediaTime()
    presentation.withLock { $0.lastRenderedAt = now }
  }

  /// Keeps the frame for the next trigger, such as the resize a size mismatch
  /// implies, instead of retrying it in a loop.
  private func deferPresentation() {
    presentation.withLock { state in
      state.hasPendingFrame = true
      state.isPresenting = false
    }
  }

  /// A free target of the current size. A synchronous frame may take one
  /// more, since the frames it would wait for are shown on the thread it blocks.
  private func takeTarget(
    device: MTLDevice,
    width: Int,
    height: Int,
    isSynchronous: Bool,
  )
  -> (RenderTarget, frameNumber: UInt64)? {
    targets.withLock { targets in
      targets.pool.removeAll { $0.width != width || $0.height != height }
      var target = targets.pool.first { target in
        targets.isFree(target) && !IOSurfaceIsInUse(target.surface)
      }
      if target == nil, targets.pool.count < Self.maximumTargets + (isSynchronous ? 1 : 0) {
        target = RenderTarget(device: device, width: width, height: height, colorSpace: Self.colorSpace)
        target.map { targets.pool.append($0) }
      }
      guard let target else {
        return nil
      }
      targets.busy.append(target)
      defer { targets.nextFrameNumber += 1 }
      return (target, targets.nextFrameNumber)
    }
  }

  /// Drops a frame that lost the race to a newer one or to a resize.
  @MainActor
  private func show(
    _ target: RenderTarget,
    frameNumber: UInt64,
    didComplete: Bool,
    firstFrameGeneration: Int,
    redrawReceivedAt: CFTimeInterval?,
  ) {
    let (width, height) = pixelSize.withLock { $0 }
    let isShown = targets.withLock { targets in
      targets.release(target)
      guard
        didComplete,
        frameNumber > targets.shownFrameNumber,
        target.width == width,
        target.height == height
      else {
        return false
      }
      targets.shownFrameNumber = frameNumber
      targets.shown = target
      return true
    }
    schedulePresentation()
    guard isShown else {
      return
    }

    contents = target.surface
    if let redrawReceivedAt, renderStats.isEnabled {
      let latency = CACurrentMediaTime() - redrawReceivedAt
      if latency > 0 {
        renderStats.recordPresentationLatency(seconds: latency)
      }
    }
    if firstFrameState.shouldSignal(generation: firstFrameGeneration), let onFirstFrameReady {
      onFirstFrameReady()
    }
  }

  private func makeDrawSnapshot() -> GridDrawSnapshot? {
    isolatedRenderInput.withLock { $0?.snapshot }
  }

  private func currentRenderInput() -> GridRenderInput? {
    isolatedRenderInput.withLock { $0 }
  }

  /// Synchronous: waits for the GPU and shows the frame in the caller's
  /// transaction. Otherwise the main thread shows it once the GPU finishes.
  private func renderWithMetal(
    metalFrame: GridPreparedMetalFrame,
    renderer: GridMetalRenderer,
    redrawReceivedAt: CFTimeInterval?,
    isSynchronous: Bool = false,
  )
  -> RenderResult {
    let (width, height) = pixelSize.withLock { $0 }
    guard width > 0, height > 0 else {
      return .failed
    }
    framesInFlight.wait()
    guard
      let (target, frameNumber) = takeTarget(
        device: renderer.device,
        width: width,
        height: height,
        isSynchronous: isSynchronous,
      )
    else {
      framesInFlight.signal()
      return .noFreeTarget
    }
    guard let commandBuffer = renderer.commandQueue.makeCommandBuffer() else {
      targets.withLock { $0.release(target) }
      framesInFlight.signal()
      return .failed
    }

    let renderPassDescriptor = MTLRenderPassDescriptor()
    renderPassDescriptor.colorAttachments[0].texture = target.texture
    renderPassDescriptor.colorAttachments[0].loadAction = .clear
    renderPassDescriptor.colorAttachments[0].storeAction = .store
    renderPassDescriptor.colorAttachments[0].clearColor = metalFrame.clearColor

    guard let renderEncoder = commandBuffer.makeRenderCommandEncoder(descriptor: renderPassDescriptor) else {
      targets.withLock { $0.release(target) }
      framesInFlight.signal()
      return .failed
    }

    // The target rounds up to whole pixels, so its size in points is what
    // maps one point to exactly `scale` pixels. Taking bounds instead stretches
    // the scene by the rounded-up fraction, and every glyph quad the scene
    // builder snapped to the pixel grid lands off it, blurred by the sampler.
    let scale = max(contentsScale, 1)
    let uniforms = MetalUniforms(
      viewportSize: .init(
        Float(CGFloat(target.width) / scale),
        Float(CGFloat(target.height) / scale),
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

    let generation = firstFrameState.generation
    let framesInFlight = framesInFlight
    nonisolated(unsafe) let layer = self
    commandBuffer.addCompletedHandler { buffer in
      framesInFlight.signal()
      guard !isSynchronous else {
        return
      }
      let didComplete = buffer.status == .completed
      DispatchQueue.main.async {
        MainActor.assumeIsolated {
          layer.show(
            target,
            frameNumber: frameNumber,
            didComplete: didComplete,
            firstFrameGeneration: generation,
            redrawReceivedAt: redrawReceivedAt,
          )
        }
      }
    }
    commandBuffer.commit()

    if isSynchronous {
      commandBuffer.waitUntilCompleted()
      let didComplete = commandBuffer.status == .completed
      MainActor.assumeIsolated {
        layer.show(
          target,
          frameNumber: frameNumber,
          didComplete: didComplete,
          firstFrameGeneration: generation,
          redrawReceivedAt: redrawReceivedAt,
        )
      }
    }

    return .rendered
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
