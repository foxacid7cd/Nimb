// SPDX-License-Identifier: MIT

import Metal
import NimbRendering
import Testing

@Suite(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "needs a Metal device"))
struct GridCursorRenderingTests {
  private struct Pixel: Equatable {
    let blue: UInt8
    let green: UInt8
    let red: UInt8
    let alpha: UInt8
  }

  private static let size = 24
  private static let red = SIMD4<Float>(1, 0, 0, 1)
  private static let cursor = [
    SIMD2<Float>(12, 12), SIMD2<Float>(16, 12),
    SIMD2<Float>(16, 4), SIMD2<Float>(12, 4),
  ]

  @Test(arguments: [false, true])
  func `a rectangle covers exactly its pixels, in either winding`(isReversed: Bool) throws {
    let corners: [SIMD2<Float>] = [.init(4, 10), .init(12, 10), .init(12, 4), .init(4, 4)]
    let red = try render(isReversed ? corners.reversed() : corners)
    #expect(red[4][4] == 255 && red[9][11] == 255)
    #expect(red[3][4] == 0 && red[4][3] == 0 && red[10][11] == 0 && red[9][12] == 0)
  }

  @Test func `crossed corners cover their hull`() throws {
    // A bowtie: the second and fourth corners swapped.
    let red = try render([.init(2, 2), .init(14, 14), .init(14, 2), .init(2, 14)])
    #expect(red[8][8] == 255)
    #expect(red[4][8] == 255 && red[8][4] == 255 && red[12][8] == 255 && red[8][12] == 255)
    #expect(red[0][0] == 0 && red[15][15] == 0)
  }

  @Test func `glide narrows and fades toward the tail`() throws {
    let red = try render([.init(12, 12), .init(16, 12), .init(16, 4), .init(12, 4)], tail: .init(0, 8), effectRadius: 2)
    #expect(red[8][13] == 255 && red[8][15] == 255)
    #expect(red[5][9] > 200 && red[11][9] == red[5][9])
    #expect(red[8][10] > 200)
    #expect(red[8][4] > 60 && red[8][4] < 200)
    #expect(red[8][1] < red[8][4])
    #expect(red[3][9] == 0 && red[12][9] == 0)
    #expect(red[4][2] == 0 && red[11][2] == 0)
    #expect(red[4][13] == 255)
  }

  @Test func `the trail has a rounded end`() throws {
    let red = try render([.init(12, 12), .init(16, 12), .init(16, 4), .init(12, 4)], tail: .init(8, 8), effectRadius: 2)
    #expect(red[8][5] == 0 && red[5][6] == 0)
    #expect(red[6][6] > 0 && red[6][6] < red[7][6])
    #expect(red[9][6] == red[6][6] && red[8][6] == red[7][6])
  }

  @Test func `the trail spans the cursor across its direction of travel`() {
    func halfWidth(at tail: SIMD2<Float>) -> Float {
      GridMetalCursorShape(
        corners: (.init(12, 12), .init(16, 12), .init(16, 4), .init(12, 4)),
        color: Self.red,
        textureSize: .init(24, 24),
        tail: tail,
        effectRadius: 2,
      ).trailHalfWidth
    }
    #expect(halfWidth(at: .init(0, 8)) == 4)
    #expect(halfWidth(at: .init(14, 20)) == 2)
    #expect(abs(halfWidth(at: .init(2, 20)) - 3 * Float(2).squareRoot()) < 0.0001)
  }

  @Test func `a slanted edge is antialiased`() throws {
    let red = try render([.init(2, 14), .init(14, 14), .init(14, 2), .init(2, 13)])
    let edge = red[7][7]
    #expect(edge > 20 && edge < 235)
    #expect(red[12][3] == 255 && red[13][13] == 255)
    #expect(red[2][3] == 0)
  }

  @Test func `the cursor shape layout matches its shader`() {
    #expect(MemoryLayout<GridMetalCursorShape>.stride == 96)
    #expect(MemoryLayout<GridMetalCursorShape>.offset(of: \.color) == 32)
    #expect(MemoryLayout<GridMetalCursorShape>.offset(of: \.tail) == 56)
    #expect(MemoryLayout<GridMetalCursorShape>.offset(of: \.trailAxis) == 64)
    #expect(MemoryLayout<GridMetalCursorShape>.offset(of: \.effectRadius) == 72)
    #expect(MemoryLayout<GridMetalCursorShape>.offset(of: \.trailHalfWidth) == 76)
    #expect(MemoryLayout<GridMetalCursorShape>.offset(of: \.shader) == 80)
    #expect(MemoryLayout<GridMetalCursorShape>.offset(of: \.time) == 84)
  }

