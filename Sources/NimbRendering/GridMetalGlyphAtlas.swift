// SPDX-License-Identifier: MIT

import AppKit
import CoreText
import Metal
import NimbCore
import Synchronization

final class GridMetalGlyphAtlas {
  struct GlyphEntry {
    let origin: SIMD2<Float>
    let size: SIMD2<Float>
    let uvOrigin: SIMD2<Float>
    let uvSize: SIMD2<Float>
    let page: Int
  }

  /// Identifies a font the way the atlas cares about it. Only consulted the
  /// first time a given NSFont instance is seen.
  private struct FontDescriptor: Hashable {
    let name: String
    let pointSize: CGFloat
    let isThinStrokes: Bool
  }

  private struct FontIdentity: Hashable {
    let font: ObjectIdentifier
    let isThinStrokes: Bool
  }

  private struct RasterizedGlyph {
    let bitmap: CGContext
    let width: Int
    let height: Int
    let format: MTLPixelFormat
    let origin: SIMD2<Float>
    let size: SIMD2<Float>
  }

  private struct CellKey: Hashable {
    let scalar: UInt32
    let width: Int
    let height: Int
  }

  private enum GlyphKey {
    case font(Int)
    case cell(CellKey)
  }

  private final class Page {
    let id: Int
    let texture: MTLTexture
    var lastUsedFrame: UInt64
    var keys: [GlyphKey] = []

    private var x = 0
    private var y = 0
    private var rowHeight = 0

    init(id: Int, texture: MTLTexture, frame: UInt64) {
      self.id = id
      self.texture = texture
      lastUsedFrame = frame
    }

    func reserve(width: Int, height: Int) -> MTLOrigin? {
      let wraps = x + width > texture.width
      let nextY = wraps ? y + rowHeight : y
      guard nextY + height <= texture.height else {
        return nil
      }
      if wraps {
        x = 0
        y = nextY
        rowHeight = 0
      }
      let origin = MTLOrigin(x: x, y: y, z: 0)
      x += width + 1
      rowHeight = max(rowHeight, height + 1)
      return origin
    }
  }

  private struct Upload {
    let size: MTLSize
    let offset: Int
    let bytesPerRow: Int
    let page: Page
    let origin: MTLOrigin
  }

  private struct StagingBuffer: @unchecked Sendable {
    let buffer: MTLBuffer
  }

  private final class StagingPool: Sendable {
    private static let maximumRetainedBytes = 8 * 1024 * 1024

    private let available = Mutex<[StagingBuffer]>([])

    func take(minimumLength: Int) -> StagingBuffer? {
      available.withLock { buffers in
        let candidates = buffers.indices.filter { buffers[$0].buffer.length >= minimumLength }
        guard let index = candidates.min(by: { buffers[$0].buffer.length < buffers[$1].buffer.length }) else {
          return nil
        }
        return buffers.remove(at: index)
      }
    }

    func recycle(_ buffer: StagingBuffer) {
      guard buffer.buffer.length <= Self.maximumRetainedBytes else {
        return
      }
      available.withLock { buffers in
        buffers.append(buffer)
        var retainedBytes = buffers.reduce(0) { $0 + $1.buffer.length }
        while buffers.count > 3 || retainedBytes > Self.maximumRetainedBytes {
          retainedBytes -= buffers.removeFirst().buffer.length
        }
      }
    }
  }

  private struct BitmapKey: Hashable {
    let width: Int
    let height: Int
    let format: MTLPixelFormat
  }

  let scale: CGFloat

  private let device: MTLDevice
  private let commandQueue: MTLCommandQueue
  private let textureSize: Int
  private var frame: UInt64 = 0
  private var nextPageID = 0
  private var pages: [Int: Page] = [:]
  private var uploads: [Upload] = []
  private let stagingPool = StagingPool()
  private var staging: StagingBuffer? = nil
  private var stagedBytes = 0
  private var uploadFailed = false
  private let grayColorSpace = CGColorSpaceCreateDeviceGray()
  private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
  private var bitmaps: [BitmapKey: CGContext] = [:]
  private var bitmapKeys: [BitmapKey] = []

