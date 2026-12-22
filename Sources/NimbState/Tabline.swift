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
}
