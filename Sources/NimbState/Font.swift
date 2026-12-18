// SPDX-License-Identifier: MIT

import AppKit
import CoreText
import NimbCore

public struct Font: Sendable, Hashable {
  /// 'linespace': points added to every cell's height, centred around the text.
  public private(set) var lineSpace: Double = 0

  private var wrapped: FontBridge.WrappedFont

  public var id: Int {
    wrapped.index
  }

  public var cellSize: CGSize {
    .init(width: wrapped.cellWidth, height: cellHeight)
  }

  public var cellWidth: Double {
    wrapped.cellWidth
  }

  public var cellHeight: Double {
    max(wrapped.cellHeight + lineSpace, 1)
  }

  @MainActor
  public init(_ appKit: NSFont) {
    wrapped = FontBridge.shared.wrap(appKit)
  }

  @MainActor
  public init() {
    wrapped = FontBridge.shared.defaultWrappedFont
  }

  public static func == (lhs: Font, rhs: Font) -> Bool {
    lhs.id == rhs.id && lhs.lineSpace == rhs.lineSpace
  }

  public func hash(into hasher: inout Hasher) {
    hasher.combine(id)
    hasher.combine(lineSpace)
  }

  public func withLineSpace(_ lineSpace: Double) -> Font {
    var font = self
    font.lineSpace = lineSpace
    return font
  }

  public func appKit(isBold: Bool = false, isItalic: Bool = false) -> NSFont {
    if isBold, isItalic {
      wrapped.boldItalic
    } else if isBold {
      wrapped.bold
    } else if isItalic {
      wrapped.italic
    } else {
      wrapped.regular
    }
  }

  /// The CoreText attribute dictionary for one trait combination, built once
  /// per font so no Swift dictionary is bridged per shaped run.
  public func attributes(isBold: Bool = false, isItalic: Bool = false) -> CFDictionary {
    wrapped.attributes[FontBridge.WrappedFont.variantIndex(isBold: isBold, isItalic: isItalic)]
  }
}

public extension Font {
  struct GuifontEntry: Sendable, Hashable {
    public var name: String
    public var size: Double? = nil
  }

  /// Only a comma needs escaping: `:set` is what makes a space in a family
  /// name need a backslash, and this goes through the API.
  @MainActor
  var guifontEntry: String {
    let appKit = appKit()
    let name = (appKit.familyName ?? appKit.fontName)
      .replacingOccurrences(of: "\\", with: "\\\\")
      .replacingOccurrences(of: ",", with: "\\,")
    return "\(name):h\(formatted(size: appKit.pointSize))"
  }

  private func formatted(size: Double) -> String {
    size == size.rounded()
      ? String(Int(size))
      : String(format: "%.1f", size)
  }

  /// A backslash escapes a comma or a space inside a font name.
  static func parseGuifont(_ value: String) -> [GuifontEntry] {
    var entries = [GuifontEntry]()
    var field = ""
    var fields = [String]()
    var isEscaped = false

    func endEntry() {
      fields.append(field)
      field = ""
      defer { fields = [] }
      guard
        let name = fields.first?.trimmingCharacters(in: .whitespaces),
        !name.isEmpty
      else {
        return
      }
      // Vim's other modifiers -- width, bold, charset -- are Win32 only.
      let size = fields.dropFirst()
        .first { $0.hasPrefix("h") }
        .flatMap { Double($0.dropFirst()) }
      entries.append(.init(name: name, size: size))
    }

    for character in value {
      if isEscaped {
        field.append(character)
        isEscaped = false
      } else if character == "\\" {
        isEscaped = true
      } else if character == "," {
        endEntry()
      } else if character == ":" {
        fields.append(field)
        field = ""
      } else {
        field.append(character)
      }
    }
    endEntry()

    return entries
  }
}

@MainActor
final class FontBridge {
  /// Unchecked for the same reason as GlyphRun: it holds NSFont values,
  /// which are immutable but unannotated. A class, so copying a Font retains
  /// one object rather than every font and dictionary in it.
  final class WrappedFont: @unchecked Sendable {
    let index: Int
    let regular: NSFont
    let bold: NSFont
    let italic: NSFont
    let boldItalic: NSFont
    let cellWidth: Double
    let cellHeight: Double
    /// Indexed by `variantIndex`, so the four trait combinations line up with
    /// the four fonts above.
    let attributes: [CFDictionary]

    init(index: Int, appKit: NSFont) {
      self.index = index

      var regular = appKit
      let fontManager = NSFontManager.shared
      if fontManager.traits(of: regular).contains(.boldFontMask) {
        regular = fontManager.convert(regular, toNotHaveTrait: .boldFontMask)
      }
      if fontManager.traits(of: regular).contains(.italicFontMask) {
        regular = fontManager.convert(regular, toNotHaveTrait: .italicFontMask)
      }
      let bold = fontManager.convert(appKit, toHaveTrait: .boldFontMask)
      let italic = fontManager.convert(appKit, toHaveTrait: .italicFontMask)
      let boldItalic = fontManager.convert(bold, toHaveTrait: .italicFontMask)
      self.regular = regular
      self.bold = bold
      self.italic = italic
      self.boldItalic = boldItalic

      cellWidth = appKit.makeCellWidth()
      cellHeight = appKit.makeCellHeight()

      attributes = [regular, bold, italic, boldItalic].map { font in
        [kCTFontAttributeName as String: font] as CFDictionary
      }
    }

    static func variantIndex(isBold: Bool, isItalic: Bool) -> Int {
      (isBold ? 1 : 0) | (isItalic ? 2 : 0)
    }
  }

  struct Key: Hashable {
    var familyName: String
    var size: Double

    init(_ appKit: NSFont) {
      familyName = appKit.familyName ?? appKit.fontName
      size = appKit.pointSize
    }
  }

  static let shared = FontBridge()

  private var array: [WrappedFont]
  private var indexes: [Key: Int]

  var defaultWrappedFont: WrappedFont {
    array[0]
  }

  init() {
    let systemFont = NSFont.monospacedSystemFont(
      ofSize: NSFont.systemFontSize,
      weight: .regular,
    )
    let wrapped = WrappedFont(index: 0, appKit: systemFont)
    array = [wrapped]
    indexes = [Key(systemFont): wrapped.index]
  }

  func wrap(_ appKit: NSFont) -> WrappedFont {
    let key = Key(appKit)
    if let existing = indexes[key].map({ array[$0] }) {
      return existing
    }
    let wrapped = WrappedFont(index: array.count, appKit: appKit)
    array.append(wrapped)
    indexes[key] = wrapped.index
    return wrapped
  }
}
