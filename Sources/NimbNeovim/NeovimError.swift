// SPDX-License-Identifier: MIT

import NimbCore

public struct NeovimError: Error, Sendable {
  public var raw: Value

  public init(
    raw: Value,
  ) {
    self.raw = raw
  }
}
