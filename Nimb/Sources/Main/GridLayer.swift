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
}

/// Stays off the main actor: CALayer's initialisers and draw(in:) are
/// nonisolated in the SDK, so an isolated subclass cannot override them.
public nonisolated class GridLayer: CAMetalLayer, CAMetalDisplayLinkDelegate {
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

  private final class PresentationState: Sendable {
    private let value = Mutex((generation: 0, hasSignalled: false, inFlight: 0))

    var canSubmit: Bool {
      value.withLock { $0.inFlight < GridLayer.maximumFramesInFlight }
    }

    func submitted() -> Int {
      value.withLock { state in
        state.inFlight += 1
        return state.generation
      }
    }

    func reset() {
      value.withLock { state in
        state.generation += 1
        state.hasSignalled = false
      }
    }

    func completed(generation: Int, rendered: Bool) -> Bool {
      value.withLock { state in
        state.inFlight -= 1
        guard rendered, state.generation == generation, !state.hasSignalled else {
          return false
        }
        state.hasSignalled = true
        return true
      }
    }
  }

  private static let metalRenderer = GridMetalRenderer.shared
  private static let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
  private static let maximumFramesInFlight = 3

  /// Called after this layer's first frame finishes rendering.
  nonisolated(unsafe) var onFirstFrameReady: (@MainActor @Sendable () -> Void)? = nil

  private let gridID: Grid.ID
  private let store: Store
  private nonisolated let isolatedRenderInput = Mutex<GridRenderInput?>(nil)
  private var metalBufferCache: MetalBufferCache? = nil
  private let presentationState = PresentationState()
  @MainActor private var displayLink: CAMetalDisplayLink?
  @MainActor private var isPresentationActive = false
  @MainActor private var hasPendingFrame = false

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

  public func metalDisplayLink(_ link: CAMetalDisplayLink, needsUpdate update: CAMetalDisplayLink.Update) {
    nonisolated(unsafe) let callback = (layer: self, link: link, update: update)
    MainActor.assumeIsolated {
      let (layer, link, update) = callback
      guard
        link === layer.displayLink,
        layer.hasPendingFrame,
        let renderer = Self.metalRenderer,
        let input = layer.currentRenderInput(),
        let metalFrame = input.metalFrame
      else {
        link.isPaused = true
        return
      }

      let drawable = update.drawable
      let didRender = measuringRenderStage("display", .display) {
        layer.renderWithMetal(
          metalFrame: metalFrame,
          renderer: renderer,
          drawable: drawable,
          redrawReceivedAt: input.redrawReceivedAt,
        )
      }
      if didRender {
        renderStats.count(.presentedMetalFrames)
        layer.hasPendingFrame = false
        link.isPaused = true
      }
    }
  }

  @MainActor
  func setPresentationActive(_ active: Bool) {
    guard isPresentationActive != active else {
      return
    }
    isPresentationActive = active
    if active {
      updateDisplayLink()
    } else {
      displayLink?.invalidate()
      displayLink = nil
    }
  }

  @MainActor
  func render() {
    guard let input = currentRenderInput() else {
      return
    }
    guard input.metalFrame != nil else {
      hasPendingFrame = false
      displayLink?.isPaused = true
      setNeedsDisplay()
      return
    }

    if hasPendingFrame {
      renderStats.count(.coalescedMetalFrames)
    }
    hasPendingFrame = true
    updateDisplayLink()
  }

  func resetFirstFrame() {
    presentationState.reset()
  }

  nonisolated func update(renderInput: GridRenderInput?) {
    isolatedRenderInput.withLock { $0 = renderInput }
  }

  @MainActor
  func updateDrawableSize() {
    let scale = max(contentsScale, 1)
    drawableSize = .init(
      width: ceil(bounds.width * scale),
      height: ceil(bounds.height * scale),
    )
    updateDisplayLink()
  }

  /// Painted behind the drawable, so the only moments it shows -- before the
  /// first frame, and gaps during a resize -- are not transparent.
  func setBackground(_ color: Color) {
    backgroundColor = color.appKit.cgColor
  }

  @MainActor
  private func updateDisplayLink() {
    guard isPresentationActive, hasPendingFrame, drawableSize.width > 0, drawableSize.height > 0 else {
      displayLink?.isPaused = true
      return
    }

    if let displayLink {
      displayLink.isPaused = false
    } else {
      let link = CAMetalDisplayLink(metalLayer: self)
      link.delegate = self
      link.preferredFrameLatency = 1
      link.add(to: .main, forMode: .common)
      displayLink = link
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
  )
  -> Bool {
    guard
      presentationState.canSubmit,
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

    let presentationState = presentationState
    let generation = presentationState.submitted()
    let onFirstFrameReady = onFirstFrameReady
    commandBuffer.addCompletedHandler { buffer in
      guard
        presentationState.completed(generation: generation, rendered: buffer.status == .completed),
        let onFirstFrameReady
      else {
        return
      }
      Task { @MainActor in
        onFirstFrameReady()
      }
    }
    if let redrawReceivedAt, renderStats.isEnabled {
      drawable.addPresentedHandler { drawable in
        let latency = drawable.presentedTime - redrawReceivedAt
        if latency > 0 {
          renderStats.recordPresentationLatency(seconds: latency)
        }
      }
    }
    commandBuffer.commit()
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
