// SPDX-License-Identifier: MIT

import CoreGraphics
import NimbRendering
import Testing

struct GridCursorAnimationTests {
  private static let start = CGRect(x: 0, y: 0, width: 8, height: 16)
  private static let end = CGRect(x: 80, y: 0, width: 8, height: 16)

  private static func corners(of rect: CGRect) -> [SIMD2<Double>] {
    [.init(rect.minX, rect.minY), .init(rect.maxX, rect.minY), .init(rect.maxX, rect.maxY), .init(rect.minX, rect.maxY)]
  }

  @Test func `the first cursor appears where it is`() {
    var animation = GridCursorAnimation()
    animation.move(to: Self.start, at: 0, isAnimated: true)
    #expect(animation.corners(at: 0) == Self.corners(of: Self.start))
    #expect(animation.isAtRest)
  }

  @Test func `without animation the cursor jumps`() {
    var animation = GridCursorAnimation()
    animation.move(to: Self.start, at: 0, isAnimated: true)
    animation.move(to: Self.end, at: 1, isAnimated: false)
    #expect(animation.corners(at: 1) == Self.corners(of: Self.end))
    #expect(animation.isAtRest)
  }

  @Test func `the leading edge runs ahead of the trailing one`() {
    var animation = moving()
    let corners = animation.corners(at: 1.03)
    #expect(!animation.isAtRest)
    // Moving right, the right edge leads and the left one trails.
    #expect(corners[1].x - Self.start.maxX > corners[0].x - Self.start.minX)
    #expect(corners[1].x < Self.end.maxX)
    #expect(corners[0].x > Self.start.minX)
    #expect(corners[0].x == corners[3].x && corners[1].x == corners[2].x)
  }

  @Test func `it settles exactly on the target`() {
    var animation = moving()
    #expect(animation.corners(at: 2) == Self.corners(of: Self.end))
    #expect(animation.isAtRest)
  }

  @Test func `a new target mid-way carries on from where the cursor is`() {
    var animation = moving()
    let before = animation.corners(at: 1.05)
    animation.move(to: CGRect(x: 80, y: 160, width: 8, height: 16), at: 1.05, isAnimated: true)
    #expect(animation.corners(at: 1.05) == before)
    #expect(animation.corners(at: 3) == Self.corners(of: CGRect(x: 80, y: 160, width: 8, height: 16)))
  }

  @Test func `the same target again does not restart the move`() {
    var animation = moving()
    let midway = animation.corners(at: 1.05)
    animation.move(to: Self.end, at: 1.05, isAnimated: true)
    #expect(animation.corners(at: 1.05) == midway)
  }

  @Test func `a short move trails less than a long one`() {
    var short = GridCursorAnimation()
    short.move(to: Self.start, at: 0, isAnimated: true)
    short.move(to: Self.start.offsetBy(dx: 8, dy: 0), at: 1, isAnimated: true)
    var long = moving()
    let shortLag = 8 - short.corners(at: 1.05)[0].x
    let longLag = 80 - long.corners(at: 1.05)[0].x
    #expect(shortLag / 8 < longLag / 80)
  }

  @Test func `a cursor carried by scrolled text does not animate`() {
    var animation = GridCursorAnimation()
    animation.move(to: Self.start, at: 0, isAnimated: true)
    animation.shift(by: .init(0, 32))
    animation.move(to: Self.start.offsetBy(dx: 0, dy: 32), at: 1, isAnimated: true)
    #expect(animation.isAtRest)
    #expect(animation.corners(at: 1) == Self.corners(of: Self.start.offsetBy(dx: 0, dy: 32)))
  }

  @Test func `only the move across the scrolled text animates`() {
    var animation = GridCursorAnimation()
    animation.move(to: Self.start, at: 0, isAnimated: true)
    animation.shift(by: .init(0, 32))
    animation.move(to: Self.start.offsetBy(dx: 8, dy: 32), at: 1, isAnimated: true)
    let corners = animation.corners(at: 1.02)
    #expect(corners.allSatisfy { $0.y == 32 || $0.y == 48 })
    #expect(corners[0].x > 0 && corners[0].x < 8)
  }

  @Test func `a quick stream of moves glides at an even pace`() throws {
    var animation = GridCursorAnimation()
    animation.move(to: Self.start, at: 0, isAnimated: true)
    var steps = [Double]()
    var previous = 0.0
    for move in 1 ... 12 {
      let time = 1 + Double(move) * 0.032
      animation.move(to: Self.start.offsetBy(dx: 0, dy: Double(-16 * move)), at: time, isAnimated: true)
      for sample in 1 ... 8 {
        let bottom = animation.corners(at: time + Double(sample) * 0.004)[0].y
        if move > 9 {
          steps.append(previous - bottom)
        }
        previous = bottom
      }
    }
    #expect(try #require(steps.max()) / #require(steps.min()) < 1.5)
  }

  @Test func `a change of shape eases too`() {
    var animation = GridCursorAnimation()
    animation.move(to: Self.start, at: 0, isAnimated: true)
    animation.move(to: CGRect(x: 0, y: 0, width: 2, height: 16), at: 1, isAnimated: true)
    let corners = animation.corners(at: 1.02)
    #expect(corners[1].x > 2 && corners[1].x < 8)
  }

  private func moving() -> GridCursorAnimation {
    var animation = GridCursorAnimation()
    animation.move(to: Self.start, at: 0, isAnimated: true)
    animation.move(to: Self.end, at: 1, isAnimated: true)
    return animation
  }
}
