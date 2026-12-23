// SPDX-License-Identifier: MIT

import AppKit
import NimbCore
import Testing

@MainActor
struct ViewConstraintsTests {
  private let container = NSView(frame: .init(x: 0, y: 0, width: 200, height: 100))
  private let first = NSView()
  private let second = NSView()

  init() {
    container.addSubview(first)
    container.addSubview(second)
  }

  @Test func `insets move every edge inwards`() {
    first.edgesToSuperview(insets: .init(top: 1, left: 2, bottom: 3, right: 4))
    container.layoutSubtreeIfNeeded()
    #expect(first.frame == .init(x: 2, y: 3, width: 194, height: 96))
  }

  @Test func `a view follows another`() {
    first.leading(to: container, offset: 10)
    first.centerY(to: container)
    first.size(.init(width: 30, height: 20))
    second.leadingToTrailing(of: first, offset: 5)
    second.topToBottom(of: first)
    second.trailing(to: container, offset: -5)
    second.bottomToSuperview()
    container.layoutSubtreeIfNeeded()
    #expect(first.frame == .init(x: 10, y: 40, width: 30, height: 20))
    #expect(second.frame == .init(x: 45, y: 0, width: 150, height: 40))
  }

  @Test func `a limit holds against a weaker wish`() {
    first.centerInSuperview()
    first.height(10)
    first.width(500, priority: .defaultLow)
    first.leading(to: container, offset: 20, relation: .equalOrGreater)
    container.layoutSubtreeIfNeeded()
    #expect(first.frame == .init(x: 20, y: 45, width: 160, height: 10))
  }
}
