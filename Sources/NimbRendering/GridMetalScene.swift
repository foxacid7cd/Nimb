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
  /// The text jumped a screen or more, and `scrolledBy` is only a short slide
  /// that shows which way.
  public var isJump = false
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

/// The shader's Glass: a floating window over a picture of what is behind it.
public struct GridMetalGlass {
  /// How much of an opaque background colour covers what is behind.
  public var tint: Float
  /// The picture's pixels per drawable pixel.
  public var backdropScale: Float

  public init(tint: Float = 1, backdropScale: Float = 1) {
    self.tint = tint
    self.backdropScale = backdropScale
  }
}

/// The shader's Card: a window with a rounded shape, a border and a shadow.
public struct GridMetalCard {
  /// Left, top, right and bottom, in drawable pixels, as all lengths here.
  public var rect: SIMD4<Float>
  public var borderColor: SIMD4<Float>
  public var cornerRadius: Float
  public var borderWidth: Float
  public var shadowDeviation: Float
  /// Down.
  public var shadowOffset: Float
  public var shadowOpacity: Float
  /// Of the blur it opens out of.
  public var blurDeviation: Float
  public var opacity: Float

  public init(
    rect: SIMD4<Float>,
    borderColor: SIMD4<Float>,
    cornerRadius: Float,
    borderWidth: Float,
    shadowDeviation: Float,
    shadowOffset: Float,
    shadowOpacity: Float,
    blurDeviation: Float = 0,
    opacity: Float = 1,
  ) {
    self.rect = rect
    self.borderColor = borderColor
    self.cornerRadius = cornerRadius
    self.borderWidth = borderWidth
    self.shadowDeviation = shadowDeviation
    self.shadowOffset = shadowOffset
    self.shadowOpacity = shadowOpacity
    self.blurDeviation = blurDeviation
    self.opacity = opacity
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
  public typealias Corners = (SIMD2<Float>, SIMD2<Float>, SIMD2<Float>, SIMD2<Float>)

  public let corners: Corners
  public let color: SIMD4<Float>
  public let textureSize: SIMD2<Float>
  public let tail: SIMD2<Float>
  public let trailAxis: SIMD2<Float>
  public let effectRadius: Float
  public let trailHalfWidth: Float
  public let shader: UInt32
  public let time: Float

  /// Corners in drawable pixels. The trail spans the cursor's silhouette across its path.
  public init(
    corners: Corners,
    color: SIMD4<Float>,
    textureSize: SIMD2<Float>,
    tail: SIMD2<Float>? = nil,
    effectRadius: Float = 0,
    shader: CursorShader = .glide,
    time: Float = 0,
  ) {
    var hull = Self.convexHull(of: [corners.0, corners.1, corners.2, corners.3])
    let center = hull.reduce(.zero, +) / Float(max(hull.count, 1))
    let tail = tail ?? center
    let axis = center - tail
    let axisLengthSquared = (axis * axis).sum()
    if effectRadius > 0, axisLengthSquared > 0.0001 {
      let normal = SIMD2(-axis.y, axis.x) / axisLengthSquared.squareRoot()
      var minimum: Float = 0
      var maximum: Float = 0
      for corner in hull {
        let across = ((corner - center) * normal).sum()
        minimum = min(minimum, across)
        maximum = max(maximum, across)
      }
      trailHalfWidth = (maximum - minimum) / 2
      trailAxis = trailHalfWidth > 0 ? axis : .zero
    } else {
      trailHalfWidth = 0
      trailAxis = .zero
    }
    while hull.count < 4 {
      hull.append(hull.last ?? .zero)
    }
    self.corners = (hull[0], hull[1], hull[2], hull[3])
    self.color = color
    self.textureSize = textureSize
    self.tail = tail
    self.effectRadius = effectRadius
    self.shader = shader.effectID
    self.time = time
  }

  /// Andrew's monotone chain, wound so the shoelace area is positive.
  private static func convexHull(of points: [SIMD2<Float>]) -> [SIMD2<Float>] {
    let sorted = points.sorted { ($0.x, $0.y) < ($1.x, $1.y) }
    func cross(_ o: SIMD2<Float>, _ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Float {
      (a.x - o.x) * (b.y - o.y) - (a.y - o.y) * (b.x - o.x)
    }
    func chain(_ points: some Sequence<SIMD2<Float>>) -> [SIMD2<Float>] {
      var chain = [SIMD2<Float>]()
      for point in points {
        while chain.count >= 2, cross(chain[chain.count - 2], chain[chain.count - 1], point) <= 0 {
          chain.removeLast()
        }
        chain.append(point)
      }
      return chain
    }
    let lower = chain(sorted)
    let upper = chain(sorted.reversed())
    return Array(lower.dropLast() + upper.dropLast())
  }
}

public struct GridMetalScene {
  public static let cursorSlot = 1
  public static let extraCursorsSlot = 2

  /// How far each row slot has moved since its instances were built, and its
  /// GridMetalRowKind. The shader adds the offset, so scrolling a row costs one
  /// float. Slot zero is reserved, the next two are for the cursors.
  public var rowOffsets: [SIMD2<Float>] = [.zero, .zero, .zero]
  public var backgroundQuads: [GridMetalQuadInstance] = []
  public var decorationQuads: [GridMetalQuadInstance] = []
  public var glyphs = GridMetalGlyphs()
  public var extraCursorQuads: [GridMetalQuadInstance] = []
  public var extraCursorGlyphs = GridMetalGlyphs()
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
