// SPDX-License-Identifier: MIT

import CoreGraphics

/// Where tabs go in a row: of equal width, and scrolling once they would get
/// too narrow to read.
public struct TabBarLayout: Equatable, Sendable {
  public static let minimumTabWidth: CGFloat = 140

  private static let edgeInset: CGFloat = 2

  public let tabsCount: Int
  public let tabWidth: CGFloat
  public let spacing: CGFloat

  public var contentWidth: CGFloat {
    2 * Self.edgeInset + CGFloat(tabsCount) * step - spacing
  }

  private var step: CGFloat {
    tabWidth + spacing
  }

  public init(width: CGFloat, tabsCount: Int) {
    self.tabsCount = max(tabsCount, 1)
    let count = CGFloat(self.tabsCount)
    let fittingWidth = (width - 2 * Self.edgeInset - (count - 1)) / count
    let fits = fittingWidth >= Self.minimumTabWidth
    tabWidth = fits ? fittingWidth : Self.minimumTabWidth
    spacing = fits ? 1 : 0
  }

  /// What `:tabmove` takes to move a tab, which it counts as still in its old place.
  public static func tabmoveArgument(from index: Int, to newIndex: Int) -> Int {
    newIndex > index ? newIndex + 1 : newIndex
  }

  public func x(at index: Int) -> CGFloat {
    Self.edgeInset + CGFloat(index) * step
  }

  /// The place a tab dragged to `x` is nearest to.
  public func index(nearestTo x: CGFloat) -> Int {
    min(max(Int(((x - Self.edgeInset) / step).rounded()), 0), tabsCount - 1)
  }
}
