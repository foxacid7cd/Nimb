// SPDX-License-Identifier: MIT

@testable import NimbRendering
import CoreGraphics
import Metal
import NimbState
import Testing

/// The surface is 32 points on a side, at two pixels a point.
@Suite(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "needs a Metal device"))
struct GridSurfaceRendererTests {
  private typealias Color = SIMD4<Float>

  private enum Slot: Int, CaseIterable {
    case reserved
    case cursor
    case still
    case scrolling
    case ghost
    case cursorLine

    var kind: GridMetalRowKind {
      switch self {
      case .reserved,
           .still: .fixed
      case .cursor,
           .scrolling: .scrolling
      case .ghost: .ghost
      case .cursorLine: .cursorLine
      }
    }
  }

  /// Read in the surface's points, origin at the bottom left.
  private struct Picture {
    static let side = 64

    let bytes: [UInt8]

    subscript(x: Double, y: Double) -> Color {
      let offset = ((Self.side - 1 - Int(y * 2)) * Self.side + Int(x * 2)) * 4
      return .init(Float(bytes[offset + 2]), Float(bytes[offset + 1]), Float(bytes[offset]), Float(bytes[offset + 3])) / 255
    }
  }

  private static let black = Color(0, 0, 0, 1)
  private static let white = Color(1, 1, 1, 1)
  private static let red = Color(1, 0, 0, 1)
  private static let green = Color(0, 1, 0, 1)
  private static let blue = Color(0, 0, 1, 1)
  private static let yellow = Color(1, 1, 0, 1)
  private static let bounds = CGRect(x: 0, y: 0, width: 32, height: 32)
  private static let middle = CGRect(x: 8, y: 8, width: 16, height: 16)

  private let surface = GridSurfaceRenderer(framesInFlight: 2)

  @Test func `grids are drawn back to front, each inside its frame`() throws {
    let bottom = grid(1, at: .init(x: 0, y: 0, width: 32, height: 16), Self.blue)
    let middle = grid(2, at: Self.middle, Self.green, rows: [row(4 ..< 8, Self.red)])

    let picture = try draw([bottom, middle])
    #expect(picture[8, 12] == Self.red && picture[23.5, 15.5] == Self.red)
    #expect(picture[7.5, 12] == Self.blue && picture[24, 12] == Self.blue)
    #expect(picture[8, 8] == Self.green && picture[8, 23.5] == Self.green)
    #expect(picture[8, 7.5] == Self.blue && picture[8, 24] == Self.blue)

    let reversed = try draw([middle, bottom])
    #expect(reversed[8, 15.5] == Self.blue && reversed[8, 16] == Self.green)
    #expect(reversed[0, 31] == Self.green)
  }

  @Test func `a new scene replaces the one uploaded before`() throws {
    for (revision, color) in [(1, Self.red), (1, Self.red), (1, Self.red), (2, Self.green), (2, Self.green), (3, Self.blue)] {
      let grid = grid(1, at: Self.bounds, Self.black, rows: [row(0 ..< 32, color)], revision: UInt64(revision))
      #expect(try draw([grid])[16, 16] == color)
    }
  }

  @Test func `a grid leaves nothing behind once it is not drawn`() throws {
    let below = grid(1, at: Self.bounds, Self.black)
    for color in [Self.red, Self.green] {
      let grid = grid(2, at: Self.middle, Self.black, rows: [row(0 ..< 32, color)], revision: 1)
      for _ in 0 ..< 3 {
        #expect(try draw([below, grid])[16, 16] == color)
      }
      #expect(try draw([below])[16, 16] == Self.black)
    }
  }