  @Test(arguments: CursorShader.allCases)
  func `every cursor shader keeps the cursor solid`(shader: CursorShader) throws {
    let pixels = try renderPixels(tail: .init(0, 8), effectRadius: 2, shader: shader)
    let center = pixels[8][14]
    #expect(center.red == 255 && center.green == 0 && center.blue == 0 && center.alpha == 255)
  }

  @Test(arguments: CursorShader.allCases)
  func `the trail preserves an opaque background`(shader: CursorShader) throws {
    let pixels = try renderPixels(tail: .init(0, 8), effectRadius: 2, shader: shader, backgroundAlpha: 1)
    let trail = pixels[8][4]
    #expect(trail.red > 0 || trail.green > 0 || trail.blue > 0)
    #expect(trail.alpha == 255)
  }

  @Test func `glide blends once over a transparent background`() throws {
    let pixels = try renderPixels(tail: .init(0, 8), effectRadius: 2)
    let trail = pixels[8][4]
    #expect(trail.red > 0 && trail.red < 255)
    #expect(trail.alpha == trail.red)
  }

  @Test(arguments: CursorShader.allCases)
  func `zero radius draws only the cursor even when its tail lags`(shader: CursorShader) throws {
    let moving = try renderPixels(tail: .init(0, 8), effectRadius: 0, shader: shader)
    let stationary = try renderPixels(effectRadius: 2, shader: shader)
    #expect(moving == stationary)
  }

  @Test func `warp reaches full trail opacity closer to the tail than glide`() throws {
    let warp = try renderPixels(tail: .init(0, 8), effectRadius: 2, shader: .warp)
    let glide = try renderPixels(tail: .init(0, 8), effectRadius: 2)
    #expect(warp[5][9].red > 200 && warp[11][9].red > 200)
    #expect(warp[8][4].red > 200)
    #expect(glide[8][4].red < warp[8][4].red)
    #expect(warp[3][9].red == 0)
  }

  @Test(arguments: [CursorShader.glide, .warp, .blaze, .rainbow])
  func `a wide trail joins the cursor without protruding in front`(shader: CursorShader) throws {
    let pixels = try renderPixels(tail: .init(0, 8), effectRadius: 2, shader: shader)
    let middle = pixels[8][11].alpha
    #expect(middle > 0)
    #expect(pixels[5][11].alpha == middle && pixels[11][11].alpha == middle)
    #expect(pixels[8][16].alpha == 0 && pixels[5][16].alpha == 0)
  }

  @Test(arguments: [CursorShader.glide, .warp, .blaze, .rainbow])
  func `a diagonal trail joins the whole side of a vertical cursor`(shader: CursorShader) throws {
    let corners: [SIMD2<Float>] = [.init(16, 4), .init(18, 4), .init(18, 18), .init(16, 18)]
    let pixels = try renderPixels(corners, tail: .init(3, 19), effectRadius: 1, shader: shader)
    #expect(pixels[6][15].alpha > 0 && pixels[14][15].alpha > 0)
    #expect(pixels[6][18].alpha == 0 && pixels[14][18].alpha == 0)
  }

  @Test func `the comet shader glows around its head`() throws {
    let comet = try renderPixels(tail: .init(0, 8), effectRadius: 2, shader: .comet)
    let glide = try renderPixels(tail: .init(0, 8), effectRadius: 2)
    #expect(comet[8][16].red > 30)
    #expect(glide[8][16].red == 0)
  }

  @Test func `the comet head halo is compact and softer at the corners`() throws {
    let comet = try renderPixels(tail: .init(0, 8), effectRadius: 2, shader: .comet)
    #expect(comet[3][16].red > 0 && comet[3][16].red < comet[8][16].red)
    #expect(comet[8][20].red > 0 && comet[8][23].red == 0)
  }

  @Test(arguments: [SIMD2<Float>(13, 8), SIMD2<Float>(12.5, 6.5), SIMD2<Float>(11.5, 8)])
  func `the comet draws no halo or trail on the smallest moves`(tail: SIMD2<Float>) throws {
    let comet = try renderPixels(tail: tail, effectRadius: 2, shader: .comet)
    let stationary = try renderPixels(effectRadius: 2, shader: .comet)
    #expect(comet == stationary)
  }

