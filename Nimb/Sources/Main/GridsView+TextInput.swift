// SPDX-License-Identifier: MIT

import AppKit
import NimbCore
import NimbRendering
import NimbState

extension GridsView {
  /// Looks up the word under the pointer, read from the grid's text, the way
  /// a force click does in a text view.
  func showDefinition(at locationInWindow: NSPoint) {
    guard
      let hit = textHit(at: locationInWindow),
      let word = GridWord.find(in: hit.grid.layout, at: hit.cell)
    else {
      return
    }

    let font = state.font.appKit(
      isBold: state.appearance.isBold(for: word.highlightID),
      isItalic: state.appearance.isItalic(for: word.highlightID),
    )
    // No colour: the system draws the word on its own yellow highlight.
    let text = NSAttributedString(string: word.text, attributes: [.font: font])
    let gridFrame = IntegerRectangle(
      origin: .init(column: word.columns.lowerBound, row: hit.cell.row),
      size: .init(columnsCount: word.columns.count, rowsCount: 1),
    )
    let frame = convert(hit.gridView.windowFrame(forGridFrame: gridFrame), from: nil)
    let placement = GlyphPlacement(font: state.font)
    showDefinition(for: text, at: .init(x: frame.minX + placement.xOffset, y: frame.minY + placement.baseline))
  }

  func updateMarkedTextView() {
    let shown = markedText.length > 0 ? gridViewWithCursor : nil
    for view in [self, commandLineGridsView] where view !== shown?.host {
      view?.markedTextView.isHidden = true
    }
    guard let shown, let cursor = state.cursor else {
      return
    }
    let (host, gridView) = shown
    let markedTextView = host.markedTextView

    let cursorFrame = gridView.windowFrame(forGridFrame: .init(
      origin: cursor.position,
      size: .init(columnsCount: 1, rowsCount: 1),
    ))
    let localFrame = host.convert(cursorFrame, from: nil)
    let textWidth = max(markedText.size().width, state.font.cellWidth)
    markedTextView.frame = .init(
      x: localFrame.minX,
      y: localFrame.minY,
      width: textWidth,
      height: max(markedText.size().height, state.font.cellHeight),
    )
    markedTextView.font = state.font
    markedTextView.text = markedText
    markedTextView.foregroundColor = state.appearance.defaultForegroundColor
    markedTextView.backgroundColor = host === self
      ? state.appearance.defaultBackgroundColor
      : state.appearance.panelBackgroundColor
    markedTextView.isHidden = false
  }

  func clearMarkedText() {
    markedText = .init()
    markedSelectionRange = .init(location: NSNotFound, length: 0)
    for view in [self, commandLineGridsView] {
      view?.markedTextView.text = .init()
      view?.markedTextView.isHidden = true
    }
  }

  private var gridViewWithCursor: (host: GridsView, gridView: GridView)? {
    guard let cursor = state.cursor else {
      return nil
    }
    return [self, commandLineGridsView].lazy
      .compactMap { host in host?.arrangedGridViews[cursor.gridID].map { (host!, $0) } }
      .first
  }
}

extension GridsView: NSTextInputClient {
  public func insertText(_ string: Any, replacementRange _: NSRange) {
    didInterpretKeyEvent = true
    let text = (string as? NSAttributedString)?.string ?? string as? String ?? ""
    clearMarkedText()
    if !text.isEmpty {
      store.api.input(text: text)
    }
  }

  public func setMarkedText(
    _ string: Any,
    selectedRange: NSRange,
    replacementRange _: NSRange,
  ) {
    didInterpretKeyEvent = true
    let attributedText: NSAttributedString =
      if let value = string as? NSAttributedString {
        value
      } else {
        .init(string: string as? String ?? "")
      }

    guard attributedText.length > 0 else {
      clearMarkedText()
      return
    }

    let value = NSMutableAttributedString(
      string: attributedText.string,
      attributes: [
        .font: state.font.appKit(),
        .foregroundColor: state.appearance.defaultForegroundColor.appKit,
        .kern: state.font.letterSpacing,
        .underlineStyle: NSUnderlineStyle.single.rawValue,
      ],
    )
    let range = NSRange(location: 0, length: value.length)
    attributedText.enumerateAttributes(in: range) { attributes, range, _ in
      value.addAttributes(attributes, range: range)
    }
    markedText = value
    markedSelectionRange = selectedRange
    updateMarkedTextView()
  }

  public func unmarkText() {
    clearMarkedText()
  }

  public func selectedRange() -> NSRange {
    markedSelectionRange
  }

  public func markedRange() -> NSRange {
    markedText.length > 0
      ? .init(location: 0, length: markedText.length)
      : .init(location: NSNotFound, length: 0)
  }

  public func hasMarkedText() -> Bool {
    markedText.length > 0
  }

  public func attributedSubstring(
    forProposedRange range: NSRange,
    actualRange: NSRangePointer?,
  )
  -> NSAttributedString? {
    guard markedText.length > 0 else {
      return lookupRow?.attributedSubstring(range, actualRange: actualRange)
    }
    let intersection = NSIntersectionRange(range, markedRange())
    guard intersection.length > 0 else {
      return nil
    }
    actualRange?.pointee = intersection
    return markedText.attributedSubstring(from: intersection)
  }

