// SPDX-License-Identifier: MIT

import Metal
import NimbRendering
import Testing

@Suite(.enabled(if: GridMetalRenderer.shared != nil, "needs a Metal device"))
struct GridCursorRenderingTests {
  private static let size = 16
  private static let red = SIMD4<Float>(1, 0, 0, 1)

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

  @Test func `the trail behind the cursor is even and fades out`() throws {
    // The cursor at x 12 to 16, its trail 4 pixels thick back to x 0.
    let red = try render([.init(12, 12), .init(16, 12), .init(16, 4), .init(12, 4)], tail: .init(0, 8), trailRadius: 2)
    #expect(red[8][13] == 255 && red[8][15] == 255)
    #expect(red[8][10] > 230)
    #expect(red[8][4] > 60 && red[8][4] < 200)
    #expect(red[8][1] < red[8][4])
    #expect(red[3][4] == 0 && red[12][4] == 0)
    #expect(red[4][13] == 255)
  }

  @Test func `a slanted edge is antialiased`() throws {
    let red = try render([.init(2, 14), .init(14, 14), .init(14, 2), .init(2, 13)])
    let edge = red[7][7]
    #expect(edge > 20 && edge < 235)
    #expect(red[12][3] == 255 && red[13][13] == 255)
    #expect(red[2][3] == 0)
  }

  /// The red of every pixel after drawing the cursor shape with `corners`.
  private func render(
    _ corners: [SIMD2<Float>],
    tail: SIMD2<Float>? = nil,
    trailRadius: Float = 0,
  ) throws
    -> [[UInt8]]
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
    pass.colorAttachments[0].clearColor = .init()
    let commandBuffer = try #require(renderer.commandQueue.makeCommandBuffer())
    let encoder = try #require(commandBuffer.makeRenderCommandEncoder(descriptor: pass))
    var shape = GridMetalCursorShape(
      corners: corners,
      color: Self.red,
      textureSize: .init(Float(Self.size), Float(Self.size)),
      tail: tail,
      trailRadius: trailRadius,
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
      (0 ..< Self.size).map { x in bytes[(y * Self.size + x) * 4 + 2] }
    }
  }
}