  @Test func `the comet halo fades to zero as the cursor settles`() throws {
    let moving = try renderPixels(tail: .init(0, 8), effectRadius: 2, shader: .comet)
    let slowing = try renderPixels(tail: .init(8, 8), effectRadius: 2, shader: .comet)
    let nearlyStopped = try renderPixels(tail: .init(9.5, 8), effectRadius: 2, shader: .comet)
    let finishing = try renderPixels(tail: .init(10.5, 8), effectRadius: 2, shader: .comet)
    #expect(moving[8][16].red > slowing[8][16].red)
    #expect(slowing[8][16].red > nearlyStopped[8][16].red)
    #expect(nearlyStopped[8][16].red > 0)
    #expect(finishing[8][16].red == 0)
  }

  @Test(arguments: CursorShader.allCases)
  func `a vertical cursor leaves no lingering diagonal smear as it lands`(shader: CursorShader) throws {
    var animation = GridCursorAnimation()
    animation.move(to: .init(x: 2, y: 12, width: 2, height: 12), at: 0, isAnimated: true)
    animation.move(to: .init(x: 18, y: 0, width: 2, height: 12), at: 1, isAnimated: true)

    let movingCorners = animation.corners(at: 1.09).map { SIMD2(Float($0.x), Float($0.y)) }
    let movingTail = SIMD2(Float(animation.tail.x), Float(animation.tail.y))
    let moving = try renderPixels(movingCorners, tail: movingTail, effectRadius: 1, shader: shader)
    let movingCursor = try renderPixels(movingCorners, shader: shader)
    #expect(moving != movingCursor)

    let landingCorners = animation.corners(at: 1.17).map { SIMD2(Float($0.x), Float($0.y)) }
    let landingTail = SIMD2(Float(animation.tail.x), Float(animation.tail.y))
    let landing = try renderPixels(landingCorners, tail: landingTail, effectRadius: 1, shader: shader)
    let landingCursor = try renderPixels(landingCorners, shader: shader)
    #expect(!animation.isAtRest)
    #expect(landing == landingCursor)
  }

  @Test func `a short diagonal comet narrows as it fades`() throws {
    let corners: [SIMD2<Float>] = [.init(14, 1), .init(16, 1), .init(16, 23), .init(14, 23)]
    let comet = try renderPixels(corners, tail: .init(8, 17), effectRadius: 1, shader: .comet)
    #expect(comet[17][8].alpha > 0)
    #expect(comet[11][4].alpha == 0)
  }

  @Test func `the comet glows outside its trail and fades toward the tail`() throws {
    let corners: [SIMD2<Float>] = [.init(20, 12), .init(24, 12), .init(24, 4), .init(20, 4)]
    let comet = try renderPixels(corners, tail: .init(0, 8), effectRadius: 2, shader: .comet)
    let glide = try renderPixels(corners, tail: .init(0, 8), effectRadius: 2)
    #expect(comet[3][4].red > 0 && comet[3][4].red < comet[3][15].red)
    #expect(comet[0][4].red > 0 && comet[0][4].red < comet[3][4].red)
    #expect(glide[3][4].red == 0 && glide[3][15].red == 0)
  }

  @Test func `a diagonal comet glows around the cursor and on both sides of the trail`() throws {
    let comet = try renderPixels(tail: .init(4, 18), effectRadius: 2, shader: .comet)
    let glide = try renderPixels(tail: .init(4, 18), effectRadius: 2)
    #expect(comet[7][16].red > 0 && comet[12][13].red > 0)
    #expect(comet[7][6].red > 0 && comet[22][6].red > 0)
    #expect(glide[7][6].red == 0 && glide[22][6].red == 0)
    #expect(comet[0][0].red == 0 && comet[23][23].red == 0)
  }

  @Test(arguments: CursorShader.allCases)
  func `a diagonal trail ends in a symmetric cap even for a tall cursor`(shader: CursorShader) throws {
    let corners: [SIMD2<Float>] = [.init(20, 8), .init(24, 8), .init(24, 0), .init(20, 0)]
    let pixels = try renderPixels(corners, tail: .init(5, 21), effectRadius: 2, shader: shader)
    let left = pixels[21][3]
    let right = pixels[22][4]
    #expect(left.alpha > 0)
    #expect(left == right)
  }

