// SPDX-License-Identifier: MIT

import NimbCore

/// A menu made with :menu, or an item of one.
public struct NimbMenu: Hashable, Sendable {
  public enum Content: Hashable, Sendable {
    case submenu([NimbMenu])
    /// In which modes it works, as menu_get() names them.
    case item(modes: Set<String>)
  }

  public var name: String
  public var content: Content
  /// The keys that do the same, only for show.
  public var keys: String? = nil
  public var tip: String? = nil

  public var isSeparator: Bool {
    name.hasPrefix("-") && name.hasSuffix("-")
  }

  public init(name: String, content: Content, keys: String? = nil, tip: String? = nil) {
    self.name = name
    self.content = content
    self.keys = keys
    self.tip = tip
  }

  public init(_ value: Value) throws {
    guard case let .dictionary(fields) = value, let name = fields["name"]?.string else {
      throw Failure("invalid menu", value)
    }
    self.name = name
    keys = fields["keys"]?.string
    tip = fields["tip"]?.string
    content =
      if let items = fields["items"]?.array {
        try .submenu(items.map(Self.init))
      } else {
        .item(modes: Set(fields["modes"]?.array?.compactMap(\.string) ?? []))
      }
  }
}
