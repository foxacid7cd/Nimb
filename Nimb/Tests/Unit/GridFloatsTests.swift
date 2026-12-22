// SPDX-License-Identifier: MIT

import CoreGraphics
import Metal
import NimbRendering
import Testing

struct GridFloatLayersTests {
  private typealias Item = GridFloatLayers.Item

  @Test func `windows side by side share a layer`() {
    #expect(layers(cells(10, 2, 30, 20), cells(40, 2, 30, 20)) == [
      [Item(index: 0, style: .panel), Item(index: 1, style: .panel)],
    ])
  }

  @Test func `a window over another gets its own layer`() {
    #expect(layers(cells(10, 2, 60, 20), cells(20, 8, 20, 8)) == [
      [Item(index: 0, style: .panel)],
      [Item(index: 1, style: .panel)],
    ])
  }

  @Test func `text inside a separate border window is a part of it`() {
    #expect(layers(cells(10, 2, 30, 20), cells(11, 3, 28, 18)) == [
      [Item(index: 0, style: .panel), Item(index: 1, style: .panel, host: 0)],
    ])
  }

  @Test func `a backdrop over the whole surface and a scrollbar keep what is behind sharp`() {
    #expect(layers(cells(0, 0, 100, 30), cells(10, 2, 30, 20), cells(39, 2, 1, 20)) == [
      [Item(index: 0, style: .sheet)],
      [Item(index: 1, style: .panel)],
      [Item(index: 2, style: .sheet)],
    ])
  }

  private func cells(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
    .init(x: x * 8, y: y * 16, width: width * 8, height: height * 16)
  }

  private func layers(_ rects: CGRect...) -> [[GridFloatLayers.Item]] {
    GridFloatLayers(
      frames: rects.map { ($0, false) },
      surfaceSize: .init(width: 800, height: 480),
      cellSize: .init(width: 8, height: 16),
    ).layers
  }
}

struct GridFloatAnimationTests {
  private static let rect = CGRect(x: 10, y: 10, width: 100, height: 50)

  @Test func `a window opens once`() {
    var animation = GridFloatAnimation()
    animation.update(visible: [2: Self.rect], at: 10, isAnimated: true)
    let first = animation.progress(of: 2, at: 10)
    let second = animation.progress(of: 2, at: 10.03)
    #expect(first > 0 && first < second && second < 1)
    animation.update(visible: [2: Self.rect], at: 10.2, isAnimated: true)
    #expect(animation.progress(of: 2, at: 10.2) == 1)
  }

  @Test func `a window replacing another shows at once`() {
    var animation = GridFloatAnimation()
    animation.update(visible: [2: Self.rect], at: 10, isAnimated: true)
    animation.update(visible: [:], at: 11, isAnimated: true)
    animation.update(visible: [3: Self.rect.insetBy(dx: 5, dy: 5)], at: 11.05, isAnimated: true)
    #expect(animation.progress(of: 3, at: 11.05) == 1)
    animation.update(visible: [3: Self.rect, 4: Self.rect.offsetBy(dx: 200, dy: 0)], at: 11.06, isAnimated: true)
    #expect(animation.progress(of: 4, at: 11.06) < 1)
  }

  @Test func `nothing animates when motion is reduced`() {
    var animation = GridFloatAnimation()
    animation.update(visible: [2: Self.rect], at: 10, isAnimated: false)
    #expect(animation.progress(of: 2, at: 10) == 1)
    animation.update(visible: [:], at: 11, isAnimated: false)
    #expect(animation.closing(at: 11).isEmpty)
  }

  @Test func `a closed window goes out`() throws {
    var animation = GridFloatAnimation()
    animation.update(visible: [2: Self.rect], at: 10, isAnimated: true)
    animation.update(visible: [:], at: 11, isAnimated: true)
    let first = try #require(animation.closing(at: 11)[2])
    let second = try #require(animation.closing(at: 11.05)[2])
    #expect(first < 1 && second < first)
    #expect(animation.closing(at: 11.2).isEmpty)
  }

  @Test func `a replaced window does not linger`() {
    var animation = GridFloatAnimation()
    animation.update(visible: [2: Self.rect], at: 10, isAnimated: true)
    animation.update(visible: [:], at: 11, isAnimated: true)
    animation.update(visible: [3: Self.rect], at: 11.02, isAnimated: true)
    #expect(animation.closing(at: 11.02).isEmpty)
  }
}

