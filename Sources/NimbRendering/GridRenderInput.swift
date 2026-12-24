// SPDX-License-Identifier: MIT

import Foundation
import NimbState

public struct GridRenderInput: Sendable {
  public let snapshot: GridDrawSnapshot
  public var updates: State.Updates
  public let metalFrame: GridPreparedMetalFrame?
  public var redrawReceivedAt: TimeInterval? = nil
  /// Order of the snapshot, so a frame built late cannot replace a newer one.
  /// Zero for inputs that are never built out of order.
  public var sequence = 0

  public init(
    snapshot: GridDrawSnapshot,
    updates: State.Updates,
    metalFrame: GridPreparedMetalFrame?,
    redrawReceivedAt: TimeInterval? = nil,
    sequence: Int = 0,
  ) {
    self.snapshot = snapshot
    self.updates = updates
    self.metalFrame = metalFrame
    self.redrawReceivedAt = redrawReceivedAt
    self.sequence = sequence
  }
}
