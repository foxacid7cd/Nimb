// SPDX-License-Identifier: MIT

import NimbRendering
import Testing

struct GridFrameClockTests {
  private static let period = 1.0 / 120

  @Test func `wavering frames are drawn a refresh apart`() {
    var clock = GridFrameClock(refreshPeriod: Self.period)
    var previous = clock.nextFrameTime(at: 100)
    for frame in 1 ... 100 {
      let waver = frame.isMultiple(of: 2) ? 0.002 : -0.002
      let time = clock.nextFrameTime(at: 100 + Double(frame) * Self.period + waver)
      #expect(abs(time - previous - Self.period) < 0.0005)
      previous = time
    }
  }

  @Test func `a missed refresh moves the animation two on`() {
    var clock = GridFrameClock(refreshPeriod: Self.period)
    let first = clock.nextFrameTime(at: 100)
    let second = clock.nextFrameTime(at: 100 + 2 * Self.period)
    #expect(abs(second - first - 2 * Self.period) < 0.0005)
  }

  @Test func `a frame after a pause starts from its own time`() {
    var clock = GridFrameClock(refreshPeriod: Self.period)
    _ = clock.nextFrameTime(at: 100)
    #expect(clock.nextFrameTime(at: 105.003) == 105.003 + Self.period)
  }
}
