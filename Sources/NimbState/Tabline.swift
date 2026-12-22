// SPDX-License-Identifier: MIT

import NimbCore
import NimbNeovim

public struct Tabline: Sendable, Hashable {
  public var currentTabpageID: Tabpage.ID
  public var tabpages: [Tabpage]
  public var currentBufferID: Buffer.ID
  public var buffers: [Buffer]

  public init(
    currentTabpageID: Tabpage.ID,
    tabpages: [Tabpage],
    currentBufferID: Buffer.ID,
    buffers: [Buffer],
  ) {
    self.currentTabpageID = currentTabpageID
    self.tabpages = tabpages
    self.currentBufferID = currentBufferID
    self.buffers = buffers
  }

  init(_ event: UIEvent.TablineUpdate) throws {
    try self.init(
      currentTabpageID: event.tabpageID,
      tabpages: event.tabs.map { raw in
        guard
          let (type, data) = raw.dictionary?["tab"].flatMap(\.ext),
          let id = Tabpage.ID(type: type, data: data),
          let name = raw.dictionary?["name"].flatMap(\.string)
        else {
          throw Failure("invalid tabline raw value", raw)
        }
        return .init(id: id, name: name)
      },
      currentBufferID: event.bufferID,
      buffers: event.buffers.map { raw in
        guard
          let (type, data) = raw.dictionary?["buffer"].flatMap(\.ext),
          let id = Buffer.ID(type: type, data: data),
          let name = raw.dictionary?["name"].flatMap(\.string)
        else {
          throw Failure("invalid raw buffer value", raw)
        }
        return .init(id: id, name: name)
      },
    )
  }

  /// What changed since `previous`.
  func updates(since previous: Self?) -> State.TablineUpdate {
    var updates = State.TablineUpdate()
    if tabpages != previous?.tabpages {
      if tabpages.count == previous?.tabpages.count {
        updates.isTabpagesContentUpdated = true
      } else {
        updates.isTabpagesUpdated = true
      }
    }
    updates.isBuffersUpdated = buffers != previous?.buffers
    updates.isSelectedTabpageUpdated = updates.isTabpagesUpdated || currentTabpageID != previous?.currentTabpageID
    updates.isSelectedBufferUpdated = updates.isBuffersUpdated || currentBufferID != previous?.currentBufferID
    return updates
  }
}
