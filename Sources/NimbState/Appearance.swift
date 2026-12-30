// SPDX-License-Identifier: MIT

import HashTreeCollections
import NimbCore

public struct Appearance: Sendable {
  public enum ObservedHighlightName: String, CaseIterable, Sendable {
    case normal = "Normal"
    case normalNC = "NormalNC"
    case normalFloat = "NormalFloat"
    case errorMsg = "ErrorMsg"
    case warningMsg = "WarningMsg"
    case special = "Special"
    case pmenu = "Pmenu"
    case pmenuSel = "PmenuSel"
    case pmenuKind = "PmenuKind"
    case pmenuKindSel = "PmenuKindSel"
    case pmenuExtra = "PmenuExtra"
    case pmenuExtraSel = "PmenuExtraSel"
    case tabLine = "TabLine"
    case tabLineFill = "TabLineFill"
    case tabLineSel = "TabLineSel"
    case statusLine = "StatusLine"
    case statusLineNC = "StatusLineNC"
    case msgSeparator = "MsgSeparator"
    case title = "Title"
    case modeMsg = "ModeMsg"
    case moreMsg = "MoreMsg"
    case winSeparator = "WinSeparator"
    case lineNr = "LineNr"
    case signColumn = "SignColumn"
    case foldColumn = "FoldColumn"
  }

  public var highlights = HighlightTable()
  public var observedHighlights: TreeDictionary<ObservedHighlightName, Int> = [:]
  public var defaultForegroundColor: Color = .black
  public var defaultBackgroundColor: Color = .clear
  public var defaultSpecialColor: Color = .black
  /// false in the half of the cycle that hides blinking text.
  public var isBlinkingTextShown = true

  public init(
    observedHighlights: TreeDictionary<ObservedHighlightName, Int> = [:],
    defaultForegroundColor: Color = .black,
    defaultBackgroundColor: Color = .clear,
    defaultSpecialColor: Color = .black,
  ) {
    self.observedHighlights = observedHighlights
    self.defaultForegroundColor = defaultForegroundColor
    self.defaultBackgroundColor = defaultBackgroundColor
    self.defaultSpecialColor = defaultSpecialColor
  }

  public func observedHighlight(_ name: ObservedHighlightName) -> Highlight? {
    guard let id = observedHighlights[name] else {
      return nil
    }
    return highlights[id]
  }

  public func isItalic(for name: ObservedHighlightName) -> Bool {
    guard
      let id = observedHighlights[name],
      let highlight = highlights[id]
    else {
      return false
    }
    return highlight.isItalic
  }

  public func isBold(for name: ObservedHighlightName) -> Bool {
    guard
      let id = observedHighlights[name],
      let highlight = highlights[id]
    else {
      return false
    }
    return highlight.isBold
  }

  public func foregroundColor(for name: ObservedHighlightName) -> Color {
    guard
      let id = observedHighlights[name],
      let highlight = highlights[id],
      let foregroundColor = highlight.foregroundColor
    else {
      return defaultForegroundColor
    }
    return foregroundColor
  }

  public func backgroundColor(for name: ObservedHighlightName) -> Color {
    guard
      let id = observedHighlights[name],
      let highlight = highlights[id]
    else {
      return defaultBackgroundColor
    }
    return (highlight.backgroundColor ?? defaultBackgroundColor)
      .with(alpha: highlight.backgroundColorAlpha)
  }

  public func specialColor(for name: ObservedHighlightName) -> Color {
    guard
      let id = observedHighlights[name],
      let highlight = highlights[id],
      let specialColor = highlight.specialColor
    else {
      return defaultSpecialColor
    }
    return specialColor
  }

  public func isItalic(for highlightID: Highlight.ID) -> Bool {
    fontTraits(for: highlightID).isItalic
  }

  public func isBold(for highlightID: Highlight.ID) -> Bool {
    fontTraits(for: highlightID).isBold
  }

  public func isReverse(for highlightID: Highlight.ID) -> Bool {
    guard highlightID != .zero, let highlight = highlight(for: highlightID) else {
      return false
    }

    return highlight.isReverse
  }

  public func decorations(for highlightID: Highlight.ID) -> Highlight
    .Decorations
  {
    guard highlightID != .zero, let highlight = highlight(for: highlightID), !isTextHidden(highlight) else {
      return .init()
    }

    return highlight.decorations
  }

  /// Whether text with this highlight leaves only its background.
  public func isTextHidden(for highlightID: Highlight.ID) -> Bool {
    guard highlightID != .zero, let highlight = highlight(for: highlightID) else {
      return false
    }

    return isTextHidden(highlight)
  }

  public func foregroundColor(for highlightID: Highlight.ID) -> Color {
    guard highlightID != .zero, let highlight = highlight(for: highlightID) else {
      return defaultForegroundColor
    }

    var color = highlight.foregroundColor ?? defaultForegroundColor
    var behind = highlight.backgroundColor ?? defaultBackgroundColor
    if highlight.isReverse {
      swap(&color, &behind)
    }
    return highlight.isDim ? color.halfway(to: behind) : color
  }

