// SPDX-License-Identifier: MIT

import CoreGraphics
import NimbState
import QuartzCore

/// Everything the surface draws at once.
public struct GridSurfaceFrame: Sendable {
  public struct DrawnGrid: Sendable {
    public let id: Grid.ID
    public let metalFrame: GridPreparedMetalFrame
    public let frame: CGRect
    /// Set until the grid's first frame has been signalled.
    public internal(set) var firstFrameGeneration: Int? = nil
    public internal(set) var scrollOffset: CGFloat
    /// How far to smear the scrolling rows, or 0.
    public internal(set) var blurTravel: CGFloat

    public var isBlurred: Bool {
      blurTravel > 0 && scrollOffset != 0 && metalFrame.scrollRegion != nil
    }

    /// The grid as it last looked, for after it is gone.
    var still: Self {
      var still = self
      still.firstFrameGeneration = nil
      still.scrollOffset = 0
      still.blurTravel = 0
      return still
    }
  }

  public struct DrawnFloat: Sendable {
    public let grid: DrawnGrid
    public let style: GridFloatLayers.Style
    public let isAttached: Bool
    /// How much of it there is, up to 1, while it opens or closes.
    public let progress: Double
    public let isClosing: Bool
    public let isTranslucent: Bool

    /// The command line and messages, set apart by their shape.
    public var isCard: Bool {
      [Grid.CommandLineID, Grid.MessagesID].contains(grid.id) && style == .panel
    }
  }

  public struct DrawnCursor: Sendable {
    public let grid: DrawnGrid
    /// Bottom left, bottom right, top right and top left, in the surface's
    /// points, origin at the bottom left.
    public let corners: [SIMD2<Double>]
    public let color: SIMD4<Float>
    /// Where its trail ends, and how thick the trail is, in the same points.
    public let tail: SIMD2<Double>
    public let effectRadius: Double
    /// Mid-scroll, the offset it rides along with its text, and the scrolling
    /// rows it stays inside.
    public let scrollOffset: CGFloat
    public let scrollClip: CGRect?
    public let shader: CursorShader
    public let shaderTime: Float
  }

  /// Back to front.
  public var grids: [DrawnGrid]
  /// Floating windows above them, back to front. Empty when none needs an effect.
  public var layers = [[DrawnFloat]]()
  public internal(set) var cursor: DrawnCursor? = nil
  public internal(set) var redrawReceivedAt: CFTimeInterval? = nil

  public var allGrids: [DrawnGrid] {
    grids + layers.joined().map(\.grid)
  }

  /// Of the grids whose first frame has not been signalled yet.
  public var firstFrames: [(id: Grid.ID, generation: Int)] {
    allGrids.compactMap { grid in grid.firstFrameGeneration.map { (grid.id, $0) } }
  }
}
