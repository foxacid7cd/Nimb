// SPDX-License-Identifier: MIT

import CoreGraphics
import NimbCore
import NimbNeovim
import NimbState
import Testing

@MainActor
struct PlacedImageTests {
  private static let cellSize = CGSize(width: 10, height: 20)

  @Test(arguments: [
    (.init(row: 1, column: 2, columnsCount: 3, rowsCount: 4), CGRect(x: 20, y: 20, width: 30, height: 80)),
    (.init(columnsCount: 4), CGRect(x: 0, y: 0, width: 40, height: 20)),
    (.init(rowsCount: 3), CGRect(x: 0, y: 0, width: 120, height: 60)),
    (.init(), CGRect(x: 0, y: 0, width: 50, height: 25)),
  ] as [(NimbImage.Placement, CGRect)])
  func `a side left out keeps the proportions`(placement: NimbImage.Placement, expected: CGRect) throws {
    let image = try PlacedImage(id: 1, image: picture(), placement: placement)
    #expect(image.frame(cellSize: Self.cellSize, backingScale: 2) == expected)
  }

  @Test func `an image is shown, moved and removed`() throws {
    var harness = ReducerHarness()
    #expect(harness.apply(Actions.SetImage(id: 1, placement: .init())) == nil)

    let picture = try picture()
    #expect(try harness.frame(Actions.SetImage(id: 1, placement: .init(), image: picture)).isImagesUpdated)
    try _ = harness.frame(Actions.SetImage(id: 1, placement: .init(row: 3)))
    #expect(harness.state.images == [1: .init(id: 1, image: picture, placement: .init(row: 3))])

    try _ = harness.frame(Actions.SetImage(id: 2, placement: .init(), image: picture))
    try _ = harness.frame(Actions.RemoveImage(id: 1))
    #expect(Array(harness.state.images.keys) == [2])
    try _ = harness.frame(Actions.RemoveImage(id: nil))
    #expect(harness.state.images.isEmpty)
    #expect(harness.apply(Actions.RemoveImage(id: nil)) == nil)
    harness.expectClean()
  }

  /// 100 by 50 pixels.
  private func picture() throws -> CGImage {
    let context = try #require(CGContext(
      data: nil,
      width: 100,
      height: 50,
      bitsPerComponent: 8,
      bytesPerRow: 0,
      space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
    ))
    return try #require(context.makeImage())
  }
}
