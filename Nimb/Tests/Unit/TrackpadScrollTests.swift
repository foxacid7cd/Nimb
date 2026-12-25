// SPDX-License-Identifier: MIT

import NimbNeovim
import Testing

struct TrackpadScrollTests {
  private var scroll = TrackpadScroll()

  @Test mutating func `a diagonal swipe scrolls only the way it leans`() {
    #expect(move(x: -4, y: -5, times: 20) == [6, 0])
    scroll = .init()
    #expect(move(x: -5, y: -4, times: 20) == [0, 10])
  }

  @Test mutating func `a swipe that turns takes the scroll along`() {
    #expect(move(x: 0, y: -5, times: 10) == [3, 0])
    #expect(move(x: -5, y: 0, times: 10) == [0, 4])
    #expect(move(x: 0, y: 8, times: 10) == [-5, 0])
  }

  @Test mutating func `a sideways twitch does not turn a swipe`() {
    _ = move(x: 0, y: -5, times: 10)
    for _ in 0 ..< 5 {
      #expect(move(x: -8, y: 0, times: 1) == [0, 0])
      #expect(move(x: 0, y: -5, times: 1)[1] == 0)
    }
  }

  @Test mutating func `momentum keeps the way of the swipe`() {
    _ = move(x: 0, y: -5, times: 10)
    #expect(move(x: -10, y: -1, times: 10, isMomentum: true)[1] == 0)
  }

  @Test mutating func `turning back moves the text at once`() {
    #expect(move(x: 0, y: -20, times: 1) == [1, 0])
    #expect(move(x: 0, y: 13, times: 1) == [-1, 0])
  }

  private mutating func move(x: Double, y: Double, times: Int, isMomentum: Bool = false) -> [Int] {
    var total = [0, 0]
    for _ in 0 ..< times {
      let steps = scroll.move(deltaX: x, deltaY: y, columnWidth: 10, lineHeight: 16, isMomentum: isMomentum)
      total[0] += steps.lines
      total[1] += steps.columns
    }
    return total
  }
}