  public func backgroundColor(for highlightID: Highlight.ID) -> Color {
    guard highlightID != .zero, let highlight = highlight(for: highlightID) else {
      return defaultBackgroundColor
    }

    let color = highlight.isReverse ?
      highlight.foregroundColor ?? defaultForegroundColor :
      highlight.backgroundColor ?? defaultBackgroundColor

    return color.with(alpha: highlight.backgroundColorAlpha)
  }

  /// The background 'cursorline' gives cells with this highlight, and the one
  /// they would have without it.
  public func cursorLineBackground(for highlightID: Highlight.ID) -> (color: Color, under: Color)? {
    guard
      highlightID > 0,
      let highlight = highlights[highlightID],
      highlight.blend == 0,
      let cursorLine = highlight.cursorLine,
      let mark = highlights[cursorLine.id],
      !mark.isReverse,
      let color = mark.backgroundColor,
      color != defaultBackgroundColor
    else {
      return nil
    }
    let column: ObservedHighlightName? =
      switch cursorLine.part {
      case .text: nil
      case .number: .lineNr
      case .sign: .signColumn
      case .fold: .foldColumn
      }
    let under = column.flatMap { observedHighlight($0)?.backgroundColor }
      ?? cursorLine.underID.flatMap { highlights[$0]?.backgroundColor }
      ?? defaultBackgroundColor
    return (color, under)
  }

  public func specialColor(for highlightID: Highlight.ID) -> Color {
    guard highlightID != .zero, let highlight = highlight(for: highlightID) else {
      return defaultSpecialColor
    }

    return highlight.specialColor ?? foregroundColor(for: highlightID)
  }

  func fontTraits(for highlightID: Highlight.ID) -> (isBold: Bool, isItalic: Bool) {
    guard highlightID < 0 else {
      return highlightID == .zero ? (false, false) : highlights.fontTraits(for: highlightID)
    }
    let highlight = highlight(for: highlightID)
    return (highlight?.isBold ?? false, highlight?.isItalic ?? false)
  }

  /// A highlight as Nimb's own panels show it: whatever it leaves unset comes
  /// from NormalFloat instead of the editor. Neovim's IDs are all positive.
  func panelHighlightID(for highlightID: Highlight.ID) -> Highlight.ID {
    highlightID == Highlight.defaultID ? observedHighlights[.normalFloat] ?? Highlight.defaultID : -highlightID
  }

  func panelHighlightID(for name: ObservedHighlightName) -> Highlight.ID {
    panelHighlightID(for: observedHighlights[name] ?? Highlight.defaultID)
  }

  /// Finds 'cursorline' in the info of hl_attr_define, whose last item is on top.
  func cursorLine(in info: [Value]) -> Highlight.CursorLine? {
    var cursorLine: Highlight.CursorLine? = nil
    var underID: Highlight.ID? = nil
    for item in info {
      guard
        case let .dictionary(item) = item,
        let id = item["id"].flatMap(\.integer),
        highlights[id]?.backgroundColor != nil
      else {
        continue
      }
      if case let .string(name) = item["ui_name"], let part = Highlight.CursorLine.Part(rawValue: name) {
        cursorLine = .init(part: part, id: id, underID: underID)
      }
      underID = id
    }
    return cursorLine
  }

  private func isTextHidden(_ highlight: Highlight) -> Bool {
    highlight.isConcealed || highlight.isBlinking && !isBlinkingTextShown
  }

  private func highlight(for highlightID: Highlight.ID) -> Highlight? {
    guard highlightID < 0 else {
      return highlights[highlightID]
    }
    let panel = observedHighlight(.normalFloat)
    guard var highlight = highlights[-highlightID] else {
      return panel
    }
    highlight.foregroundColor = highlight.foregroundColor ?? panel?.foregroundColor
    if highlight.backgroundColor == nil {
      highlight.backgroundColor = panel?.backgroundColor
      highlight.blend = panel?.blend ?? highlight.blend
    }
    return highlight
  }
}

/// Neovim numbers highlights densely from 1, so a lookup is an array index.
public struct HighlightTable: Sendable {
  public private(set) var blinkingIDs = Set<Highlight.ID>()

  private var storage: [Highlight?] = []

  public init() { }

  public subscript(id: Highlight.ID) -> Highlight? {
    get {
      storage.indices.contains(id) ? storage[id] : nil
    }
    set {
      guard id >= 0 else {
        return
      }
      if id >= storage.count {
        guard newValue != nil else {
          return
        }
        storage.append(contentsOf: repeatElement(nil, count: id + 1 - storage.count))
      }
      storage[id] = newValue
      if newValue?.isBlinking == true {
        blinkingIDs.insert(id)
      } else {
        blinkingIDs.remove(id)
      }
    }
  }

  /// Reads the two flags in place, without copying the Highlight around them.
  func fontTraits(for id: Highlight.ID) -> (isBold: Bool, isItalic: Bool) {
    guard storage.indices.contains(id) else {
      return (false, false)
    }
    return (storage[id]?.isBold ?? false, storage[id]?.isItalic ?? false)
  }
}
