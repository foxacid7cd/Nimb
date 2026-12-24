// SPDX-License-Identifier: MIT

import NimbRendering
import Testing

struct GridScrollSpringTests {
  /// Fine enough that rounding to whole pixels does not show.
  private static let fineScale = 1e6

  @Test func `a scroll eases the text into place without overshooting`() {
    var spring = GridScrollSpring()
    #expect(spring.isAtRest)
    spring.move(by: -32, limit: 320, at: 1)
    #expect(!spring.isAtRest)

    let offsets = (0 ... 20).map { spring.offset(at: 1 + Double($0) * 0.01, scale: Self.fineScale) }
    #expect(offsets.first == -32)
    #expect(zip(offsets, offsets.dropFirst()).allSatisfy { $0 < $1 })
    #expect(offsets.allSatisfy { $0 < 0 })

    #expect(spring.offset(at: 2, scale: 2) == 0)
    #expect(spring.isAtRest)
  }

  @Test func `a scroll mid-way keeps the speed of the text`() {
    var spring = GridScrollSpring()
    spring.move(by: -32, limit: 320, at: 0)
    var scrolledAgain = spring
    scrolledAgain.move(by: -16, limit: 320, at: 0.02)
    for time in [0.02, 0.0201] {
      let distance = scrolledAgain.offset(at: time, scale: Self.fineScale) - spring.offset(at: time, scale: Self.fineScale)
      #expect(abs(distance + 16) < 1e-3)
    }
  }

  @Test(arguments: [-1.0, 1.0])
  func `quick scrolls never leave the text further off than the limit`(direction: Double) {
    var spring = GridScrollSpring()
    for step in 0 ..< 20 {
      let time = Double(step) * 0.001
      spring.move(by: direction * 100, limit: 250, at: time)
      #expect(abs(spring.offset(at: time, scale: 2)) <= 250)
    }
    #expect(spring.offset(at: 0.019, scale: 2) == direction * 250)
  }

  @Test func `text passing its place at speed is not at rest`() {
    var spring = GridScrollSpring()
    spring.move(by: -32, limit: 320, at: 0)
    spring.move(by: -spring.offset(at: 0.02, scale: Self.fineScale), limit: 320, at: 0.02)
    #expect(spring.offset(at: 0.02, scale: 2) == 0)
    #expect(!spring.isAtRest)
    #expect(spring.offset(at: 0.04, scale: 2) > 0)
  }

  @Test func `the text is drawn on whole pixels`() {
    var spring = GridScrollSpring()
    spring.move(by: -33.3, limit: 320, at: 0)
    for step in 0 ..< 20 {
      let pixels = spring.offset(at: Double(step) * 0.004, scale: 2) * 2
      #expect(pixels == pixels.rounded())
    }
  }

  @Test func `a frame timed before the scroll shows its start`() {
    var spring = GridScrollSpring()
    spring.move(by: -32, limit: 320, at: 1)
    #expect(spring.offset(at: 0.9, scale: 2) == -32)
  }

  @Test func `only a jump smears the text, less and less`() {
    let jump = GridScrollSpring.jump(from: -96, at: 0)
    let travels = (0 ... 10).map { jump.blurTravel(at: Double($0) * 0.01) }
    #expect(travels.allSatisfy { $0 > 0 })
    #expect(zip(travels, travels.dropFirst()).allSatisfy { $0 > $1 })

    var scrolled = jump
    scrolled.move(by: -16, limit: 320, at: 0.01)
    #expect(scrolled.blurTravel(at: 0.01) == 0)
  }

  @Test func `a jump starts at its offset and lands`() {
    var spring = GridScrollSpring.jump(from: -96, at: 0)
    #expect(spring.offset(at: 0, scale: 2) == -96)
    #expect(spring.offset(at: 1, scale: 2) == 0)
    #expect(spring.isAtRest)
  }
}