@Suite(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "needs a Metal device"))
struct GridCardRenderingTests {
  @Test func `a card has rounded corners, a border inside its edge and a shadow outside, lower down`() throws {
    let renderer = try #require(GridMetalRenderer.shared)
    let size = 32
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: size, height: size, mipmapped: false)
    descriptor.usage = [.renderTarget, .shaderRead]
    descriptor.storageMode = .shared
    let source = try #require(renderer.device.makeTexture(descriptor: descriptor))
    let target = try #require(renderer.device.makeTexture(descriptor: descriptor))
    var pixels = [UInt8](repeating: 200, count: size * size * 4)
    source.replace(region: MTLRegionMake2D(0, 0, size, size), mipmapLevel: 0, withBytes: pixels, bytesPerRow: size * 4)
    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = target
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].clearColor = .init(red: 0.5, green: 0.5, blue: 0.5, alpha: 1)
    pass.colorAttachments[0].storeAction = .store
    var card = GridMetalCard(
      rect: .init(8, 8, 24, 24),
      borderColor: .init(1, 1, 1, 1),
      cornerRadius: 4,
      borderWidth: 1,
      shadowDeviation: 2,
      shadowOffset: 1,
      shadowOpacity: 0.5,
    )
    let commandBuffer = try #require(renderer.commandQueue.makeCommandBuffer())
    let encoder = try #require(commandBuffer.makeRenderCommandEncoder(descriptor: pass))
    encoder.setRenderPipelineState(renderer.cardPipelineState)
    encoder.setFragmentTexture(source, index: 0)
    encoder.setFragmentBytes(&card, length: MemoryLayout<GridMetalCard>.stride, index: 0)
    encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    encoder.endEncoding()
    commandBuffer.commit()
    commandBuffer.waitUntilCompleted()

    target.getBytes(&pixels, bytesPerRow: size * 4, from: MTLRegionMake2D(0, 0, size, size), mipmapLevel: 0)
    let column = (0 ..< size).map { Int(pixels[($0 * size + 16) * 4]) }
    let background = column[0]
    #expect(column[8] == 255 && column[23] == 255)
    #expect(column[9 ... 22].allSatisfy { $0 == 200 })
    #expect(Int(pixels[(8 * size + 8) * 4]) < 200)
    #expect(column[24] < column[7] && column[7] < background)
  }
}

@Suite(.enabled(if: MTLCreateSystemDefaultDevice() != nil, "needs a Metal device"))
struct GridGlassRenderingTests {
  private static let size = 16

  @Test func `the backdrop shows through as much as the tint leaves`() throws {
    let pixels = try render(.init(tint: 0.75))
    #expect(abs(Int(pixels[8][8]) - 64) <= 1)
  }

  @Test func `a second background is no more opaque than the first`() throws {
    let glass = GridMetalGlass(tint: 0.5)
    #expect(try render(glass, quads: 2) == render(glass, quads: 1))
  }

  /// Blue of black quads over a white backdrop, onto nothing.
  private func render(_ glass: GridMetalGlass, quads: Int = 1) throws -> [[UInt8]] {
    let renderer = try #require(GridMetalRenderer.shared)
    let size = Self.size
    let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: size, height: size, mipmapped: false)
    descriptor.usage = [.renderTarget, .shaderRead]
    descriptor.storageMode = .shared
    let backdrop = try #require(renderer.device.makeTexture(descriptor: descriptor))
    let target = try #require(renderer.device.makeTexture(descriptor: descriptor))
    var pixels = [UInt8](repeating: 255, count: size * size * 4)
    let region = MTLRegionMake2D(0, 0, size, size)
    backdrop.replace(region: region, mipmapLevel: 0, withBytes: pixels, bytesPerRow: size * 4)

    let pass = MTLRenderPassDescriptor()
    pass.colorAttachments[0].texture = target
    pass.colorAttachments[0].loadAction = .clear
    pass.colorAttachments[0].storeAction = .store
    let commandBuffer = try #require(renderer.commandQueue.makeCommandBuffer())
    let encoder = try #require(commandBuffer.makeRenderCommandEncoder(descriptor: pass))
    var quad = GridMetalQuadInstance(origin: .zero, size: .init(16, 16), color: .init(0, 0, 0, 1), rowSlot: 0)
    var glass = glass
    let uniforms: [Float] = [16, 16, 0, 0, 0, 0]
    let rowOffsets: [Float] = [0, 0]
    encoder.setRenderPipelineState(renderer.glassPipelineState)
    encoder.setVertexBytes(&quad, length: MemoryLayout<GridMetalQuadInstance>.stride, index: 0)
    encoder.setVertexBytes(uniforms, length: uniforms.count * 4, index: 1)
    encoder.setVertexBytes(rowOffsets, length: rowOffsets.count * 4, index: 2)
    encoder.setFragmentBytes(&glass, length: MemoryLayout<GridMetalGlass>.stride, index: 0)
    encoder.setFragmentTexture(backdrop, index: 0)
    for _ in 0 ..< quads {
      encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
    }
    encoder.endEncoding()
    commandBuffer.commit()
    commandBuffer.waitUntilCompleted()

    target.getBytes(&pixels, bytesPerRow: size * 4, from: region, mipmapLevel: 0)
    return (0 ..< size).map { y in (0 ..< size).map { x in pixels[(y * size + x) * 4] } }
  }
}
