// SPDX-License-Identifier: MIT

import AppKit
import CoreText
import Metal
import NimbCore
import Synchronization

public final class GridMetalRenderer: @unchecked Sendable {
  public static let shared = GridMetalRenderer()

  private static let shaderSource = #"""
  #include <metal_stdlib>
  using namespace metal;

  struct QuadInstance {
    float2 origin;
    float2 size;
    float4 color;
    float rowSlot;
  };

  struct GlyphInstance {
    float2 origin;
    float2 size;
    float2 uvOrigin;
    float2 uvSize;
    float4 color;
    float rowSlot;
    float backgroundLuminance;
  };

  struct Uniforms {
    float2 viewportSize;
    float2 origin;
    float scrollOffset;
    // 0 draws a grid at rest, 1 its scrolling region, 2 the margins around it.
    float pass;
  };

  struct QuadOut {
    float4 position [[position]];
    float4 color;
  };

  struct GlyphOut {
    float4 position [[position]];
    float2 uv;
    float4 color;
    // Constant across the quad, so it is neither recomputed per fragment nor
    // interpolated across one.
    float gammaExponent [[flat]];
  };

  constant float2 quadCorners[4] = {
    float2(0.0, 0.0),
    float2(1.0, 0.0),
    float2(0.0, 1.0),
    float2(1.0, 1.0)
  };

  // A row's y offset for this pass. Hidden rows are left out of the pass.
  static float rowOffset(
    float rowSlot,
    constant float2 *rowOffsets,
    constant Uniforms &uniforms,
    thread bool &isHidden
  ) {
    float2 row = rowOffsets[uint(rowSlot)];
    float kind = row.y;
    isHidden = (uniforms.pass == 0.0 && kind == 2.0) || (uniforms.pass == 2.0 && kind != 0.0);
    return row.x + (uniforms.pass == 1.0 && kind != 0.0 ? uniforms.scrollOffset : 0.0);
  }

  constant float4 hiddenPosition = float4(2.0, 2.0, 0.0, 1.0);

  vertex QuadOut quadVertex(
    uint vertexID [[vertex_id]],
    uint instanceID [[instance_id]],
    constant QuadInstance *instances [[buffer(0)]],
    constant Uniforms &uniforms [[buffer(1)]],
    constant float2 *rowOffsets [[buffer(2)]]
  ) {
    QuadInstance instance = instances[instanceID];
    float2 corner = quadCorners[vertexID];
    bool isHidden;
    float2 origin = float2(
      instance.origin.x,
      instance.origin.y + rowOffset(instance.rowSlot, rowOffsets, uniforms, isHidden)
    );
    float2 point = uniforms.origin + origin + corner * instance.size;
    float2 ndc = float2(
      (point.x / uniforms.viewportSize.x) * 2.0 - 1.0,
      (point.y / uniforms.viewportSize.y) * 2.0 - 1.0
    );

    QuadOut out;
    out.position = isHidden ? hiddenPosition : float4(ndc, 0.0, 1.0);
    out.color = instance.color;
    return out;
  }

  fragment float4 quadFragment(QuadOut in [[stage_in]]) {
    return in.color;
  }

  vertex GlyphOut glyphVertex(
    uint vertexID [[vertex_id]],
    uint instanceID [[instance_id]],
    constant GlyphInstance *instances [[buffer(0)]],
    constant Uniforms &uniforms [[buffer(1)]],
    constant float2 *rowOffsets [[buffer(2)]]
  ) {
    GlyphInstance instance = instances[instanceID];
    float2 corner = quadCorners[vertexID];
    bool isHidden;
    float2 origin = float2(
      instance.origin.x,
      instance.origin.y + rowOffset(instance.rowSlot, rowOffsets, uniforms, isHidden)
    );
    float2 point = uniforms.origin + origin + corner * instance.size;
    float2 ndc = float2(
      (point.x / uniforms.viewportSize.x) * 2.0 - 1.0,
      (point.y / uniforms.viewportSize.y) * 2.0 - 1.0
    );

    GlyphOut out;
    out.position = isHidden ? hiddenPosition : float4(ndc, 0.0, 1.0);
    out.uv = instance.uvOrigin + float2(
      corner.x * instance.uvSize.x,
      corner.y * instance.uvSize.y
    );
    out.color = instance.color;
    float luminance = dot(instance.color.rgb, float3(0.2126, 0.7152, 0.0722));
    float contrast = luminance - instance.backgroundLuminance;
    out.gammaExponent = instance.backgroundLuminance < 0.0
      ? 1.0
      : 1.0 - 0.18 * abs(contrast) - 0.04 * contrast;
    return out;
  }

  static float4 glyphColor(
    GlyphOut in,
    texture2d<float> atlasTexture,
    sampler atlasSampler,
    uint isColor
  ) {
    float4 sample = atlasTexture.sample(atlasSampler, in.uv);
    if (isColor) {
      return sample * in.color.a;
    }
    float alpha = sample.r;
    alpha = powr(alpha, in.gammaExponent) * in.color.a;
    return float4(in.color.rgb * alpha, alpha);
  }

