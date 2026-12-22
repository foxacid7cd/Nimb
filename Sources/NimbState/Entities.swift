// SPDX-License-Identifier: MIT

import NimbCore
import NimbNeovim

/// Neovim object handles carrying their display name.
public struct Tabpage: Identifiable, Sendable, Hashable {
  public var id: References.Tabpage
  public var name: String

  public init(
    id: References.Tabpage,
    name: String,
  ) {
    self.id = id
    self.name = name
  }
}

public struct Buffer: Identifiable, Sendable, Hashable {
  public var id: References.Buffer
  public var name: String

  public init(
    id: References.Buffer,
    name: String,
  ) {
    self.id = id
    self.name = name
  }
}

public struct Window: Sendable, Identifiable {
  public var id: References.Window
  public var origin: IntegerPoint
  public var size: IntegerSize

  public init(
    id: References.Window,
    origin: IntegerPoint,
    size: IntegerSize,
  ) {
    self.id = id
    self.origin = origin
    self.size = size
  }
}