  @Test func `the blaze shader has a brighter core than its edge`() throws {
    let blaze = try renderPixels(tail: .init(0, 8), effectRadius: 2, shader: .blaze)
    #expect(blaze[8][9].red > 200)
    #expect(blaze[4][10].red > 70 && blaze[4][10].red < blaze[8][10].red)
  }

  @Test func `the rainbow shader cycles colours along the trail`() throws {
    let rainbow = try renderPixels(tail: .init(0, 8), effectRadius: 2, shader: .rainbow)
    let nearTail = rainbow[8][6]
    let nearHead = rainbow[8][10]
    #expect(nearTail.green > 20 || nearTail.blue > 20)
    #expect(nearTail.red != nearHead.red || nearTail.green != nearHead.green || nearTail.blue != nearHead.blue)
  }

  @Test func `the rainbow shader moves with time`() throws {
    let first = try renderPixels(tail: .init(0, 8), effectRadius: 2, shader: .rainbow, time: 0)
    let second = try renderPixels(tail: .init(0, 8), effectRadius: 2, shader: .rainbow, time: 0.5)
    #expect(first[8][8].green != second[8][8].green || first[8][8].blue != second[8][8].blue)
  }

  /// The red of every pixel after drawing the cursor shape with `corners`.
  private func render(
    _ corners: [SIMD2<Float>],
    tail: SIMD2<Float>? = nil,
    effectRadius: Float = 0,
  ) throws
    -> [[UInt8]]
  {
    try renderPixels(corners, tail: tail, effectRadius: effectRadius)
      .map { $0.map(\.red) }
  }

  private func renderPixels(
    _ corners: [SIMD2<Float>] = cursor,
    tail: SIMD2<Float>? = nil,
    effectRadius: Float = 0,
    shader: CursorShader = .glide,
    time: Float = 0,
    backgroundAlpha: Double = 0,
  ) throws
    -> [[Pixel]]
  {
    let renderer = try #require(GridMetalRenderer.shared)
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(
      pixelFormat: .bgra8Unorm,
      width: Self.size,
      height: Self.size,
      mipmapped: false,
    )
    descriptor.usage = .renderTarget
    descriptor.storageMode = .private
    let texture = try #require(renderer.device.makeTexture(descriptor: descriptor))
    let buffer = try #require(renderer.device.makeBuffer(length: Self.size * Self.size * 4, options: .storageModeShared))

    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = texture
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].storeAction = .store
    pass.colorAttachments[0].clearColor = .init(red: 0, green: 0, blue: 0, alpha: backgroundAlpha)
    let commandBuffer = try #require(renderer.commandQueue.makeCommandBuffer())
    let encoder = try #require(commandBuffer.makeRenderCommandEncoder(descriptor: pass))
    var shape = GridMetalCursorShape(
      corners: (corners[0], corners[1], corners[2], corners[3]),
      color: Self.red,
      textureSize: .init(Float(Self.size), Float(Self.size)),
      tail: tail,
      effectRadius: effectRadius,
      shader: shader,
      time: time,
    )
    encoder.setRenderPipelineState(renderer.cursorPipelineState)
    encoder.setVertexBytes(&shape, length: MemoryLayout<GridMetalCursorShape>.stride, index: 0)
    encoder.setFragmentBytes(&shape, length: MemoryLayout<GridMetalCursorShape>.stride, index: 0)
    encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    encoder.endEncoding()
    let blit = try #require(commandBuffer.makeBlitCommandEncoder())
    blit.copy(
      from: texture,
      sourceSlice: 0,
      sourceLevel: 0,
      sourceOrigin: .init(x: 0, y: 0, z: 0),
      sourceSize: .init(width: Self.size, height: Self.size, depth: 1),
      to: buffer,
      destinationOffset: 0,
      destinationBytesPerRow: Self.size * 4,
      destinationBytesPerImage: Self.size * Self.size * 4,
    )
    blit.endEncoding()
    commandBuffer.commit()
    commandBuffer.waitUntilCompleted()

    let bytes = buffer.contents().bindMemory(to: UInt8.self, capacity: Self.size * Self.size * 4)
    return (0 ..< Self.size).map { y in
      (0 ..< Self.size).map { x in
        let offset = (y * Self.size + x) * 4
        return Pixel(
          blue: bytes[offset],
          green: bytes[offset + 1],
          red: bytes[offset + 2],
          alpha: bytes[offset + 3],
        )
      }
    }
  }
}
