// SPDX-License-Identifier: MIT

import NimbCore

public struct Highlight: Identifiable, Sendable {
  public struct Decorations: Hashable, Sendable {
    public var isStrikethrough: Bool = false
    public var isUnderline: Bool = false
    public var isUndercurl: Bool = false
    public var isUnderdouble: Bool = false
    public var isUnderdotted: Bool = false
    public var isUnderdashed: Bool = false

    public init(
      isStrikethrough: Bool = false,
      isUnderline: Bool = false,
      isUndercurl: Bool = false,
      isUnderdouble: Bool = false,
      isUnderdotted: Bool = false,
      isUnderdashed: Bool = false,
    ) {
      self.isStrikethrough = isStrikethrough
      self.isUnderline = isUnderline
      self.isUndercurl = isUndercurl
      self.isUnderdouble = isUnderdouble
      self.isUnderdotted = isUnderdotted
      self.isUnderdashed = isUnderdashed
    }
  }

  public static let defaultID: Highlight.ID = 0

  public var id: Int
  public var foregroundColor: Color? = nil
  public var backgroundColor: Color? = nil
  public var specialColor: Color? = nil
  public var isReverse: Bool = false
  public var isItalic: Bool = false
  public var isBold: Bool = false
  public var decorations: Decorations = .init()
  public var blend: Int = 0
  /// Where text drawn with this highlight links to.
  public var url: String? = nil

  public var backgroundColorAlpha: Double {
    max(0, min(1, 1 - Double(blend) / 100))
  }

  public init(
    id: Int,
    foregroundColor: Color? = nil,
    backgroundColor: Color? = nil,
    specialColor: Color? = nil,
    isReverse: Bool = false,
    isItalic: Bool = false,
    isBold: Bool = false,
    decorations: Decorations = .init(),
    blend: Int = 0,
    url: String? = nil,
  ) {
    self.id = id
    self.foregroundColor = foregroundColor
    self.backgroundColor = backgroundColor
    self.specialColor = specialColor
    self.isReverse = isReverse
    self.isItalic = isItalic
    self.isBold = isBold
    self.decorations = decorations
    self.blend = blend
    self.url = url
  }
}
