// SPDX-License-Identifier: MIT

import Foundation

public extension Array {
  /// Moves each element of `range` to `offset` slots earlier, wrapping the
  /// ones pushed out back in at the other end.
  @inlinable
  mutating func rotate(_ range: Range<Int>, by offset: Int) {
    guard !range.isEmpty, offset != 0, range.count > abs(offset) else {
      return
    }
    let slice = Array(self[range])
    let shift = ((offset % slice.count) + slice.count) % slice.count
    replaceSubrange(range, with: slice[shift...] + slice[..<shift])
  }
}