  @Test func `rows scroll between margins that stay`() throws {
    let rows = [
      row(0 ..< 8, Self.red),
      row(8 ..< 16, Self.yellow, .scrolling),
      row(16 ..< 24, Self.green, .scrolling),
      row(24 ..< 32, Self.blue, .ghost),
      row(28 ..< 32, Self.white),
    ]
    let atRest = try draw([grid(1, at: Self.bounds, Self.black, rows: rows)])
    #expect(atRest[0, 7.5] == Self.red && atRest[0, 8] == Self.yellow)
    #expect(atRest[0, 23.5] == Self.green && atRest[0, 24] == Self.black && atRest[0, 28] == Self.white)

    let scrolling = try draw([grid(1, at: Self.bounds, Self.black, rows: rows, scrollOffset: -4)])
    #expect(scrolling[0, 7.5] == Self.red && scrolling[0, 8] == Self.yellow)
    #expect(scrolling[0, 11.5] == Self.yellow && scrolling[0, 12] == Self.green)
    #expect(scrolling[0, 19.5] == Self.green && scrolling[0, 20] == Self.blue)
    #expect(scrolling[0, 23.5] == Self.blue && scrolling[0, 24] == Self.black && scrolling[0, 28] == Self.white)
  }

  @Test func `the cursor line moves apart from the rows, over their backgrounds`() throws {
    let rows = [row(8 ..< 24, Self.blue, .scrolling)]
    let cursorLine = [row(16 ..< 20, Self.white, .cursorLine), row(18 ..< 20, Self.red, .scrolling)]
    for (scrollOffset, cursorLineOffset) in [(-4.0, 0.0), (0, 4)] {
      let picture = try draw([grid(
        1,
        at: Self.bounds,
        Self.black,
        rows: rows,
        cursorLineRows: cursorLine,
        scrollOffset: scrollOffset,
        cursorLineOffset: cursorLineOffset,
      )])
      #expect(picture[0, 16 + cursorLineOffset] == Self.white && picture[0, 17.5 + cursorLineOffset] == Self.white)
      #expect(picture[0, 18 + scrollOffset] == Self.red)
      #expect(picture[0, 12] == Self.blue && picture[0, 7.5] == Self.black)
    }
  }

  @Test func `a jump smears the rows, but not the margins`() throws {
    let rows = [row(0 ..< 8, Self.red), row(14 ..< 18, Self.white, .scrolling), row(24 ..< 32, Self.red)]
    let sharp = try draw([grid(1, at: Self.bounds, Self.black, rows: rows, scrollOffset: -2)])
    #expect(sharp[0, 12] == Self.white && sharp[0, 18] == Self.black)

    let smeared = try draw([grid(1, at: Self.bounds, Self.black, rows: rows, scrollOffset: -2, blurTravel: 16)])
    #expect(smeared[0, 18].x > 0 && smeared[0, 18].x < smeared[0, 14].x)
    #expect(smeared[0, 8].x > 0)
    #expect(stride(from: 8, to: 24, by: 0.5).allSatisfy { smeared[0, $0].x == smeared[0, $0].y })
    #expect(smeared[0, 7.5] == Self.red && smeared[0, 24] == Self.red)
  }

  @Test(arguments: [false, true])
  func `the cursor is above every window, and colours the text it covers`(isWindowFloating: Bool) throws {
    let below = try grid(1, at: Self.bounds, Self.blue, cursorText: .init(x: 12, y: 14, width: 16, height: 4))
    let window = grid(2, at: Self.middle, Self.green)
    let picture = try draw(
      isWindowFloating ? [below] : [below, window],
      layers: isWindowFloating ? [[float(window)]] : [],
      cursor: cursor(in: below, at: .init(x: 12, y: 12, width: 8, height: 14)),
    )
    #expect(picture[12, 12] == Self.red && picture[19.5, 25.5] == Self.red)
    #expect(picture[11.5, 12] == Self.green && picture[20, 12] == Self.green)
    #expect(picture[12, 14] == Self.white && picture[19.5, 17.5] == Self.white)
    #expect(picture[20, 14] == Self.green && picture[26, 14] == Self.blue)
  }

