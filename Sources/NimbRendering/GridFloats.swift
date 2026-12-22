// SPDX-License-Identifier: MIT

import CoreGraphics
import NimbState
import QuartzCore

/// Groups floating windows into layers. Windows of one layer never overlap, so
/// they share one picture of what is behind them and cast no shadow on each other.
public struct GridFloatLayers: Equatable, Sendable {
  public enum Style: Equatable, Sendable {
    /// A frosted card with a shadow.
    case panel
    /// Covers the whole surface or is a mere sliver: what is behind stays sharp.
    case sheet
    /// Drawn as any other grid.
    case plain
  }

  public struct Item: Equatable, Sendable {
    /// Into the frames the layers were made from.
    public var index: Int
    public var style: Style
    /// Fills the panel below it, as text does a separate border window, and
    /// looks like a part of it.
    public var isAttached = false

    public init(index: Int, style: Style, isAttached: Bool = false) {
      self.index = index
      self.style = style
      self.isAttached = isAttached
    }
  }

  public private(set) var layers = [[Item]]()

  /// `frames` go back to front.
  public init(frames: [(rect: CGRect, isPlain: Bool)], surfaceSize: CGSize, cellSize: CGSize) {
    for (index, frame) in frames.enumerated() {
      let rect = frame.rect
      let coversSurface = rect.width > surfaceSize.width - cellSize.width
        && rect.height > surfaceSize.height - cellSize.height * 2
      let style: Style =
        if frame.isPlain {
          .plain
        } else if coversSurface || rect.width < cellSize.width * 1.5 {
          .sheet
        } else {
          .panel
        }
      let isAttached = style == .panel && layers.last?.contains { item in
        item.style == .panel && Self.fills(rect, frames[item.index].rect, cellSize: cellSize)
      } == true
      let overlaps = layers.last?.contains { item in
        frames[item.index].rect.insetBy(dx: 0.5, dy: 0.5).intersects(rect)
      } ?? true
      if overlaps, !isAttached {
        layers.append([])
      }
      layers[layers.count - 1].append(.init(index: index, style: style, isAttached: isAttached))
    }
  }

  private static func fills(_ rect: CGRect, _ host: CGRect, cellSize: CGSize) -> Bool {
    let widest = CGSize(width: cellSize.width * 1.5, height: cellSize.height * 1.5)
    return host.insetBy(dx: -0.5, dy: -0.5).contains(rect)
      && rect.minX - host.minX < widest.width && host.maxX - rect.maxX < widest.width
      && rect.minY - host.minY < widest.height && host.maxY - rect.maxY < widest.height
  }
}

/// Fades floating windows in as they open.
public struct GridFloatAnimation: Sendable {
  private static let duration: CFTimeInterval = 0.12
  /// A window opening this soon where another closed replaces it, as a
  /// completion menu does on every key, and shows at once.
  private static let replacementLimit: CFTimeInterval = 0.25

  private var frames = [Grid.ID: CGRect]()
  private var openedAt = [Grid.ID: CFTimeInterval]()
  private var closed = [(rect: CGRect, time: CFTimeInterval)]()

  public var isRunning: Bool {
    !openedAt.isEmpty
  }

  public init() { }

  /// `visible` are the floating windows this frame draws.
  public mutating func update(visible: [Grid.ID: CGRect], at now: CFTimeInterval, isAnimated: Bool) {
    closed.removeAll { now - $0.time > Self.replacementLimit }
    for (id, rect) in frames where visible[id] == nil {
      closed.append((rect, now))
      openedAt[id] = nil
    }
    for (id, rect) in visible where frames[id] == nil {
      if isAnimated, !closed.contains(where: { $0.rect.intersects(rect) }) {
        openedAt[id] = now
      }
    }
    openedAt = openedAt.filter { isAnimated && now - $0.value < Self.duration }
    frames = visible
  }

  /// From 0 as the window opens to 1 once it is there.
  public func progress(of id: Grid.ID, at now: CFTimeInterval) -> Double {
    guard let openedAt = openedAt[id] else {
      return 1
    }
    // The first frame already shows a trace of it.
    let elapsed = min(1, (max(0, now - openedAt) + 1.0 / 120) / Self.duration)
    let remaining = 1 - elapsed
    return 1 - remaining * remaining * remaining
  }
}