  fragment float4 glyphFragment(
    GlyphOut in [[stage_in]],
    texture2d<float> atlasTexture [[texture(0)]],
    sampler atlasSampler [[sampler(0)]],
    constant uint &isColor [[buffer(0)]]
  ) {
    return glyphColor(in, atlasTexture, atlasSampler, isColor);
  }

  // The animated cursor: the quadrilateral of its corners, in drawable pixels
  // with y down, wound so the inside is left of every edge.
  struct CursorShape {
    float2 corners[4];
    float4 color;
    float2 textureSize;
    float2 tail;
    float trailRadius;
  };

  struct CursorOut {
    float4 position [[position]];
  };

  // How much of the pixel at p the shape covers, from the distance to its
  // nearest edge, so a slanted edge comes out antialiased.
  static float cursorCoverage(float2 p, constant CursorShape &shape) {
    float distance = INFINITY;
    for (uint i = 0; i < 4; i++) {
      float2 a = shape.corners[i];
      float2 edge = shape.corners[(i + 1) % 4] - a;
      float edgeLength = length(edge);
      if (edgeLength > 0.001) {
        distance = min(distance, dot(p - a, float2(-edge.y, edge.x)) / edgeLength);
      }
    }
    return saturate(distance + 0.5);
  }

  // The cursor, and behind it a trail of even thickness from its centre back
  // to the tail, opaque for the first quarter, then fading out.
  static float cursorOpacity(float2 p, constant CursorShape &shape) {
    float2 center = (shape.corners[0] + shape.corners[1] + shape.corners[2] + shape.corners[3]) * 0.25;
    float2 axis = center - shape.tail;
    float axisLengthSquared = dot(axis, axis);
    float trail = 0.0;
    if (axisLengthSquared > 0.25 && shape.trailRadius > 0.0) {
      float along = saturate(dot(p - shape.tail, axis) / axisLengthSquared);
      float distance = length(p - shape.tail - axis * along);
      // Gone by the time the tail reaches the cursor, so it never shows past a thin one.
      float shortening = saturate((sqrt(axisLengthSquared) - shape.trailRadius) / (2.0 * shape.trailRadius));
      trail = saturate(shape.trailRadius - distance + 0.5) * saturate(along / 0.75) * shortening;
    }
    return max(cursorCoverage(p, shape), trail);
  }

  vertex CursorOut cursorVertex(
    uint vertexID [[vertex_id]],
    constant CursorShape &shape [[buffer(0)]]
  ) {
    float2 minimum = min(min(min(shape.corners[0], shape.corners[1]), min(shape.corners[2], shape.corners[3])), shape.tail - shape.trailRadius) - 1.0;
    float2 maximum = max(max(max(shape.corners[0], shape.corners[1]), max(shape.corners[2], shape.corners[3])), shape.tail + shape.trailRadius) + 1.0;
    float2 point = mix(minimum, maximum, quadCorners[vertexID]);
    CursorOut out;
    out.position = float4(
      point.x / shape.textureSize.x * 2.0 - 1.0,
      1.0 - point.y / shape.textureSize.y * 2.0,
      0.0,
      1.0
    );
    return out;
  }

  fragment float4 cursorFragment(
    CursorOut in [[stage_in]],
    constant CursorShape &shape [[buffer(0)]]
  ) {
    return float4(shape.color.rgb, shape.color.a * cursorOpacity(in.position.xy, shape));
  }

