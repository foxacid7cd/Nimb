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
    public var isOverline: Bool = false

    public init(
      isStrikethrough: Bool = false,
      isUnderline: Bool = false,
      isUndercurl: Bool = false,
      isUnderdouble: Bool = false,
      isUnderdotted: Bool = false,
      isUnderdashed: Bool = false,
      isOverline: Bool = false,
    ) {
      self.isStrikethrough = isStrikethrough
      self.isUnderline = isUnderline
      self.isUndercurl = isUndercurl
      self.isUnderdouble = isUnderdouble
      self.isUnderdotted = isUnderdotted
      self.isUnderdashed = isUnderdashed
      self.isOverline = isOverline
    }
  }

  /// Which highlight marks the cell as part of the line 'cursorline' shows.
  public struct CursorLine: Hashable, Sendable {
    public enum Part: String, Sendable {
      case text = "CursorLine"
      case number = "CursorLineNr"
      case sign = "CursorLineSign"
      case fold = "CursorLineFold"
    }

    public var part: Part
    public var id: Highlight.ID
    /// The last highlight below it that has a background.
    public var underID: Highlight.ID? = nil
  }

  public static let defaultID: Highlight.ID = 0

  public var id: Int
  public var foregroundColor: Color? = nil
  public var backgroundColor: Color? = nil
  public var specialColor: Color? = nil
  public var isReverse: Bool = false
  public var isItalic: Bool = false
  public var isBold: Bool = false
  public var isDim: Bool = false
  public var isBlinking: Bool = false
  public var isConcealed: Bool = false
  public var decorations: Decorations = .init()
  public var blend: Int = 0
  /// Where text drawn with this highlight links to.
  public var url: String? = nil
  public var cursorLine: CursorLine? = nil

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
    isDim: Bool = false,
    isBlinking: Bool = false,
    isConcealed: Bool = false,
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
    self.isDim = isDim
    self.isBlinking = isBlinking
    self.isConcealed = isConcealed
    self.decorations = decorations
    self.blend = blend
    self.url = url
  }

  /// Attributes as hl_attr_define sends them. One of the wrong type is ignored.
  init(id: Int, rgbAttributes: [Value: Value], handleError: (any Error) -> Void) {
    self.init(id: id)

    for (key, value) in rgbAttributes {
      guard case let .string(key) = key else {
        continue
      }

      switch key {
      case "foreground": foregroundColor = value.integer.map { Color(rgb: $0) }
      case "background": backgroundColor = value.integer.map { Color(rgb: $0) }
      case "special": specialColor = value.integer.map { Color(rgb: $0) }
      case "reverse": isReverse = value.boolean ?? false
      case "italic": isItalic = value.boolean ?? false
      case "bold": isBold = value.boolean ?? false
      case "dim": isDim = value.boolean ?? false
      case "blink": isBlinking = value.boolean ?? false
      case "conceal": isConcealed = value.boolean ?? false
      case "strikethrough": decorations.isStrikethrough = value.boolean ?? false
      case "underline": decorations.isUnderline = value.boolean ?? false
      case "undercurl": decorations.isUndercurl = value.boolean ?? false
      case "underdouble": decorations.isUnderdouble = value.boolean ?? false
      case "underdotted": decorations.isUnderdotted = value.boolean ?? false
      case "underdashed": decorations.isUnderdashed = value.boolean ?? false
      case "overline": decorations.isOverline = value.boolean ?? false
      case "blend": blend = value.integer ?? 0
      case "url": url = value.string
      case "altfont",
           "bg_indexed",
           "fg_indexed",
           "nocombine",
           "standout":
        continue
      default:
        handleError(Failure("Unknown hl attr define rgb attr key", key))
      }
    }
  }
}
