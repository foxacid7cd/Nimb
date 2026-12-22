// SPDX-License-Identifier: MIT

import Metal
import NimbRendering
import Testing

@Suite(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "needs a Metal device"))
struct GridMotionBlurTests {
  private static let height = 24

  @Test func `a moving line smears evenly, without gaps`() throws {
    let smeared = try blur(line: 12, travel: 12)
    #expect(smeared[12] == smeared.max())
    #expect(smeared[7 ... 17].allSatisfy { $0 > 0 })
    #expect(smeared[..<4].allSatisfy { $0 == 0 } && smeared[21...].allSatisfy { $0 == 0 })
  }

  @Test func `text about to stop is sharp`() throws {
    let sharp = try blur(line: 12, travel: 1)
    #expect(sharp[12] == 255 && sharp[11] == 0 && sharp[13] == 0)
  }

  @Test func `rows outside the moving ones do not bleed in`() throws {
    let smeared = try blur(line: 3, travel: 12, top: 4)
    #expect(smeared[4...].allSatisfy { $0 == 0 })
  }

  /// A column of pixels after blurring one white line.
  private func blur(line: Int, travel: Float, top: Float = 0) throws -> [UInt8] {
    let renderer = try #require(GridMetalRenderer.shared)
    let height = Self.height
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: 1, height: height, mipmapped: false)
    descriptor.usage = [.renderTarget, .shaderRead]
    descriptor.storageMode = .shared
    let source = try #require(renderer.device.makeTexture(descriptor: descriptor))
    let target = try #require(renderer.device.makeTexture(descriptor: descriptor))
    var pixels = [UInt8](repeating: 0, count: height * 4)
    pixels.replaceSubrange(line * 4 ..< line * 4 + 4, with: [255, 255, 255, 255])
    source.replace(region: MTLRegionMake2D(0, 0, 1, height), mipmapLevel: 0, withBytes: pixels, bytesPerRow: 4)

    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = target
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].storeAction = .store
    let commandBuffer = try #require(renderer.commandQueue.makeCommandBuffer())
    let encoder = try #require(commandBuffer.makeRenderCommandEncoder(descriptor: pass))
    var quad = GridMetalQuadInstance(origin: .zero, size: .init(1, Float(height)), color: .zero, rowSlot: 0)
    let uniforms: [Float] = [1, Float(height), 0, 0, 0, 0, 1, 0]
    let rowOffsets: [Float] = [0, 0]
    let motion: [Float] = [top, Float(height), travel]
    encoder.setRenderPipelineState(renderer.motionBlurPipelineState)
    encoder.setVertexBytes(&quad, length: MemoryLayout<GridMetalQuadInstance>.stride, index: 0)
    encoder.setVertexBytes(uniforms, length: uniforms.count * 4, index: 1)
    encoder.setVertexBytes(rowOffsets, length: rowOffsets.count * 4, index: 2)
    encoder.setFragmentBytes(motion, length: motion.count * 4, index: 0)
    encoder.setFragmentTexture(source, index: 0)
    encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    encoder.endEncoding()
    commandBuffer.commit()
    commandBuffer.waitUntilCompleted()

    target.getBytes(&pixels, bytesPerRow: 4, from: MTLRegionMake2D(0, 0, 1, height), mipmapLevel: 0)
    return stride(from: 0, to: pixels.count, by: 4).map { pixels[$0] }
  }
}
