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

  @Test func `the cursor flies whole with its trail behind`() {
    var animation = moving()
    let corners = animation.corners(at: 1.03)
    #expect(!animation.isAtRest)
    #expect(corners[1].x - corners[0].x == 8 && corners[2].y - corners[1].y == 16)
    #expect(corners[0].x > Self.start.minX && corners[0].x < Self.end.minX)
    // Moving right, the tail lags left of the cursor's centre.
    #expect(animation.tail.x < corners[0].x + 4)
    #expect(animation.tail.y == 8)
  }

  @Test func `a move after a long rest still animates`() {
    var animation = moving()
    #expect(animation.corners(at: 2) == Self.corners(of: Self.end))
    // No frames between 2 and 10, as while the cursor sits still.
    animation.move(to: Self.start, at: 10, isAnimated: true)
    #expect(animation.corners(at: 10) == Self.corners(of: Self.end))
    let midway = animation.corners(at: 10.03)
    #expect(midway[0].x > Self.start.minX && midway[0].x < Self.end.minX)
  }

  @Test func `the cursor line goes up and down in step with the cursor`() {
    var animation = GridCursorAnimation()
    animation.move(to: Self.start, line: 0, at: 0, isAnimated: true)
    animation.move(to: Self.start.offsetBy(dx: 40, dy: 32), line: 32, at: 1, isAnimated: true)
    for time in [1, 1.02, 1.05] {
      let corners = animation.corners(at: time)
      #expect(abs(corners[0].y - 32 - animation.lineOffset) < 1e-9)
    }
    #expect(animation.lineOffset < 0)
    _ = animation.corners(at: 2)
    #expect(animation.lineOffset == 0 && animation.isAtRest)
  }

  @Test func `the cursor line jumps without the cursor, or after another window`() {
    var animation = GridCursorAnimation()
    animation.move(to: Self.start, line: 0, at: 0, isAnimated: true)
    animation.move(to: Self.start, line: 32, at: 1, isAnimated: true)
    #expect(animation.lineOffset == 0)
    animation.forgetLine()
    animation.move(to: Self.start.offsetBy(dx: 0, dy: 64), line: 64, at: 2, isAnimated: true)
    #expect(animation.lineOffset == 0 && !animation.isAtRest)
  }

  @Test func `it settles exactly on the target`() {
    var animation = moving()
    #expect(animation.corners(at: 2) == Self.corners(of: Self.end))
    #expect(animation.tail == .init(84, 8))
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
    short.move(to: Self.start.offsetBy(dx: 24, dy: 0), at: 1, isAnimated: true)
    var long = moving()
    _ = short.corners(at: 1.05)
    _ = long.corners(at: 1.05)
    let shortLag = 28 - short.tail.x
    let longLag = 84 - long.tail.x
    #expect(shortLag / 24 < longLag / 80)
  }

  @Test func `held backspace keeps the cursor on the text`() {
    var animation = GridCursorAnimation()
    animation.move(to: Self.end, at: 0, isAnimated: true)
    for step in 1 ... 8 {
      let rect = Self.end.offsetBy(dx: Double(-8 * step), dy: 0)
      let time = 1 + Double(step) * 0.03
      animation.move(to: rect, at: time, isAnimated: true)
      #expect(animation.corners(at: time) == Self.corners(of: rect))
      #expect(animation.isAtRest)
    }
  }

  @Test func `a step lands at once when rounding to pixels changes the width`() {
    var animation = GridCursorAnimation()
    animation.move(to: CGRect(x: 80, y: 0, width: 8, height: 16), at: 0, isAnimated: true)
    animation.move(to: CGRect(x: 72.5, y: 0, width: 7.5, height: 16), at: 1, isAnimated: true)
    #expect(animation.isAtRest)
  }

  @Test func `an underline cursor lands at once on a step`() {
    var animation = GridCursorAnimation()
    animation.move(to: CGRect(x: 80, y: 0, width: 8, height: 3), at: 0, isAnimated: true)
    animation.move(to: CGRect(x: 72, y: 0, width: 8, height: 3), at: 1, isAnimated: true)
    #expect(animation.isAtRest)
  }

  @Test func `the trail of a diagonal move straightens as it lands`() {
    var animation = GridCursorAnimation()
    animation.move(to: Self.start, at: 0, isAnimated: true)
    animation.move(to: Self.start.offsetBy(dx: 40, dy: 32), at: 1, isAnimated: true)
    func slope(at time: Double) -> Double {
      let corners = animation.corners(at: time)
      let offset = corners.reduce(.zero, +) / 4 - animation.tail
      return offset.y / offset.x
    }
    let flying = slope(at: 1.05)
    let landing = slope(at: 1.15)
    #expect(flying < 0.8)
    #expect(landing > 0 && landing < flying)
  }

  @Test func `a cursor carried by scrolled text does not animate`() {
    var animation = GridCursorAnimation()
    animation.move(to: Self.start, at: 0, isAnimated: true)
    animation.shift(by: .init(0, 32), line: 32)
    animation.move(to: Self.start.offsetBy(dx: 0, dy: 32), at: 1, isAnimated: true)
    #expect(animation.isAtRest)
    #expect(animation.corners(at: 1) == Self.corners(of: Self.start.offsetBy(dx: 0, dy: 32)))
  }

  @Test func `only the move across the scrolled text animates`() {
    var animation = GridCursorAnimation()
    animation.move(to: Self.start, at: 0, isAnimated: true)
    animation.shift(by: .init(0, 32), line: 32)
    animation.move(to: Self.start.offsetBy(dx: 80, dy: 32), at: 1, isAnimated: true)
    let corners = animation.corners(at: 1.02)
    #expect(corners.allSatisfy { $0.y == 32 || $0.y == 48 })
    #expect(corners[0].x > 0 && corners[0].x < 80)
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

  @Test func `cursor shaders keep their stored names`() {
    #expect(CursorShader.allCases.map(\.rawValue) == ["glide", "warp", "comet", "blaze", "rainbow"])
  }

  private func moving() -> GridCursorAnimation {
    var animation = GridCursorAnimation()
    animation.move(to: Self.start, at: 0, isAnimated: true)
    animation.move(to: Self.end, at: 1, isAnimated: true)
    return animation
  }
}
