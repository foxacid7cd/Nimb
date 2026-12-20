// SPDX-License-Identifier: MIT

import NimbCore
import NimbNeovim

/// Neovim object handles carrying their display name.
@PublicInit
public struct Tabpage: Identifiable, Sendable, Hashable {
  public var id: References.Tabpage
  public var name: String
}

@PublicInit
public struct Buffer: Identifiable, Sendable, Hashable {
  public var id: References.Buffer
  public var name: String
}

@PublicInit
public struct Window: Sendable, Identifiable {
  public var id: References.Window
  public var origin: IntegerPoint
  public var size: IntegerSize
}