  /// Entries indexed by (fontID << 16 | glyph) rather than hashed, since this
  /// runs once per glyph per frame. UInt32.max marks an empty slot.
  private var entryIndices: [UInt32] = []
  private var cellEntryIndices: [CellKey: UInt32] = [:]
  private var entries: [GlyphEntry] = []

  /// Fonts interned to a small Int, so the per-glyph key holds no String. The
  /// descriptor map behind identity stops equal fonts duplicating entries.
  private var fontIDsByIdentity: [FontIdentity: Int] = [:]
  private var fontIDsByDescriptor: [FontDescriptor: Int] = [:]
  /// Retains every interned font: ObjectIdentifier is only meaningful while
  /// the object it came from is alive, and an address can be reused.
  private var internedFonts: [NSFont] = []
  private var colorFonts: Set<Int> = []
  private var thinFonts: Set<Int> = []
  private var freeEntryIndices: [UInt32] = []
  /// Consecutive glyphs mostly share a font and a page, so these skip the
  /// dictionary lookups for all but the first of a run.
  private var lastFont: NSFont? = nil
  private var isLastThinStrokes = false
  private var lastFontID = 0
  private var lastUsedPage = -1
  private var lastUsedPageFrame: UInt64 = 0

  init(renderer: GridMetalRenderer, scale: CGFloat, size: Int = 2048) {
    device = renderer.device
    commandQueue = renderer.commandQueue
    textureSize = size
    self.scale = scale
  }

  func beginFrame() {
    frame &+= 1
  }

  func usePages(_ ids: Set<Int>) -> Bool {
    guard ids.allSatisfy({ pages[$0] != nil }) else {
      return false
    }
    for id in ids {
      pages[id]?.lastUsedFrame = frame
    }
    return true
  }

  func finishFrame() -> [Int: MTLTexture]? {
    defer {
      if let staging {
        stagingPool.recycle(staging)
      }
      staging = nil
      stagedBytes = 0
      uploadFailed = false
      uploads.removeAll(keepingCapacity: true)
    }

    trimPages(format: .r8Unorm, to: 4)
    trimPages(format: .rgba8Unorm, to: 2)

    if uploadFailed || (!uploads.isEmpty && !measuringRenderStage("atlas upload", .atlasUpload, commitUploads)) {
      for id in Set(uploads.map(\.page.id)) {
        if let page = pages[id] {
          evict(page)
        }
      }
      return nil
    }

    return pages.compactMapValues { $0.lastUsedFrame == frame ? $0.texture : nil }
  }

  func entry(for glyph: CGGlyph, font: NSFont, fontID: Int) -> GlyphEntry? {
    let slot = fontID << 16 | Int(glyph)
    let index = entryIndices[slot]
    if index != .max {
      return useEntry(index)
    }

    guard let rasterizedGlyph = rasterizeGlyph(
      glyph: glyph,
      font: font,
      isColor: colorFonts.contains(fontID),
      isThinStrokes: thinFonts.contains(fontID),
    ) else {
      return nil
    }

    return place(rasterizedGlyph, for: .font(slot))
  }

  func cellEntry(for scalar: UInt32, width: Int, height: Int) -> GlyphEntry? {
    let cell = CellKey(scalar: scalar, width: width, height: height)
    if let index = cellEntryIndices[cell] {
      return useEntry(index)
    }
    guard width > 0, height > 0, width <= textureSize, height <= textureSize else {
      return nil
    }

    let glyph: RasterizedGlyph? = measuringRenderStage("glyph raster", .glyphRasterize) {
      guard let bitmap = bitmap(width: width, height: height, format: .r8Unorm) else {
        return nil
      }

      bitmap.saveGState()
      GridMetalCellRaster.draw(scalar, width: width, height: height, scale: scale, in: bitmap)
      bitmap.restoreGState()

      return .init(
        bitmap: bitmap,
        width: width,
        height: height,
        format: .r8Unorm,
        origin: .zero,
        size: .init(Float(CGFloat(width) / scale), Float(CGFloat(height) / scale)),
      )
    }
    guard let glyph else {
      return nil
    }
    return place(glyph, for: .cell(cell))
  }

