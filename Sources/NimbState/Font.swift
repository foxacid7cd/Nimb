// SPDX-License-Identifier: MIT

import AppKit
import CoreText
import NimbCore

public struct Font: Sendable, Hashable {
  /// 'linespace': points added to every cell's height, centred around the text.
  public private(set) var lineSpace: Double = 0

  public private(set) var isLigaturesEnabled = true

  public private(set) var thinStrokes = ThinStrokes.never

  /// Pixels per point of the display the window is on.
  private var displayScale: Double = 2

  private var wrapped: FontBridge.WrappedFont

  /// 'guifontwide': what double-width characters are drawn with, if not `wrapped`.
  private var wide: FontBridge.WrappedFont? = nil

  public var id: Int {
    wrapped.index
  }

  public var wideID: Int? {
    wide?.index
  }

  public var cellSize: CGSize {
    .init(width: cellWidth, height: cellHeight)
  }

  /// Whole pixels, so that glyphs, which land on whole pixels, are evenly spaced.
  public var cellWidth: Double {
    max((wrapped.advance * displayScale).rounded(), 1) / displayScale
  }

  /// What a cell adds to the advance of the character in it.
  public var letterSpacing: Double {
    cellWidth - wrapped.advance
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
    lhs.id == rhs.id
      && lhs.wideID == rhs.wideID
      && lhs.cellWidth == rhs.cellWidth
      && lhs.lineSpace == rhs.lineSpace
      && lhs.isLigaturesEnabled == rhs.isLigaturesEnabled
      && lhs.thinStrokes == rhs.thinStrokes
  }

  public func hash(into hasher: inout Hasher) {
    hasher.combine(id)
    hasher.combine(wideID)
    hasher.combine(cellWidth)
    hasher.combine(lineSpace)
    hasher.combine(isLigaturesEnabled)
    hasher.combine(thinStrokes)
  }

  public func withDisplayScale(_ displayScale: Double) -> Font {
    var font = self
    font.displayScale = max(displayScale, 1)
    return font
  }

  public func withLineSpace(_ lineSpace: Double) -> Font {
    var font = self
    font.lineSpace = lineSpace
    return font
  }

  @MainActor
  public func withWide(_ appKit: NSFont?) -> Font {
    var font = self
    font.wide = appKit.map(FontBridge.shared.wrap)
    return font
  }

  public func withLigaturesEnabled(_ isLigaturesEnabled: Bool) -> Font {
    var font = self
    font.isLigaturesEnabled = isLigaturesEnabled
    return font
  }

  public func withThinStrokes(_ thinStrokes: ThinStrokes) -> Font {
    var font = self
    font.thinStrokes = thinStrokes
    return font
  }

  public func appKit(isBold: Bool = false, isItalic: Bool = false, isDoubleWidth: Bool = false) -> NSFont {
    let wrapped = isDoubleWidth ? wide ?? wrapped : wrapped
    return if isBold, isItalic {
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
  public func attributes(isBold: Bool = false, isItalic: Bool = false, isDoubleWidth: Bool = false) -> CFDictionary {
    let wrapped = isDoubleWidth ? wide ?? wrapped : wrapped
    let attributes = isLigaturesEnabled ? wrapped.attributes : wrapped.disabledLigatureAttributes
    return attributes[FontBridge.WrappedFont.variantIndex(isBold: isBold, isItalic: isItalic)]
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
    let advance: Double
    let cellHeight: Double
    /// Indexed by `variantIndex`, so the four trait combinations line up with
    /// the four fonts above.
    let attributes: [CFDictionary]
    let disabledLigatureAttributes: [CFDictionary]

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

      advance = appKit.makeAdvance()
      cellHeight = appKit.makeCellHeight()

      let variants = [regular, bold, italic, boldItalic]
      attributes = variants.map { font in
        [kCTFontAttributeName as String: font] as CFDictionary
      }
      disabledLigatureAttributes = variants.map { font in
        [
          kCTFontAttributeName as String: Self.disablingLigatures(font),
          kCTLigatureAttributeName as String: 0,
        ] as CFDictionary
      }
    }

    static func variantIndex(isBold: Bool, isItalic: Bool) -> Int {
      (isBold ? 1 : 0) | (isItalic ? 2 : 0)
    }

    private static func disablingLigatures(_ font: NSFont) -> NSFont {
      let settings: [[String: Any]] = ["calt", "clig", "dlig", "hlig", "liga"].map { tag in
        [kCTFontOpenTypeFeatureTag as String: tag, kCTFontOpenTypeFeatureValue as String: 0]
      }
      let descriptor = CTFontDescriptorCreateCopyWithAttributes(
        CTFontCopyFontDescriptor(font as CTFont),
        [kCTFontFeatureSettingsAttribute: settings] as CFDictionary,
      )
      return CTFontCreateCopyWithAttributes(font as CTFont, 0, nil, descriptor) as NSFont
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
