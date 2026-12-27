// SPDX-License-Identifier: MIT

import NimbState
import Testing

struct TabBarLayoutTests {
  @Test func `tabs share the width, a point apart`() {
    let layout = TabBarLayout(width: 1224, tabsCount: 3)
    #expect(layout.tabWidth == 406)
    #expect((0 ..< 3).map(layout.x(at:)) == [2, 409, 816])
    #expect(layout.contentWidth == 1224)
  }

  @Test func `tabs too many to fit keep a readable width and overflow`() {
    let layout = TabBarLayout(width: 604, tabsCount: 10)
    #expect(layout.tabWidth == TabBarLayout.minimumTabWidth)
    #expect(layout.spacing == 0)
    #expect(layout.contentWidth == 1404)
  }

  @Test(arguments: [(-50, 0), (2, 0), (200, 0), (210, 1), (700, 2), (5000, 2)])
  func `a dragged tab goes to the nearest place`(x: Int, index: Int) {
    #expect(TabBarLayout(width: 1224, tabsCount: 3).index(nearestTo: Double(x)) == index)
  }

  @Test func `tabmove counts the tab it moves`() {
    #expect(TabBarLayout.tabmoveArgument(from: 2, to: 0) == 0)
    #expect(TabBarLayout.tabmoveArgument(from: 0, to: 2) == 3)
  }
}
