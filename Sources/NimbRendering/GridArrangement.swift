// SPDX-License-Identifier: MIT

import CoreGraphics
import NimbCore
import NimbState

/// Where each shown grid goes in the window, back to front.
public struct GridArrangement: Sendable {
  public struct ArrangedGrid: Equatable, Sendable {
    public let id: Grid.ID
    /// On whole device pixels, origin at the bottom left.
    public let frame: CGRect
    /// nil unless it floats.
    public let floatKind: GridSurfaceState.FloatKind?
    public let messageSeparator: MessageSeparator?
  }

  /// The line above messages that scrolled over the windows.
  public struct MessageSeparator: Equatable, Sendable {
    public let character: String
    public let frame: CGRect
  }

  public private(set) var grids = [ArrangedGrid]()

  public var order: [Grid.ID] {
    grids.map(\.id)
  }

  public var floats: [Grid.ID: GridSurfaceState.FloatKind] {
    .init(uniqueKeysWithValues: grids.compactMap { grid in grid.floatKind.map { (grid.id, $0) } })
  }

  /// nil without the root grid to place the others on.
  public init?(state: State, rootGridID: Grid.ID = Grid.OuterID, backingScale: CGFloat) {
    guard let rootGrid = state.grids[rootGridID] else {
      return nil
    }
    let upsideDownTransform = CGAffineTransform(scaleX: 1, y: -1)
      .translatedBy(
        x: 0,
        y: -Double(rootGrid.rowsCount) * state.font.cellHeight,
      )
    state.walkingGridFrames(from: rootGridID) { id, frame, _ in
      let frame = frame.applying(upsideDownTransform).snappedToDevicePixels(scale: backingScale)
      var floatKind: GridSurfaceState.FloatKind? = nil
      var messageSeparator: MessageSeparator? = nil
      if case let .floating(window) = state.grids[id]?.associatedWindow {
        floatKind = window.id == .current && id > 0 ? .messages : .window
        messageSeparator = window.messageSeparator.map { character in
          .init(
            character: character,
            frame: CGRect(x: frame.minX, y: frame.maxY, width: frame.width, height: state.font.cellHeight)
              .snappedToDevicePixels(scale: backingScale),
          )
        }
      }
      grids.append(.init(id: id, frame: frame, floatKind: floatKind, messageSeparator: messageSeparator))
    }
  }
}

public extension CGRect {
  /// A grid view's frame is a multiple of the cell size, which is fractional,
  /// so its layer would land between device pixels and be resampled onto them.
  /// The top-left corner is what the glyphs are laid out from, so that is the
  /// corner rounded to the nearest pixel; the rest grows outwards.
  func snappedToDevicePixels(scale: CGFloat) -> CGRect {
    guard scale > 0 else {
      return self
    }
    let minX = (minX * scale).rounded() / scale
    let maxY = (maxY * scale).rounded() / scale
    let maxX = (maxX * scale).rounded(.up) / scale
    let minY = (minY * scale).rounded(.down) / scale
    return .init(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
  }
}
