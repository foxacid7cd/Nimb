// SPDX-License-Identifier: MIT

import AppKit
import NimbNeovim
import NimbState

/// Shows the images of vim.ui.img over the grids, but under the floats that cover them.
final class ImagesView: NSView {
  private var imageLayers = [Int: CALayer]()

  init() {
    super.init(frame: .zero)
    wantsLayer = true
    layer!.masksToBounds = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  /// `cover` is what of this view hides an image.
  func show(
    _ images: [Int: PlacedImage],
    cellSize: CGSize,
    backingScale: CGFloat,
    cover: (NimbImage.Placement) -> [CGPath],
  ) {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    for (id, imageLayer) in imageLayers where images[id] == nil {
      imageLayer.removeFromSuperlayer()
      imageLayers[id] = nil
    }
    for (id, image) in images {
      let imageLayer = imageLayers[id] ?? CALayer()
      if imageLayers[id] == nil {
        imageLayers[id] = imageLayer
        layer!.addSublayer(imageLayer)
      }
      var frame = image.frame(cellSize: cellSize, backingScale: backingScale)
      frame.origin.y = bounds.height - frame.maxY
      imageLayer.contents = image.image
      imageLayer.frame = frame
      imageLayer.zPosition = CGFloat(image.placement.zIndex)
      imageLayer.mask = mask(of: frame, under: cover(image.placement))
    }
    CATransaction.commit()
  }

  private func mask(of frame: CGRect, under cover: [CGPath]) -> CALayer? {
    let cover = cover.filter { $0.boundingBox.intersects(frame) }
    guard !cover.isEmpty else {
      return nil
    }
    let mask = CAShapeLayer()
    mask.frame = .init(origin: .zero, size: frame.size)
    var origin = CGAffineTransform(translationX: -frame.minX, y: -frame.minY)
    mask.path = cover
      .reduce(CGPath(rect: frame, transform: nil)) { $0.subtracting($1) }
      .copy(using: &origin)
    return mask
  }
}