  @Test func `the cursor stays inside the scrolling rows along with its text`() throws {
    let grid = try grid(1, at: Self.bounds, Self.blue, cursorText: .init(x: 12, y: 10, width: 8, height: 4), scrollOffset: -4)
    let picture = try draw(
      [grid],
      cursor: cursor(in: grid, at: .init(x: 12, y: 4, width: 8, height: 8), scrollClip: .init(x: 0, y: 8, width: 32, height: 16)),
    )
    #expect(picture[12, 7.5] == Self.blue && picture[12, 8] == Self.white)
    #expect(picture[12, 9.5] == Self.white && picture[12, 10] == Self.red)
    #expect(picture[12, 11.5] == Self.red && picture[12, 12] == Self.blue)
  }

  @Test func `a translucent window blurs what is behind it`() throws {
    let below = grid(1, at: Self.bounds, Self.black, rows: [row(16 ..< 32, Self.white)])
    let window = grid(2, at: Self.middle, Self.black)

    let translucent = try draw([below], layers: [[float(window, isTranslucent: true)]])
    #expect(translucent[7.5, 15.5] == Self.black && translucent[7.5, 16] == Self.white)
    #expect(translucent[16, 14].x > 0.1 && translucent[16, 18].x < 0.3)
    #expect(translucent[16, 14].x < translucent[16, 18].x)

    let opaque = try draw([below], layers: [[float(window)]])
    #expect(opaque[16, 14] == Self.black && opaque[16, 18] == Self.black)
  }

  @Test func `an opening window lets through what is behind it`() throws {
    let below = grid(1, at: Self.bounds, Self.blue)
    let picture = try draw([below], layers: [[float(grid(2, at: Self.middle, Self.red), progress: 0.5)]])
    #expect(abs(picture[8, 8].x - 0.5) < 0.01 && abs(picture[8, 8].z - 0.5) < 0.01)
    #expect(picture[7.5, 8] == Self.blue)
  }

  @Test func `a grid without a background leaves the surface clear, but not what it draws`() throws {
    let picture = try draw([grid(1, at: Self.bounds, .zero, rows: [row(8 ..< 16, .init(1, 0, 0, 0.5)), row(16 ..< 32, Self.white)])])
    #expect(picture[16, 4] == .zero)
    #expect(abs(picture[16, 12].x - 0.5) < 0.01 && abs(picture[16, 12].w - 0.5) < 0.01)
    #expect(picture[16, 24] == Self.white)
  }

