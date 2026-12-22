// SPDX-License-Identifier: MIT

import CoreGraphics
import NimbState
import QuartzCore

/// Groups floating windows into layers. Windows of one layer never overlap, so
/// they share one picture of what is behind them.
public struct GridFloatLayers: Equatable, Sendable {
  public enum Style: Equatable, Sendable {
    /// Frosted glass.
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
    /// The panel this one fills, as text does a separate border window, and
    /// looks like a part of.
    public var host: Int? = nil

    public init(index: Int, style: Style, host: Int? = nil) {
      self.index = index
      self.style = style
      self.host = host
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
      let host = style != .panel ? nil : layers.last?.first { item in
        item.style == .panel && item.host == nil && Self.fills(rect, frames[item.index].rect, cellSize: cellSize)
      }?.index
      let overlaps = layers.last?.contains { item in
        frames[item.index].rect.insetBy(dx: 0.5, dy: 0.5).intersects(rect)
      } ?? true
      if overlaps, host == nil {
        layers.append([])
      }
      layers[layers.count - 1].append(.init(index: index, style: style, host: host))
    }
  }

  private static func fills(_ rect: CGRect, _ host: CGRect, cellSize: CGSize) -> Bool {
    let widest = CGSize(width: cellSize.width * 1.5, height: cellSize.height * 1.5)
    return host.insetBy(dx: -0.5, dy: -0.5).contains(rect)
      && rect.minX - host.minX < widest.width && host.maxX - rect.maxX < widest.width
      && rect.minY - host.minY < widest.height && host.maxY - rect.maxY < widest.height
  }
}

/// Brings floating windows in as they open and out as they close.
public struct GridFloatAnimation: Sendable {
  private struct Closed {
    let id: Grid.ID
    let rect: CGRect
    let time: CFTimeInterval
    /// How far it had opened.
    let progress: Double
    var isShown: Bool
  }

  private static let openingDuration: CFTimeInterval = 0.15
  private static let closingDuration: CFTimeInterval = 0.12
  /// A window opening this soon where another closed replaces it, as a
  /// completion menu does on every key, and shows at once.
  private static let replacementLimit: CFTimeInterval = 0.25
  /// A picker opens empty and gets its list this much later at most.
  private static let fillingLimit: CFTimeInterval = 0.5

  private var frames = [Grid.ID: CGRect]()
  private var openedAt = [Grid.ID: CFTimeInterval]()
  /// When the windows that may still be filled opened.
  private var fillableSince = [Grid.ID: CFTimeInterval]()
  private var closed = [Closed]()

  public init() { }

  /// The first frame already counts as one refresh in.
  private static func remaining(since start: CFTimeInterval, at now: CFTimeInterval, of duration: CFTimeInterval) -> Double {
    max(0, 1 - (max(0, now - start) + 1.0 / 120) / duration)
  }

  /// `visible` are the floating windows this frame draws.
  public mutating func update(visible: [Grid.ID: CGRect], at now: CFTimeInterval, isAnimated: Bool) {
    closed.removeAll { now - $0.time > Self.replacementLimit }
    for (id, rect) in frames where visible[id] == nil {
      closed.append(.init(id: id, rect: rect, time: now, progress: progress(of: id, at: now), isShown: isAnimated))
      openedAt[id] = nil
      fillableSince[id] = nil
    }
    for (id, rect) in visible where frames[id] == nil {
      let replaced = closed.indices.filter { closed[$0].rect.intersects(rect) }
      for index in replaced {
        closed[index].isShown = false
      }
      if isAnimated, replaced.isEmpty {
        openedAt[id] = now
        fillableSince[id] = now
      }
    }
    openedAt = openedAt.filter { isAnimated && now - $0.value < Self.openingDuration }
    fillableSince = fillableSince.filter { isAnimated && now - $0.value < Self.fillingLimit }
    frames = visible
  }

  /// Brings in the first contents of a window that opened without them, once.
  public mutating func fill(_ id: Grid.ID, at now: CFTimeInterval) -> Bool {
    guard fillableSince.removeValue(forKey: id) != nil else {
      return false
    }
    openedAt[id] = now
    return true
  }

  /// From 0 as the window opens to 1 once it is there.
  public func progress(of id: Grid.ID, at now: CFTimeInterval) -> Double {
    guard let openedAt = openedAt[id] else {
      return 1
    }
    let remaining = Self.remaining(since: openedAt, at: now, of: Self.openingDuration)
    return 1 - remaining * remaining * remaining
  }

  /// The closed windows that still show, from 1 down to 0.
  public func closing(at now: CFTimeInterval) -> [Grid.ID: Double] {
    var closing = [Grid.ID: Double]()
    for window in closed where window.isShown {
      let remaining = Self.remaining(since: window.time, at: now, of: Self.closingDuration)
      if remaining > 0 {
        closing[window.id] = window.progress * remaining * remaining
      }
    }
    return closing
  }
}
