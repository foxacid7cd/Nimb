// SPDX-License-Identifier: MIT

import CoreGraphics
import Foundation
import ImageIO
import NimbCore
import NimbNeovim

public struct PlacedImage: Sendable, Equatable, Identifiable {
  public var id: Int
  public var image: CGImage
  public var placement: NimbImage.Placement

  public init(id: Int, image: CGImage, placement: NimbImage.Placement) {
    self.id = id
    self.image = image
    self.placement = placement
  }

  /// Decoded here and now, so that drawing it does not have to.
  static func decode(_ data: Data) -> CGImage? {
    let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
    return CGImageSourceCreateWithData(data as CFData, nil)
      .flatMap { CGImageSourceCreateImageAtIndex($0, 0, options) }
  }

  /// From the top left corner, sized as in Kitty: stretched to the cells given,
  /// in proportion when only one side is, and pixel for pixel without either.
  public func frame(cellSize: CGSize, backingScale: CGFloat) -> CGRect {
    let imageSize = CGSize(width: Double(image.width) / backingScale, height: Double(image.height) / backingScale)
    let width = placement.columnsCount.map { Double($0) * cellSize.width }
    let height = placement.rowsCount.map { Double($0) * cellSize.height }
    return .init(
      x: Double(placement.column) * cellSize.width,
      y: Double(placement.row) * cellSize.height,
      width: width ?? height.map { $0 * imageSize.width / imageSize.height } ?? imageSize.width,
      height: height ?? width.map { $0 * imageSize.height / imageSize.width } ?? imageSize.height,
    )
  }
}

public extension Actions {
  struct SetImage: Action {
    public var id: Int
    public var placement: NimbImage.Placement
    /// nil to leave the picture as it is.
    public var image: CGImage? = nil

    public init(id: Int, placement: NimbImage.Placement, image: CGImage? = nil) {
      self.id = id
      self.placement = placement
      self.image = image
    }

    public func apply(to state: inout State, handleError: @Sendable (Error) -> Void) -> State.Updates {
      guard let image = image ?? state.images[id]?.image else {
        return .init()
      }
      state.images[id] = .init(id: id, image: image, placement: placement)
      return .init(needFlush: true, isImagesUpdated: true)
    }
  }

  struct RemoveImage: Action {
    /// nil for all of them.
    public var id: Int? = nil

    public init(id: Int?) {
      self.id = id
    }

    public func apply(to state: inout State, handleError: @Sendable (Error) -> Void) -> State.Updates {
      let count = state.images.count
      if let id {
        state.images[id] = nil
      } else {
        state.images = [:]
      }
      return count == state.images.count ? .init() : .init(needFlush: true, isImagesUpdated: true)
    }
  }
}
