// SPDX-License-Identifier: MIT

import AppKit
import NimbCore
import NimbState

/// Fills around the outer grid what a status line goes on with.
final class OuterGridMarginsView: NSView {
  private struct Fill: Equatable {
    var frame: CGRect
    var color: Color
  }

  var margins: OuterGridMargins? = nil

  private var fills = [Fill]()

  init() {
    super.init(frame: .zero)
    wantsLayer = true
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func hitTest(_: NSPoint) -> NSView? {
    nil
  }

  /// `gridFrame` is in this view's coordinates.
  func update(gridFrame: CGRect, gridSize: IntegerSize, cellSize: CGSize) {
    let scale = window?.backingScaleFactor ?? 1
    func snapped(_ value: CGFloat) -> CGFloat {
      (value * scale).rounded() / scale
    }
    func rows(_ range: Range<Int>, minX: CGFloat, maxX: CGFloat) -> CGRect {
      let maxY = snapped(gridFrame.maxY - CGFloat(range.lowerBound) * cellSize.height)
      let minY = range.upperBound == gridSize.rowsCount
        ? bounds.minY
        : snapped(gridFrame.maxY - CGFloat(range.upperBound) * cellSize.height)
      return .init(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
    func column(_ index: Int) -> CGFloat {
      snapped(gridFrame.minX + CGFloat(index) * cellSize.width)
    }

    var fills = [Fill]()
    if let margins {
      let gridMaxX = gridFrame.minX + CGFloat(gridSize.columnsCount) * cellSize.width
      // Over the pixel the last column only partly covers.
      let rightMinX = (gridMaxX * scale).rounded(.down) / scale
      fills += margins.left.map { .init(frame: rows($0.range, minX: bounds.minX, maxX: gridFrame.minX), color: $0.color) }
      fills += margins.right.map { .init(frame: rows($0.range, minX: rightMinX, maxX: bounds.maxX), color: $0.color) }
      fills += margins.bottom.map { band in
        let minX = column(band.range.lowerBound)
        let maxX = band.range.upperBound == gridSize.columnsCount ? rightMinX : column(band.range.upperBound)
        return .init(
          frame: .init(x: minX, y: bounds.minY, width: maxX - minX, height: gridFrame.minY - bounds.minY),
          color: band.color,
        )
      }
      fills.removeAll { $0.frame.width <= 0 || $0.frame.height <= 0 }
    }
    guard fills != self.fills else {
      return
    }
    self.fills = fills

    CATransaction.begin()
    CATransaction.setDisableActions(true)
    var layers = layer!.sublayers ?? []
    while layers.count > fills.count {
      layers.removeLast().removeFromSuperlayer()
    }
    while layers.count < fills.count {
      let sublayer = CALayer()
      layer!.addSublayer(sublayer)
      layers.append(sublayer)
    }
    for (sublayer, fill) in zip(layers, fills) {
      sublayer.frame = fill.frame
      sublayer.backgroundColor = fill.color.cg
    }
    CATransaction.commit()
  }
}