  /// Each stroke weight of a font has an ID of its own, and so its own glyphs.
  func fontID(for font: NSFont, isThinStrokes: Bool = false) -> Int {
    if font === lastFont, isThinStrokes == isLastThinStrokes {
      return lastFontID
    }
    let fontID = internFontID(for: font, isThinStrokes: isThinStrokes)
    lastFont = font
    isLastThinStrokes = isThinStrokes
    lastFontID = fontID
    return fontID
  }

  private func internFontID(for font: NSFont, isThinStrokes: Bool) -> Int {
    let identity = FontIdentity(font: ObjectIdentifier(font), isThinStrokes: isThinStrokes)
    if let fontID = fontIDsByIdentity[identity] {
      return fontID
    }

    let descriptor = FontDescriptor(name: font.fontName, pointSize: font.pointSize, isThinStrokes: isThinStrokes)
    let fontID: Int
    if let existing = fontIDsByDescriptor[descriptor] {
      fontID = existing
    } else {
      fontID = fontIDsByDescriptor.count
      fontIDsByDescriptor[descriptor] = fontID
      if CTFontGetSymbolicTraits(font as CTFont).contains(.traitColorGlyphs) {
        colorFonts.insert(fontID)
      }
      if isThinStrokes {
        thinFonts.insert(fontID)
      }
    }

    internedFonts.append(font)
    fontIDsByIdentity[identity] = fontID

    let required = (fontID + 1) << 16
    if entryIndices.count < required {
      entryIndices.append(
        contentsOf: repeatElement(.max, count: required - entryIndices.count),
      )
    }

    return fontID
  }

  private func trimPages(format: MTLPixelFormat, to limit: Int) {
    let matching = pages.values.filter { $0.texture.pixelFormat == format }
    guard matching.count > limit else {
      return
    }
    let unused = matching.filter { $0.lastUsedFrame != frame }.sorted {
      ($0.lastUsedFrame, $0.id) < ($1.lastUsedFrame, $1.id)
    }
    for page in unused.prefix(max(0, matching.count - limit)) {
      evict(page)
    }
  }

  private func evict(_ page: Page) {
    pages.removeValue(forKey: page.id)
    for key in page.keys {
      switch key {
      case let .font(slot):
        freeEntryIndices.append(entryIndices[slot])
        entryIndices[slot] = .max

      case let .cell(cell):
        if let index = cellEntryIndices.removeValue(forKey: cell) {
          freeEntryIndices.append(index)
        }
      }
    }
    renderStats.count(.glyphAtlasPageEvictions)
  }

  private func makePage(format: MTLPixelFormat) -> Page? {
    let size = pageSize(for: format)
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: format,
      width: size,
      height: size,
      mipmapped: false,
    )
    descriptor.usage = [.shaderRead]
    descriptor.storageMode = .private
    guard let texture = device.makeTexture(descriptor: descriptor) else {
      return nil
    }

