// SPDX-License-Identifier: MIT

// Explicitly nonisolated, so the app target's MainActor default does not reach
// types driven from GridsSurfaceLayer's nonisolated CALayer overrides.

import AppKit
import CoreText
import Metal

/// Unchecked because MTLTexture is an unannotated SDK protocol, though Metal
/// documents it as safe to build on one thread and consume on another.
nonisolated struct GridPreparedMetalFrame: @unchecked Sendable {
  let scene: GridMetalScene
  let staticRevision: UInt64
  let atlasTextures: [Int: MTLTexture]
  let clearColor: MTLClearColor
  /// The rows that scroll, in the scene's coordinates. nil when none animate.
  var scrollRegion: Range<CGFloat>? = nil
  /// How far the text in the region moved up since the previous frame. nil
  /// when it jumped in a way that cannot be animated.
  var scrolledBy: CGFloat? = nil
}

/// How a row slot reacts to an animated scroll.
nonisolated enum GridMetalRowKind: Float {
  /// Margins such as a winbar, which stay put.
  case fixed = 0
  case scrolling = 1
  /// A row that just scrolled out of the region, shown only mid-animation.
  case ghost = 2
}

struct GridMetalQuadInstance {
  var origin: SIMD2<Float>
  var size: SIMD2<Float>
  var color: SIMD4<Float>
  /// Index into the scene's row offsets. Stable for the life of a cached row,
  /// so a row that scrolls never has its instances rewritten.
  var rowSlot: Float
}

struct GridMetalGlyphInstance {
  var origin: SIMD2<Float>
  var size: SIMD2<Float>
  var uvOrigin: SIMD2<Float>
  var uvSize: SIMD2<Float>
  var color: SIMD4<Float>
  var rowSlot: Float
  var backgroundLuminance: Float
}

struct GridMetalGlyphBatch {
  let page: Int
  let start: Int
  var count: Int
}

nonisolated struct GridMetalGlyphs {
  var instances: [GridMetalGlyphInstance] = []
  var batches: [GridMetalGlyphBatch] = []
  var pages: Set<Int> = []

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

nonisolated struct GridMetalScene {
  static let cursorSlot = 1

  /// How far each row slot has moved since its instances were built, and its
  /// GridMetalRowKind. The shader adds the offset, so scrolling a row costs one
  /// float. Slot zero is reserved, slot one is the cursor's.
  var rowOffsets: [SIMD2<Float>] = [.zero, .zero]
  var backgroundQuads: [GridMetalQuadInstance] = []
  var decorationQuads: [GridMetalQuadInstance] = []
  var glyphs = GridMetalGlyphs()
  var cursorQuads: [GridMetalQuadInstance] = []
  var cursorGlyphs = GridMetalGlyphs()
}

/// How large each of a scene's arrays turned out to be. Carried from one frame
/// to the next so the arrays can be sized once instead of grown by doubling.
nonisolated struct GridMetalSceneCounts {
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