  private func draw(
    _ grids: [GridSurfaceFrame.DrawnGrid],
    layers: [[GridSurfaceFrame.DrawnFloat]] = [],
    cursor: GridSurfaceFrame.DrawnCursor? = nil,
  ) throws
    -> Picture
  {
    let renderer = try #require(GridMetalRenderer.shared)
    let side = Picture.side
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: side, height: side, mipmapped: false)
    descriptor.usage = .renderTarget
    descriptor.storageMode = .shared
    let texture = try #require(renderer.device.makeTexture(descriptor: descriptor))
    let commandBuffer = try #require(renderer.commandQueue.makeCommandBuffer())
    try #require(surface.encode(
      .init(grids: grids, layers: layers, cursor: cursor),
      into: texture,
      scale: 2,
      renderer: renderer,
      commandBuffer: commandBuffer,
    ))
    commandBuffer.commit()
    commandBuffer.waitUntilCompleted()

    var bytes = [UInt8](repeating: 0, count: side * side * 4)
    texture.getBytes(&bytes, bytesPerRow: side * 4, from: MTLRegionMake2D(0, 0, side, side), mipmapLevel: 0)
    return .init(bytes: bytes)
  }

  /// Reaches past both sides of the grid, to be cut to its frame.
  private func row(_ rows: Range<Float>, _ color: Color, _ slot: Slot = .still) -> GridMetalQuadInstance {
    .init(origin: .init(-32, rows.lowerBound), size: .init(96, rows.upperBound - rows.lowerBound), color: color, rowSlot: Float(slot.rawValue))
  }

  /// With `cursorText`, the grid has the cursor, over white text that fills this rect.
  private func grid(
    _ id: Grid.ID,
    at frame: CGRect,
    _ background: Color,
    rows: [GridMetalQuadInstance] = [],
    cursorText: CGRect,
    scrollOffset: CGFloat = 0,
  ) throws
    -> GridSurfaceFrame.DrawnGrid
  {
    let device = try #require(GridMetalRenderer.shared?.device)
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .r8Unorm, width: 1, height: 1, mipmapped: false)
    let atlas = try #require(device.makeTexture(descriptor: descriptor))
    atlas.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: [UInt8.max], bytesPerRow: 1)
    var glyphs = GridMetalGlyphs()
    glyphs.append(
      .init(
        origin: .init(Float(cursorText.minX), Float(cursorText.minY)),
        size: .init(Float(cursorText.width), Float(cursorText.height)),
        uvOrigin: .zero,
        uvSize: .one,
        color: Self.white,
        rowSlot: Float(Slot.cursor.rawValue),
        backgroundLuminance: -1,
      ),
      page: 0,
    )
    return grid(id, at: frame, background, rows: rows, cursorGlyphs: glyphs, atlasTextures: [0: atlas], scrollOffset: scrollOffset)
  }

  private func grid(
    _ id: Grid.ID,
    at frame: CGRect,
    _ background: Color,
    rows: [GridMetalQuadInstance] = [],
    cursorLineRows: [GridMetalQuadInstance] = [],
    revision: UInt64 = 0,
    cursorGlyphs: GridMetalGlyphs? = nil,
    atlasTextures: [Int: MTLTexture] = [:],
    scrollOffset: CGFloat = 0,
    cursorLineOffset: CGFloat = 0,
    blurTravel: CGFloat = 0,
  )
  -> GridSurfaceFrame.DrawnGrid {
    var scene = GridMetalScene()
    scene.rowOffsets = Slot.allCases.map { .init(0, $0.kind.rawValue) }
    scene.backgroundQuads = rows
    scene.cursorLineQuads = cursorLineRows
    if let cursorGlyphs {
      scene.cursorGlyphs = cursorGlyphs
      scene.cursor = .init(quad: .init(origin: .zero, size: .zero, color: .zero, rowSlot: Float(Slot.cursor.rawValue)))
    }
    return .init(
      id: id,
      metalFrame: .init(
        scene: scene,
        staticRevision: revision,
        atlasTextures: atlasTextures,
        clearColor: .init(red: Double(background.x), green: Double(background.y), blue: Double(background.z), alpha: Double(background.w)),
        scrollRegion: 8 ..< 24,
      ),
      frame: frame,
      scrollOffset: scrollOffset,
      cursorLineOffset: cursorLineOffset,
      blurTravel: blurTravel,
    )
  }

  private func float(_ grid: GridSurfaceFrame.DrawnGrid, progress: Double = 1, isTranslucent: Bool = false) -> GridSurfaceFrame.DrawnFloat {
    .init(grid: grid, style: .panel, isAttached: false, progress: progress, isClosing: false, isTranslucent: isTranslucent)
  }

  private func cursor(in grid: GridSurfaceFrame.DrawnGrid, at rect: CGRect, scrollClip: CGRect? = nil) -> GridSurfaceFrame.DrawnCursor {
    .init(
      grid: grid,
      corners: [
        .init(rect.minX, rect.minY),
        .init(rect.maxX, rect.minY),
        .init(rect.maxX, rect.maxY),
        .init(rect.minX, rect.maxY),
      ],
      color: Self.red,
      tail: .init(rect.midX, rect.midY),
      effectRadius: 0,
      scrollOffset: grid.scrollOffset,
      scrollClip: scrollClip,
      shader: .glide,
      shaderTime: 0,
    )
  }
}