  public func validAttributesForMarkedText() -> [NSAttributedString.Key] {
    [.underlineStyle, .underlineColor, .markedClauseSegment, .replacementIndex]
  }

  public func firstRect(
    forCharacterRange range: NSRange,
    actualRange: NSRangePointer?,
  )
  -> NSRect {
    if markedText.length == 0, let lookupRow, let window {
      actualRange?.pointee = range
      let frame = lookupRow.windowFrame(of: range)
        .offsetBy(dx: GlyphPlacement(font: state.font).xOffset, dy: 0)
      return window.convertToScreen(frame)
    }
    actualRange?.pointee = markedRange()
    guard
      let cursor = state.cursor,
      let gridView = gridViewWithCursor?.gridView,
      let window
    else {
      return .zero
    }
    let rect = gridView.windowFrame(forGridFrame: .init(
      origin: cursor.position,
      size: .init(columnsCount: 1, rowsCount: 1),
    ))
    return window.convertToScreen(rect)
  }

  public func attributedString() -> NSAttributedString {
    guard markedText.length == 0, let lookupRow else {
      return markedText
    }
    return lookupRow.text
  }

  /// Measured down from the top of the rect firstRect returns, despite what
  /// the documentation suggests.
  public func baselineDeltaForCharacter(at _: Int) -> CGFloat {
    state.font.cellHeight - GlyphPlacement(font: state.font).baseline
  }

  public func windowLevel() -> Int {
    window?.level.rawValue ?? 0
  }

  /// The dictionary lookup asks for the word under the pointer through these
  /// methods, so outside composition they describe the row under it.
  public func characterIndex(for screenPoint: NSPoint) -> Int {
    guard
      markedText.length == 0,
      let window,
      let hit = textHit(at: window.convertPoint(fromScreen: screenPoint)),
      hit.cell.row < hit.grid.layout.rowsCount
    else {
      lookupRow = nil
      return NSNotFound
    }
    let lookupRow = LookupRow(hit: hit, state: state)
    self.lookupRow = lookupRow
    return lookupRow.characterIndex(ofColumn: hit.cell.column)
  }
}

final class MarkedTextView: NSView {
  override var isFlipped: Bool {
    true
  }

  var text = NSAttributedString() {
    didSet { needsDisplay = true }
  }

  var font: Font? = nil
  var foregroundColor = Color.clear

  var backgroundColor = Color.clear {
    didSet { needsDisplay = true }
  }

  override func draw(_ dirtyRect: NSRect) {
    backgroundColor.appKit.setFill()
    dirtyRect.fill()
    if let font {
      setStrokes(of: font, foreground: foregroundColor, background: backgroundColor)
    }
    text.draw(at: .zero)
  }
}

/// One grid row as a string, for the text input client methods the system
/// dictionary lookup goes through.
@MainActor
struct LookupRow {
  var gridView: GridView
  var row: Int
  var text: NSAttributedString

  private var rowText: GridRowText

  init(hit: TextHit, state: State) {
    gridView = hit.gridView
    row = hit.cell.row
    rowText = .init(hit.grid.layout.cells.rowSlice(hit.cell.row))
    text = NSAttributedString(string: rowText.string, attributes: [.font: state.font.appKit()])
  }

  func characterIndex(ofColumn column: Int) -> Int {
    rowText.offset(ofColumn: column) ?? NSNotFound
  }

  func attributedSubstring(_ range: NSRange, actualRange: NSRangePointer?) -> NSAttributedString? {
    let clamped = NSIntersectionRange(range, NSRange(location: 0, length: text.length))
    guard clamped.length > 0 else {
      return nil
    }
    actualRange?.pointee = clamped
    return text.attributedSubstring(from: clamped)
  }

  func windowFrame(of range: NSRange) -> CGRect {
    let columns = rowText.columns(of: range)
    return gridView.windowFrame(forGridFrame: .init(
      origin: .init(column: columns.lowerBound, row: row),
      size: .init(columnsCount: columns.count, rowsCount: 1),
    ))
  }
}

/// Where the renderer puts a glyph within its cell, as GridDrawRuns lays out
/// a run, so overlays drawn by the system land on the grid's own text.
private struct GlyphPlacement {
  var xOffset: CGFloat
  /// Distance from the bottom of the cell to the baseline.
  var baseline: CGFloat

  init(font: Font) {
    let line = CTLineCreateWithAttributedString(
      CFAttributedStringCreate(nil, "M" as CFString, font.attributes())!,
    )
    var ascent: CGFloat = 0
    var descent: CGFloat = 0
    var leading: CGFloat = 0
    CTLineGetTypographicBounds(line, &ascent, &descent, &leading)
    let bounds = CTLineGetBoundsWithOptions(line, [])
    xOffset = (font.cellWidth - bounds.width) / 2
    baseline = (font.cellHeight - bounds.height) / 2 + descent
  }
}
