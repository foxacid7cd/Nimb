// SPDX-License-Identifier: MIT

import CoreGraphics
import NimbState
import Testing

struct ThinStrokesTests {
  private static let light = Color(rgb: 0xDDDDDD)
  private static let dark = Color(rgb: 0x202020)

  /// Whether it applies to light text on Retina, dark text on Retina, and the same two without Retina.
  @Test(arguments: [
    (.never, [false, false, false, false]),
    (.retina, [true, true, false, false]),
    (.darkBackgrounds, [true, false, true, false]),
    (.retinaDarkBackgrounds, [true, false, false, false]),
    (.always, [true, true, true, true]),
  ] as [(ThinStrokes, [Bool])])
  func `each choice applies where it says`(thinStrokes: ThinStrokes, expected: [Bool]) {
    let applies = [2, 1].flatMap { (scale: CGFloat) in
      [(Self.light, Self.dark), (Self.dark, Self.light)].map { text, background in
        thinStrokes.applies(to: text, on: background, over: background, scale: scale)
      }
    }
    #expect(applies == expected)
  }

  @Test func `a clear background counts as what is behind it`() {
    let clear = Self.light.with(alpha: 0)
    #expect(ThinStrokes.darkBackgrounds.applies(to: Self.light, on: clear, over: Self.dark, scale: 1))
    #expect(!ThinStrokes.darkBackgrounds.applies(to: Self.dark, on: clear, over: Self.light, scale: 1))
  }
}