  // The text under the cursor, in its swapped colour, only where the shape is.
  fragment float4 cursorGlyphFragment(
    GlyphOut in [[stage_in]],
    texture2d<float> atlasTexture [[texture(0)]],
    sampler atlasSampler [[sampler(0)]],
    constant uint &isColor [[buffer(0)]],
    constant CursorShape &shape [[buffer(1)]]
  ) {
    return glyphColor(in, atlasTexture, atlasSampler, isColor) * cursorCoverage(in.position.xy, shape);
  }
  """#

  public let device: MTLDevice
  public let commandQueue: MTLCommandQueue
  public let quadPipelineState: MTLRenderPipelineState
  /// Quads that replace what is below instead of blending over it.
  public let fillPipelineState: MTLRenderPipelineState
  public let glyphPipelineState: MTLRenderPipelineState
  public let cursorPipelineState: MTLRenderPipelineState
  public let cursorGlyphPipelineState: MTLRenderPipelineState
  public let glyphSamplerState: MTLSamplerState

  private let glyphAtlases = Mutex<[Int: GridMetalGlyphAtlas]>([:])

  public init?(device: MTLDevice? = MTLCreateSystemDefaultDevice()) {
    guard
      let device,
      let commandQueue = device.makeCommandQueue()
    else {
      return nil
    }

    let library: MTLLibrary
    do {
      library = try device.makeLibrary(source: Self.shaderSource, options: nil)
    } catch {
      logger.error("Metal shader compilation failed: \(error.localizedDescription)")
      return nil
    }

    guard
      let quadVertex = library.makeFunction(name: "quadVertex"),
      let quadFragment = library.makeFunction(name: "quadFragment"),
      let glyphVertex = library.makeFunction(name: "glyphVertex"),
      let glyphFragment = library.makeFunction(name: "glyphFragment"),
      let cursorVertex = library.makeFunction(name: "cursorVertex"),
      let cursorFragment = library.makeFunction(name: "cursorFragment"),
      let cursorGlyphFragment = library.makeFunction(name: "cursorGlyphFragment")
    else {
      logger.error("Metal shader entry points missing")
      return nil
    }

    let quadPipelineState: MTLRenderPipelineState
    do {
      quadPipelineState = try Self.makePipelineState(
        device: device,
        vertexFunction: quadVertex,
        fragmentFunction: quadFragment,
      )
    } catch {
      logger.error("Metal quad pipeline creation failed: \(error.localizedDescription)")
      return nil
    }

    let fillPipelineState: MTLRenderPipelineState
    do {
      fillPipelineState = try Self.makePipelineState(
        device: device,
        vertexFunction: quadVertex,
        fragmentFunction: quadFragment,
        isBlendingEnabled: false,
      )
    } catch {
      logger.error("Metal fill pipeline creation failed: \(error.localizedDescription)")
      return nil
    }

    let glyphPipelineState: MTLRenderPipelineState
    do {
      glyphPipelineState = try Self.makePipelineState(
        device: device,
        vertexFunction: glyphVertex,
        fragmentFunction: glyphFragment,
        premultiplied: true,
      )
    } catch {
      logger.error("Metal glyph pipeline creation failed: \(error.localizedDescription)")
      return nil
    }

    let cursorPipelineState: MTLRenderPipelineState
    let cursorGlyphPipelineState: MTLRenderPipelineState
    do {
      cursorPipelineState = try Self.makePipelineState(
        device: device,
        vertexFunction: cursorVertex,
        fragmentFunction: cursorFragment,
      )
      cursorGlyphPipelineState = try Self.makePipelineState(
        device: device,
        vertexFunction: glyphVertex,
        fragmentFunction: cursorGlyphFragment,
        premultiplied: true,
      )
    } catch {
      logger.error("Metal cursor pipeline creation failed: \(error.localizedDescription)")
      return nil
    }

    let samplerDescriptor = MTLSamplerDescriptor()
    // One texel per pixel, so there is nothing to interpolate between: linear
    // filtering could only soften a glyph that is off by a rounding error.
    samplerDescriptor.minFilter = .nearest
    samplerDescriptor.magFilter = .nearest
    samplerDescriptor.sAddressMode = .clampToEdge
    samplerDescriptor.tAddressMode = .clampToEdge

    guard let glyphSamplerState = device.makeSamplerState(descriptor: samplerDescriptor) else {
      logger.error("Metal sampler creation failed")
      return nil
    }

    self.device = device
    self.commandQueue = commandQueue
    self.quadPipelineState = quadPipelineState
    self.fillPipelineState = fillPipelineState
    self.glyphPipelineState = glyphPipelineState
    self.cursorPipelineState = cursorPipelineState
    self.cursorGlyphPipelineState = cursorGlyphPipelineState
    self.glyphSamplerState = glyphSamplerState
  }

  private static func makePipelineState(
    device: MTLDevice,
    vertexFunction: MTLFunction,
    fragmentFunction: MTLFunction,
    premultiplied: Bool = false,
    isBlendingEnabled: Bool = true,
  ) throws
  -> MTLRenderPipelineState {
    let descriptor = MTLRenderPipelineDescriptor()
    descriptor.vertexFunction = vertexFunction
    descriptor.fragmentFunction = fragmentFunction
    descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
    descriptor.colorAttachments[0].isBlendingEnabled = isBlendingEnabled
    descriptor.colorAttachments[0].rgbBlendOperation = .add
    descriptor.colorAttachments[0].alphaBlendOperation = .add
    descriptor.colorAttachments[0].sourceRGBBlendFactor = premultiplied ? .one : .sourceAlpha
    descriptor.colorAttachments[0].sourceAlphaBlendFactor = premultiplied ? .one : .sourceAlpha
    descriptor.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
    descriptor.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha
    return try device.makeRenderPipelineState(descriptor: descriptor)
  }

  /// The atlas for `scale`, created on first use. The atlas itself is not
  /// synchronised, so the lock guards only the lookup; callers are serialised.
  func glyphAtlas(scale: CGFloat) -> GridMetalGlyphAtlas {
    // Quantised so float noise in backingScaleFactor cannot mint a second
    // 16MB atlas for what is really the same scale.
    let key = Int((max(scale, 1) * 1000).rounded())

    return glyphAtlases.withLock { atlases in
      if let existing = atlases[key] {
        return existing
      }
      let atlas = GridMetalGlyphAtlas(renderer: self, scale: scale)
      atlases[key] = atlas
      return atlas
    }
  }
}
