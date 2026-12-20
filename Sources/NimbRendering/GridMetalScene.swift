// SPDX-License-Identifier: MIT

import AppKit
import CoreText
import Metal

/// Unchecked because MTLTexture is an unannotated SDK protocol, though Metal
/// documents it as safe to build on one thread and consume on another.
public struct GridPreparedMetalFrame: @unchecked Sendable {
  public let scene: GridMetalScene
  public let staticRevision: UInt64
  public let atlasTextures: [Int: MTLTexture]
  public let clearColor: MTLClearColor
  /// The rows that scroll, in the scene's coordinates. nil when none animate.
  public var scrollRegion: Range<CGFloat>? = nil
  /// How far the text in the region moved up since the previous frame. nil
  /// when it jumped in a way that cannot be animated.
  public var scrolledBy: CGFloat? = nil
  /// The rows grid_scroll moved since the previous frame, smooth or not.
  public var textScroll: GridMetalTextScroll? = nil
}

public struct GridMetalTextScroll: Equatable, Sendable {
  /// In the scene's coordinates.
  public var rect: CGRect
  /// Up, in points.
  public var shift: CGFloat

  public init(rect: CGRect, shift: CGFloat) {
    self.rect = rect
    self.shift = shift
  }
}

/// How a row slot reacts to an animated scroll.
public enum GridMetalRowKind: Float {
  /// Margins such as a winbar, which stay put.
  case fixed = 0
  case scrolling = 1
  /// A row that just scrolled out of the region, shown only mid-animation.
  case ghost = 2
}

public struct GridMetalQuadInstance {
  public var origin: SIMD2<Float>
  public var size: SIMD2<Float>
  public var color: SIMD4<Float>
  /// Index into the scene's row offsets. Stable for the life of a cached row,
  /// so a row that scrolls never has its instances rewritten.
  public var rowSlot: Float

  public init(origin: SIMD2<Float>, size: SIMD2<Float>, color: SIMD4<Float>, rowSlot: Float) {
    self.origin = origin
    self.size = size
    self.color = color
    self.rowSlot = rowSlot
  }
}

public struct GridMetalGlyphInstance {
  public var origin: SIMD2<Float>
  public var size: SIMD2<Float>
  public var uvOrigin: SIMD2<Float>
  public var uvSize: SIMD2<Float>
  public var color: SIMD4<Float>
  public var rowSlot: Float
  public var backgroundLuminance: Float
}

public struct GridMetalGlyphBatch {
  public let page: Int
  public let start: Int
  public var count: Int
}

public struct GridMetalGlyphs {
  public var instances: [GridMetalGlyphInstance] = []
  public var batches: [GridMetalGlyphBatch] = []
  public var pages: Set<Int> = []

  mutating func append(_ instance: GridMetalGlyphInstance, page: Int) {
    appendBatch(page: page, start: instances.count, count: 1)
    instances.append(instance)
  }

  mutating func append(contentsOf other: Self) {
    let offset = instances.count
    for batch in other.batches {
      appendBatch(page: batch.page, start: offset + batch.start, count: batch.count)
    }
    instances.append(contentsOf: other.instances)
  }

  private mutating func appendBatch(page: Int, start: Int, count: Int) {
    if let last = batches.indices.last, batches[last].page == page {
      batches[last].count += count
    } else {
      batches.append(.init(page: page, start: start, count: count))
      pages.insert(page)
    }
  }
}

/// The filled cursor, which the surface draws above every grid so it can glide
/// between them. A hollow one stays in cursorQuads.
public struct GridMetalCursor {
  public var quad: GridMetalQuadInstance
  /// Blinked out or hidden while Neovim is busy, but still where it is, so
  /// a move can start from there and a moving cursor can stay visible.
  public var isHidden = false
}

/// The shader's CursorShape.
public struct GridMetalCursorShape {
  public var corners: (SIMD2<Float>, SIMD2<Float>, SIMD2<Float>, SIMD2<Float>)
  public var color: SIMD4<Float>
  public var textureSize: SIMD2<Float>
  public var direction: SIMD2<Float>
  public var headProjection: Float
  public var headLength: Float
  public var tailLength: Float

  /// From corners in drawable pixels, in either winding. Behind the leading
  /// edge along `direction`, past `headLength` pixels, it fades into a trail.
  public init(
    corners: [SIMD2<Float>],
    color: SIMD4<Float>,
    textureSize: SIMD2<Float>,
    direction: SIMD2<Float> = .zero,
    headLength: Float = 0,
  ) {
    var area: Float = 0
    for index in corners.indices {
      let (a, b) = (corners[index], corners[(index + 1) % corners.count])
      area += a.x * b.y - b.x * a.y
    }
    let wound = area < 0 ? Array(corners.reversed()) : corners
    let projections = corners.map { ($0 * direction).sum() }
    self.corners = (wound[0], wound[1], wound[2], wound[3])
    self.color = color
    self.textureSize = textureSize
    self.direction = direction
    headProjection = projections.max() ?? 0
    self.headLength = headLength
    tailLength = (projections.max() ?? 0) - (projections.min() ?? 0)
  }
}

public struct GridMetalScene {
  public static let cursorSlot = 1

  /// How far each row slot has moved since its instances were built, and its
  /// GridMetalRowKind. The shader adds the offset, so scrolling a row costs one
  /// float. Slot zero is reserved, slot one is the cursor's.
  public var rowOffsets: [SIMD2<Float>] = [.zero, .zero]
  public var backgroundQuads: [GridMetalQuadInstance] = []
  public var decorationQuads: [GridMetalQuadInstance] = []
  public var glyphs = GridMetalGlyphs()
  public var cursorQuads: [GridMetalQuadInstance] = []
  public var cursorGlyphs = GridMetalGlyphs()
  public var cursor: GridMetalCursor? = nil
}

/// How large each of a scene's arrays turned out to be. Carried from one frame
/// to the next so the arrays can be sized once instead of grown by doubling.
struct GridMetalSceneCounts {
  var backgroundQuads = 0
  var decorationQuads = 0
  var glyphInstances = 0
  var cursorQuads = 0
  var cursorGlyphInstances = 0

  init() { }

  init(scene: GridMetalScene) {
    backgroundQuads = scene.backgroundQuads.count
    decorationQuads = scene.decorationQuads.count
    glyphInstances = scene.glyphs.instances.count
    cursorQuads = scene.cursorQuads.count
    cursorGlyphInstances = scene.cursorGlyphs.instances.count
  }

  func reserve(in scene: inout GridMetalScene) {
    scene.backgroundQuads.reserveCapacity(backgroundQuads)
    scene.decorationQuads.reserveCapacity(decorationQuads)
    scene.glyphs.instances.reserveCapacity(glyphInstances)
    scene.cursorQuads.reserveCapacity(cursorQuads)
    scene.cursorGlyphs.instances.reserveCapacity(cursorGlyphInstances)
  }
}

// Unchecked because MTLDevice and the pipeline states are unannotated SDK
// protocols. Everything here is immutable after init.
