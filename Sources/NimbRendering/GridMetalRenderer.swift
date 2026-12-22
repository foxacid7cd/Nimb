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
  constant float cursorTrailOpacity = 0.82;
  constant float cometGlowReach = 4.0;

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

  enum class CursorShader : uint {
    glide = 0,
    warp = 1,
    comet = 2,
    blaze = 3,
    rainbow = 4,
  };

  // The animated cursor's corners, in drawable pixels, wound so the inside is left of each edge.
  struct CursorShape {
    float2 corners[4];
    float4 color;
    float2 textureSize;
    float2 tail;
    float2 trailAxis;
    float effectRadius;
    float trailHalfWidth;
    CursorShader shader;
    float time;
  };

  struct CursorOut {
    float4 position [[position]];
    float3 trailJoin [[flat]];
    float2 leftNormal [[flat]];
    float2 rightNormal [[flat]];
    float tailRadius [[flat]];
    float trailVisibility [[flat]];
  };

  static float cursorEdgeDistance(float2 p, constant CursorShape &shape) {
    float distance = INFINITY;
    for (uint i = 0; i < 4; i++) {
      float2 a = shape.corners[i];
      float2 edge = shape.corners[(i + 1) % 4] - a;
      float edgeLength = length(edge);
      if (edgeLength > 0.001) {
        distance = min(distance, dot(p - a, float2(-edge.y, edge.x)) / edgeLength);
      }
    }
    return distance;
  }

  static float cometHeadDistance(float2 p, constant CursorShape &shape) {
    float2 center = shape.tail + shape.trailAxis;
    float2 halfSize = float2(0.0);
    for (uint i = 0; i < 4; i++) {
      halfSize = max(halfSize, abs(shape.corners[i] - center));
    }
    float rounding = 0.35 * min(halfSize.x, halfSize.y);
    float2 scale = 1.0 - rounding / max(halfSize, 0.001);
    float squaredDistance = INFINITY;
    for (uint i = 0; i < 4; i++) {
      float2 a = (shape.corners[i] - center) * scale;
      float2 edge = (shape.corners[(i + 1) % 4] - shape.corners[i]) * scale;
      float edgeLengthSquared = dot(edge, edge);
      if (edgeLengthSquared > 0.000001) {
        float2 offset = p - center - a;
        float along = saturate(dot(offset, edge) / edgeLengthSquared);
        offset -= edge * along;
        squaredDistance = min(squaredDistance, dot(offset, offset));
      }
    }
    return sqrt(squaredDistance) - rounding;
  }

  static float3 hueColor(float hue) {
    float3 channels = abs(fract(float3(hue) + float3(0.0, 2.0 / 3.0, 1.0 / 3.0)) * 6.0 - 3.0);
    return clamp(channels - 1.0, 0.0, 1.0);
  }

  static float cometGlow(float distance, float radius) {
    float outside = max(distance, 0.0) / radius;
    return 0.55 * exp(-(outside * outside) / 5.0) * (1.0 - smoothstep(3.0, cometGlowReach, outside));
  }

  static float3 cursorRearFace(constant CursorShape &shape, float2 direction) {
    float2 center = shape.tail + shape.trailAxis;
    float rearDepth = INFINITY;
    float2 rearNormal = direction;
    for (uint i = 0; i < 4; i++) {
      float2 a = shape.corners[i];
      float2 edge = shape.corners[(i + 1) % 4] - a;
      float2 normal = float2(-edge.y, edge.x);
      float alignment = dot(direction, normal);
      if (alignment > 0.0001) {
        float depth = dot(center - a, normal) / alignment;
        if (depth < rearDepth) {
          rearDepth = depth;
          rearNormal = normalize(normal);
        }
      }
    }
    return float3(rearNormal, rearDepth);
  }

  // The normal of the line that touches the tail's circle and the cursor on one side of the trail.
  static float2 cursorTangentNormal(constant CursorShape &shape, float radius, float side) {
    float2 best = float2(0.0);
    float smallestOverhang = INFINITY;
    for (uint i = 0; i < 4; i++) {
      float2 corner = shape.corners[i] - shape.tail;
      float cornerDistance = length(corner);
      if (cornerDistance <= radius) {
        continue;
      }
      float2 direction = corner / cornerDistance;
      float cosine = radius / cornerDistance;
      float2 normal = direction * cosine
        + side * float2(-direction.y, direction.x) * sqrt(1.0 - cosine * cosine);
      float overhang = 0.0;
      for (uint j = 0; j < 4; j++) {
        overhang = max(overhang, dot(shape.corners[j] - shape.corners[i], normal));
      }
      if (overhang < smallestOverhang) {
        smallestOverhang = overhang;
        best = normal;
      }
    }
    return best;
  }

  // Distance to the convex hull of the cursor and the tail's circle.
  static float cursorTrailDistance(float2 p, CursorOut in, constant CursorShape &shape) {
    float2 offset = p - shape.tail;
    float distance = max(dot(offset, in.leftNormal), dot(offset, in.rightNormal)) - in.tailRadius;
    float2x2 leftCap = float2x2(in.leftNormal, offset);
    float2x2 rightCap = float2x2(offset, in.rightNormal);
    if (determinant(leftCap) >= 0.0 && determinant(rightCap) >= 0.0) {
      distance = max(distance, length(offset) - in.tailRadius);
    }
    for (uint i = 0; i < 4; i++) {
      float2 a = shape.corners[i];
      float2 edge = shape.corners[(i + 1) % 4] - a;
      float edgeLength = length(edge);
      if (edgeLength > 0.001) {
        float2 normal = float2(edge.y, -edge.x) / edgeLength;
        if (dot(shape.tail - a, normal) + in.tailRadius <= 0.0) {
          distance = max(distance, dot(p - a, normal));
        }
      }
    }
    return distance;
  }

  vertex CursorOut cursorVertex(
    uint vertexID [[vertex_id]],
    constant CursorShape &shape [[buffer(0)]]
  ) {
    float axisLength = length(shape.trailAxis);
    float2 direction = axisLength > 0.0 ? shape.trailAxis / axisLength : float2(1.0, 0.0);
    float2x2 basis = float2x2(direction, float2(-direction.y, direction.x));
    float2x2 inverseBasis = transpose(basis);
    float2 origin = shape.corners[0];
    float2 minimum = float2(0.0);
    float2 maximum = float2(0.0);
    for (uint i = 1; i < 4; i++) {
      float2 corner = inverseBasis * (shape.corners[i] - origin);
      minimum = min(minimum, corner);
      maximum = max(maximum, corner);
    }
    float trailHalfWidth = shape.trailHalfWidth;
    float tailRadius = min(shape.effectRadius, trailHalfWidth);
    float trailVisibility = 0.0;
    float3 trailJoin = float3(0.0);
    bool comet = shape.shader == CursorShader::comet;
    if (trailHalfWidth > 0.0) {
      float3 rearFace = cursorRearFace(shape, direction);
      float visibleLength = max(0.0, axisLength - rearFace.z);
      float minimumLength = comet ? max(1.0, trailHalfWidth * 0.45) : max(0.5, trailHalfWidth * 0.4);
      float fadeLength = comet
        ? max(3.0, max(shape.effectRadius * 2.0, trailHalfWidth))
        : max(1.0, trailHalfWidth * 0.75);
      float motion = saturate((visibleLength - minimumLength) / fadeLength);
      trailVisibility = motion * motion * motion * (motion * (motion * 6.0 - 15.0) + 10.0);
      trailJoin = float3(rearFace.xy, visibleLength * dot(direction, rearFace.xy));
    }
    if (trailVisibility > 0.0) {
      float2 tail = inverseBasis * (shape.tail - origin);
      minimum = min(minimum, tail - tailRadius);
      maximum = max(maximum, tail + tailRadius);
    }
    float glow = comet && trailVisibility > 0.0 ? shape.effectRadius * cometGlowReach : 0.0;
    float padding = 1.0 + glow;
    float2 point = origin + basis * mix(minimum - padding, maximum + padding, quadCorners[vertexID]);
    CursorOut out;
    out.trailJoin = trailJoin;
    out.leftNormal = cursorTangentNormal(shape, tailRadius, 1.0);
    out.rightNormal = cursorTangentNormal(shape, tailRadius, -1.0);
    out.tailRadius = tailRadius;
    out.trailVisibility = trailVisibility;
    out.position = float4(
      point.x / shape.textureSize.x * 2.0 - 1.0,
      1.0 - point.y / shape.textureSize.y * 2.0,
      0.0,
      1.0
    );
    return out;
  }

  static float4 cursorEffect(CursorOut in, constant CursorShape &shape) {
    float2 p = in.position.xy;
    float edgeDistance = cursorEdgeDistance(p, shape);
    float cursorAlpha = saturate(edgeDistance + 0.5) * shape.color.a;
    if (cursorAlpha >= 1.0 || in.trailVisibility <= 0.0) {
      return float4(shape.color.rgb * cursorAlpha, cursorAlpha);
    }

    float2 axis = shape.trailAxis;
    float lengthSquared = dot(axis, axis);
    float2 offset = p - shape.tail;
    float along = saturate(dot(offset, axis) / lengthSquared);
    float radius = shape.effectRadius;
    float distance = length(offset - axis * along);
    float trailDistance = cursorTrailDistance(p, in, shape);
    float body = saturate(0.5 - trailDistance);
    float joinDistance = dot(offset, in.trailJoin.xy) - in.trailJoin.z;
    float trailAlpha = body * (0.35 + 0.65 * smoothstep(0.0, 0.75, along));
    float3 trailColor = shape.color.rgb;
    float headGlow = 0.0;
    float trailGlow = 0.0;
    if (shape.shader == CursorShader::warp) {
      float fade = 0.35 + 0.65 * smoothstep(0.0, 0.25, along);
      trailAlpha = body * fade;
    } else if (shape.shader == CursorShader::comet) {
      float fade = 0.25 + 0.75 * smoothstep(0.0, 0.85, along);
      float core = 1.0 - smoothstep(-0.4 * radius, 0.5, trailDistance);
      float headRadius = radius * 0.84;
      float trailGlowRadius = mix(radius, headRadius, smoothstep(0.55, 1.0, along));
      float glowJoin = 1.0 - smoothstep(0.0, max(1.0, radius), joinDistance);
      trailAlpha = 0.5 * core * fade;
      trailGlow = 0.75 * cometGlow(trailDistance, trailGlowRadius) * fade * glowJoin;
      trailColor = mix(shape.color.rgb, float3(1.0), 0.25 * core);
      if (edgeDistance > -headRadius * cometGlowReach) {
        float headDistance = edgeDistance < 0.0 ? cometHeadDistance(p, shape) : 0.0;
        headGlow = cometGlow(headDistance, headRadius);
      }
    } else if (shape.shader == CursorShader::blaze) {
      float fade = 0.35 + 0.65 * smoothstep(0.0, 0.75, along);
      float edge = min(radius * 0.3, 3.0);
      float inner = saturate(0.5 - trailDistance - edge) * fade;
      trailColor = mix(shape.color.rgb * 0.6, shape.color.rgb, saturate(inner / max(trailAlpha, 0.001)));
    } else if (shape.shader == CursorShader::rainbow) {
      float fade = 0.3 + 0.7 * smoothstep(0.0, 0.35, along);
      float radial = distance / max(radius, 1.0);
      float hue = fract(along * 1.3 + shape.time * 0.35 + sin(radial * 5.0 - shape.time * 2.0) * 0.06);
      float pulse = 0.5 + 0.5 * sin(shape.time * 3.0 + along * 8.0);
      trailColor = mix(hueColor(hue), float3(1.0), 0.15 * (1.0 - saturate(radial)) * pulse);
      trailAlpha = body * fade * (0.82 + 0.18 * pulse);
    }

    float opacity = in.trailVisibility * shape.color.a * cursorTrailOpacity;
    trailAlpha = (trailAlpha + trailGlow) * opacity;
    float visibleTrailAlpha = max(trailAlpha - cursorAlpha, 0.0);
    float visibleHeadGlow = max(headGlow * opacity - trailAlpha, 0.0) * (1.0 - cursorAlpha);
    return float4(
      shape.color.rgb * (cursorAlpha + visibleHeadGlow) + trailColor * visibleTrailAlpha,
      cursorAlpha + visibleTrailAlpha + visibleHeadGlow
    );
  }

  fragment float4 cursorFragment(
    CursorOut in [[stage_in]],
    constant CursorShape &shape [[buffer(0)]]
  ) {
    return cursorEffect(in, shape);
  }

  // The text under the cursor, in its swapped colour, only where the shape is.
  fragment float4 cursorGlyphFragment(
    GlyphOut in [[stage_in]],
    texture2d<float> atlasTexture [[texture(0)]],
    sampler atlasSampler [[sampler(0)]],
    constant uint &isColor [[buffer(0)]],
    constant CursorShape &shape [[buffer(1)]]
  ) {
    return glyphColor(in, atlasTexture, atlasSampler, isColor) * saturate(cursorEdgeDistance(in.position.xy, shape) + 0.5);
  }

  struct MotionBlur {
    // The rows that move, top and bottom, and how far they do, in pixels.
    float top;
    float bottom;
    float travel;
  };

  // Averages what passed by along the way, weighted toward where the text is.
  fragment float4 motionBlurFragment(
    QuadOut in [[stage_in]],
    texture2d<float> source [[texture(0)]],
    constant MotionBlur &blur [[buffer(0)]]
  ) {
    constexpr sampler sourceSampler(coord::pixel, filter::linear, address::clamp_to_edge);
    float2 p = in.position.xy;
    float reach = 0.5 * blur.travel + 1.0;
    float4 color = source.sample(sourceSampler, p);
    float totalWeight = 1.0;
    // Each sample falls between two pixels and takes in both, so none is
    // skipped until the smear is long enough to hide it.
    float spacing = max(2.0, reach / 32.0);
    for (float offset = 0.5 * spacing + 0.5; offset < reach; offset += spacing) {
      float weight = spacing * (1.0 - offset / reach);
      for (float y : { p.y - offset, p.y + offset }) {
        if (y >= blur.top + 0.5 && y <= blur.bottom - 0.5) {
          color += source.sample(sourceSampler, float2(p.x, y)) * weight;
          totalWeight += weight;
        }
      }
    }
    return color / totalWeight;
  }

  vertex float4 screenVertex(uint vertexID [[vertex_id]]) {
    return float4(quadCorners[vertexID] * 2.0 - 1.0, 0.0, 1.0);
  }

  fragment float4 copyFragment(float4 position [[position]], texture2d<float> source [[texture(0)]]) {
    return source.read(uint2(position.xy));
  }

  constexpr sampler backdropSampler(coord::pixel, filter::linear, address::clamp_to_edge);

  // A quarter of the size: each sample takes in four of the sixteen pixels.
  // More saturated, since blurring text into its background washes colours out.
  fragment float4 backdropShrinkFragment(float4 position [[position]], texture2d<float> source [[texture(0)]]) {
    float2 p = position.xy * 4.0;
    float4 color = 0.25 * (
      source.sample(backdropSampler, p + float2(-1.0, -1.0)) + source.sample(backdropSampler, p + float2(1.0, -1.0)) +
      source.sample(backdropSampler, p + float2(-1.0, 1.0)) + source.sample(backdropSampler, p + float2(1.0, 1.0))
    );
    float luminance = dot(color.rgb, float3(0.2126, 0.7152, 0.0722));
    return float4(saturate(mix(float3(luminance), color.rgb, 1.8)), color.a);
  }

  // One direction of a Gaussian blur; `spread` is its deviation along each axis.
  static float4 blurred(float2 p, texture2d<float> source, float2 spread) {
    float deviation = max(spread.x, spread.y);
    if (deviation < 0.25) {
      return source.sample(backdropSampler, p);
    }
    float2 direction = spread / deviation;
    int reach = int(ceil(deviation * 2.5));
    float4 color = float4(0.0);
    float totalWeight = 0.0;
    for (int i = -reach; i <= reach; i++) {
      float weight = exp(-0.5 * float(i * i) / (deviation * deviation));
      color += source.sample(backdropSampler, p + direction * float(i)) * weight;
      totalWeight += weight;
    }
    return color / totalWeight;
  }

  fragment float4 backdropBlurFragment(
    float4 position [[position]],
    texture2d<float> source [[texture(0)]],
    constant float2 &spread [[buffer(0)]]
  ) {
    return blurred(position.xy, source, spread);
  }

  struct Glass {
    float tint;
    float backdropScale;
  };

  // A background colour over the backdrop.
  fragment float4 glassFragment(
    QuadOut in [[stage_in]],
    texture2d<float> backdrop [[texture(0)]],
    constant Glass &glass [[buffer(0)]]
  ) {
    float3 behind = backdrop.sample(backdropSampler, in.position.xy * glass.backdropScale).rgb;
    return float4(mix(behind, in.color.rgb, in.color.a * glass.tint), 1.0);
  }

  struct Card {
    float4 rect;
    float4 borderColor;
    float cornerRadius;
    float borderWidth;
    float shadowDeviation;
    float shadowOffset;
    float shadowOpacity;
    float blurDeviation;
    float opacity;
  };

  static float4 gaussianIntegral(float4 x) {
    float4 a = abs(x);
    float4 b = 1.0 + (0.278393 + (0.230389 + 0.078108 * a * a) * a) * a;
    b *= b;
    return 0.5 + 0.5 * (sign(x) - sign(x) / (b * b));
  }

  // A window cut to a rounded shape, with a border inside its edge and a shadow
  // outside. `source` is blurred across already, and gets blurred down here.
  fragment float4 cardFragment(
    float4 position [[position]],
    texture2d<float> source [[texture(0)]],
    constant Card &card [[buffer(0)]]
  ) {
    float2 p = position.xy;
    float2 halfSize = 0.5 * (card.rect.zw - card.rect.xy);
    float2 q = abs(p - card.rect.xy - halfSize) - halfSize + card.cornerRadius;
    float distance = length(max(q, 0.0)) + min(max(q.x, q.y), 0.0) - card.cornerRadius;
    float coverage = saturate(0.5 - distance);
    float3 color = float3(0.0);
    if (coverage > 0.0) {
      color = blurred(p, source, float2(0.0, card.blurDeviation)).rgb;
      color = mix(color, card.borderColor.rgb, card.borderColor.a * saturate(distance + card.borderWidth + 0.5));
    }
    p.y -= card.shadowOffset;
    float4 edges = float4(p - card.rect.xy, p - card.rect.zw) * (M_SQRT1_2_F / card.shadowDeviation);
    float4 integral = gaussianIntegral(edges);
    float shadow = (integral.x - integral.z) * (integral.y - integral.w) * card.shadowOpacity;
    return float4(color * coverage, mix(shadow, 1.0, coverage)) * card.opacity;
  }

  // A copy that lets through what is there.
  fragment float4 fadeFragment(
    float4 position [[position]],
    texture2d<float> source [[texture(0)]],
    constant float &opacity [[buffer(0)]]
  ) {
    return float4(source.read(uint2(position.xy)).rgb, 1.0) * opacity;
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
  /// Draws rows of a rendered scene smeared along the way they move.
  public let motionBlurPipelineState: MTLRenderPipelineState
  /// These three cover the whole target: a copy, a copy at a quarter of the
  /// size, and one direction of a blur.
  public let copyPipelineState: MTLRenderPipelineState
  public let backdropShrinkPipelineState: MTLRenderPipelineState
  public let backdropBlurPipelineState: MTLRenderPipelineState
  /// Backgrounds of a floating window, over the blurred backdrop.
  public let glassPipelineState: MTLRenderPipelineState
  /// A floating window that is opening or closing.
  public let fadePipelineState: MTLRenderPipelineState
  /// The command line, with its rounded shape, border and shadow.
  public let cardPipelineState: MTLRenderPipelineState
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
      let cursorGlyphFragment = library.makeFunction(name: "cursorGlyphFragment"),
      let motionBlurFragment = library.makeFunction(name: "motionBlurFragment"),
      let screenVertex = library.makeFunction(name: "screenVertex"),
      let copyFragment = library.makeFunction(name: "copyFragment"),
      let backdropShrinkFragment = library.makeFunction(name: "backdropShrinkFragment"),
      let backdropBlurFragment = library.makeFunction(name: "backdropBlurFragment"),
      let glassFragment = library.makeFunction(name: "glassFragment"),
      let fadeFragment = library.makeFunction(name: "fadeFragment"),
      let cardFragment = library.makeFunction(name: "cardFragment")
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
        premultiplied: true,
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

    let motionBlurPipelineState: MTLRenderPipelineState
    do {
      motionBlurPipelineState = try Self.makePipelineState(
        device: device,
        vertexFunction: quadVertex,
        fragmentFunction: motionBlurFragment,
        isBlendingEnabled: false,
      )
    } catch {
      logger.error("Metal motion blur pipeline creation failed: \(error.localizedDescription)")
      return nil
    }

    do {
      copyPipelineState = try Self.makePipelineState(
        device: device,
        vertexFunction: screenVertex,
        fragmentFunction: copyFragment,
        isBlendingEnabled: false,
      )
      backdropShrinkPipelineState = try Self.makePipelineState(
        device: device,
        vertexFunction: screenVertex,
        fragmentFunction: backdropShrinkFragment,
        isBlendingEnabled: false,
      )
      backdropBlurPipelineState = try Self.makePipelineState(
        device: device,
        vertexFunction: screenVertex,
        fragmentFunction: backdropBlurFragment,
        isBlendingEnabled: false,
      )
      glassPipelineState = try Self.makePipelineState(
        device: device,
        vertexFunction: quadVertex,
        fragmentFunction: glassFragment,
        isBlendingEnabled: false,
      )
      fadePipelineState = try Self.makePipelineState(
        device: device,
        vertexFunction: screenVertex,
        fragmentFunction: fadeFragment,
        premultiplied: true,
      )
      cardPipelineState = try Self.makePipelineState(
        device: device,
        vertexFunction: screenVertex,
        fragmentFunction: cardFragment,
        premultiplied: true,
      )
    } catch {
      logger.error("Metal floating window pipeline creation failed: \(error.localizedDescription)")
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
    self.motionBlurPipelineState = motionBlurPipelineState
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