    trimPages(format: format, to: format == .rgba8Unorm ? 1 : 3)
    let page = Page(id: nextPageID, texture: texture, frame: frame)
    nextPageID += 1
    pages[page.id] = page
    return page
  }

  private func pageSize(for format: MTLPixelFormat) -> Int {
    format == .rgba8Unorm ? textureSize / 2 : textureSize
  }

  private func stagingBuffer(minimumLength: Int) -> StagingBuffer? {
    if let staging, staging.buffer.length >= minimumLength {
      return staging
    }

    var capacity = max(64 * 1024, staging?.buffer.length ?? 0)
    while capacity < minimumLength {
      capacity *= 2
    }

    let next: StagingBuffer
    if let reused = stagingPool.take(minimumLength: capacity) {
      next = reused
      renderStats.count(.atlasStagingBuffersReused)
    } else {
      guard let buffer = device.makeBuffer(length: capacity, options: .storageModeShared) else {
        return nil
      }
      next = .init(buffer: buffer)
      renderStats.count(.atlasStagingBuffersAllocated)
    }

    if let staging {
      next.buffer.contents().copyMemory(from: staging.buffer.contents(), byteCount: stagedBytes)
      stagingPool.recycle(staging)
    }
    staging = next
    return next
  }

  private func stage(_ glyph: RasterizedGlyph, at origin: MTLOrigin, on page: Page) -> Bool {
    let sourceBytesPerRow = glyph.bitmap.bytesPerRow
    let bytesPerRow = (sourceBytesPerRow + 255) & ~255
    let offset = stagedBytes
    let length = offset + bytesPerRow * glyph.height
    guard let source = glyph.bitmap.data, let staging = stagingBuffer(minimumLength: length) else {
      uploadFailed = true
      return false
    }

    let destination = staging.buffer.contents().advanced(by: offset)
    for row in 0 ..< glyph.height {
      destination.advanced(by: row * bytesPerRow).copyMemory(
        from: source.advanced(by: row * sourceBytesPerRow),
        byteCount: sourceBytesPerRow,
      )
    }
    uploads.append(.init(
      size: .init(width: glyph.width, height: glyph.height, depth: 1),
      offset: offset,
      bytesPerRow: bytesPerRow,
      page: page,
      origin: origin,
    ))
    stagedBytes = length
    return true
  }

  private func commitUploads() -> Bool {
    guard
      let staging,
      let commandBuffer = commandQueue.makeCommandBuffer(),
      let blit = commandBuffer.makeBlitCommandEncoder()
    else {
      return false
    }

    for upload in uploads {
      blit.copy(
        from: staging.buffer,
        sourceOffset: upload.offset,
        sourceBytesPerRow: upload.bytesPerRow,
        sourceBytesPerImage: 0,
        sourceSize: upload.size,
        to: upload.page.texture,
        destinationSlice: 0,
        destinationLevel: 0,
        destinationOrigin: upload.origin,
      )
    }
    blit.endEncoding()
    let stagingPool = stagingPool
    commandBuffer.addCompletedHandler { _ in
      stagingPool.recycle(staging)
    }
    self.staging = nil
    commandBuffer.commit()
    return true
  }

  private func bitmap(width: Int, height: Int, format: MTLPixelFormat) -> CGContext? {
    let key = BitmapKey(width: width, height: height, format: format)
    if let bitmap = bitmaps[key], let data = bitmap.data {
      // Clear the whole bitmap because hinted text can cover pixels outside its measured bounds.
      memset(data, 0, bitmap.bytesPerRow * bitmap.height)
      renderStats.count(.glyphBitmapsReused)
      return bitmap
    }

    let isColor = format == .rgba8Unorm
    let bytesPerRow = width * (isColor ? 4 : 1)
    let bitmapInfo = isColor
      ? CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
      : CGImageAlphaInfo.none.rawValue
    guard let bitmap = CGContext(
      data: nil,
      width: width,
      height: height,
      bitsPerComponent: 8,
      bytesPerRow: bytesPerRow,
      space: isColor ? colorSpace : grayColorSpace,
      bitmapInfo: bitmapInfo,
    ), let data = bitmap.data else {
      return nil
    }

    let length = bitmap.bytesPerRow * bitmap.height
    memset(data, 0, length)
    if length <= 64 * 1024 {
      if bitmapKeys.count == 64 {
        bitmaps.removeValue(forKey: bitmapKeys.removeFirst())
      }
      bitmapKeys.append(key)
      bitmaps[key] = bitmap
    }
    return bitmap
  }

  private func useEntry(_ index: UInt32) -> GlyphEntry {
    let entry = entries[Int(index)]
    // Page IDs are never reused, so a remembered one cannot name another page.
    if entry.page != lastUsedPage || frame != lastUsedPageFrame {
      pages[entry.page]?.lastUsedFrame = frame
      lastUsedPage = entry.page
      lastUsedPageFrame = frame
    }
    return entry
  }

  private func rasterizeGlyph(glyph: CGGlyph, font: NSFont, isColor: Bool, isThinStrokes: Bool) -> RasterizedGlyph? {
    measuringRenderStage("glyph raster", .glyphRasterize) {
      rasterizeGlyphUncounted(glyph: glyph, font: font, isColor: isColor, isThinStrokes: isThinStrokes)
    }
  }

  private func rasterizeGlyphUncounted(glyph: CGGlyph, font: NSFont, isColor: Bool, isThinStrokes: Bool) -> RasterizedGlyph? {
    let ctFont = font as CTFont
    var glyph = glyph
    var bounds = CTFontGetBoundingRectsForGlyphs(ctFont, .default, &glyph, nil, 1)

    if bounds.isNull || bounds.isInfinite {
      bounds = .zero
    }

    // Two pixels rather than one: smoothing dilates the stems, and a glyph
    // that touches the edge of its rasterisation would lose that dilation.
    let paddingPoints = 2 / max(scale, 1)
    let paddedBounds = bounds.insetBy(dx: -paddingPoints, dy: -paddingPoints)

    // Snapped down to a whole device pixel before rasterising, so the mapping
    // is exactly one texel per pixel and the sampler does not resample.
    let originX = (paddedBounds.minX * scale).rounded(.down) / scale
    let originY = (paddedBounds.minY * scale).rounded(.down) / scale
    let pixelWidth = max(1, Int(ceil((paddedBounds.maxX - originX) * scale)))
    let pixelHeight = max(1, Int(ceil((paddedBounds.maxY - originY) * scale)))
    let format: MTLPixelFormat = isColor ? .rgba8Unorm : .r8Unorm
    let limit = pageSize(for: format)
    guard pixelWidth <= limit, pixelHeight <= limit, let bitmap = bitmap(width: pixelWidth, height: pixelHeight, format: format) else {
      return nil
    }

    bitmap.saveGState()
    bitmap.setShouldAntialias(true)
    bitmap.setAllowsAntialiasing(true)
    bitmap.setShouldSmoothFonts(!isColor && !isThinStrokes)
    bitmap.setAllowsFontSmoothing(!isColor && !isThinStrokes)
    bitmap.setFillColor(gray: 1, alpha: 1)
    bitmap.setTextDrawingMode(.fill)
    bitmap.textMatrix = .identity
    bitmap.textPosition = .zero

    bitmap.translateBy(x: 0, y: CGFloat(pixelHeight))
    bitmap.scaleBy(x: scale, y: -scale)
    bitmap.translateBy(x: -originX, y: -originY)

    var position = CGPoint.zero
    measuringRenderStage("glyph draw", .glyphDraw) {
      CTFontDrawGlyphs(ctFont, &glyph, &position, 1, bitmap)
    }
    bitmap.restoreGState()

    return .init(
      bitmap: bitmap,
      width: pixelWidth,
      height: pixelHeight,
      format: format,
      origin: .init(Float(originX), Float(originY)),
      size: .init(Float(CGFloat(pixelWidth) / scale), Float(CGFloat(pixelHeight) / scale)),
    )
  }

  private func place(
    _ rasterizedGlyph: RasterizedGlyph,
    for key: GlyphKey,
  )
  -> GlyphEntry? {
    guard !uploadFailed else {
      return nil
    }
    let width = rasterizedGlyph.width
    let height = rasterizedGlyph.height
    let format = rasterizedGlyph.format
    let matching = pages.values.filter { $0.texture.pixelFormat == format }
    for page in matching.sorted(by: { $0.id > $1.id }) {
      if let origin = page.reserve(width: width, height: height) {
        return store(rasterizedGlyph, at: origin, on: page, for: key)
      }
    }
    guard let page = makePage(format: format), let origin = page.reserve(width: width, height: height) else {
      return nil
    }
    return store(rasterizedGlyph, at: origin, on: page, for: key)
  }

  private func store(
    _ glyph: RasterizedGlyph,
    at origin: MTLOrigin,
    on page: Page,
    for key: GlyphKey,
  )
  -> GlyphEntry? {
    guard stage(glyph, at: origin, on: page) else {
      return nil
    }
    let entry = GlyphEntry(
      origin: glyph.origin,
      size: glyph.size,
      uvOrigin: .init(
        Float(origin.x) / Float(page.texture.width),
        Float(origin.y) / Float(page.texture.height),
      ),
      uvSize: .init(
        Float(glyph.width) / Float(page.texture.width),
        Float(glyph.height) / Float(page.texture.height),
      ),
      page: page.id,
    )
    let index: UInt32
    if let freeIndex = freeEntryIndices.popLast() {
      index = freeIndex
      entries[Int(index)] = entry
    } else {
      index = UInt32(entries.count)
      entries.append(entry)
    }
    switch key {
    case let .font(slot):
      entryIndices[slot] = index
    case let .cell(cell):
      cellEntryIndices[cell] = index
    }
    page.keys.append(key)
    page.lastUsedFrame = frame
    return entry
  }
}
