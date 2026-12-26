// SPDX-License-Identifier: MIT

import AppKit
import NimbState

/// Shows the images of vim.ui.img over the grids.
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

  func show(_ images: [Int: PlacedImage], cellSize: CGSize, backingScale: CGFloat) {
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
    }
    CATransaction.commit()
  }
}
