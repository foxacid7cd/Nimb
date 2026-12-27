// SPDX-License-Identifier: MIT

import AppKit
import NimbCore
import SwiftUI
import Synchronization

public struct GridDrawRuns: Sendable {
  public struct VisibleDrawRun {
    public let drawRun: DrawRun
    public let rect: CGRect
  }

  public struct VisibleRowDrawRun {
    public let drawRuns: [VisibleDrawRun]
  }

  public var rowDrawRuns: [RowDrawRun]
  public var cursorDrawRun: CursorDrawRun? = nil
  public var extraCursorDrawRuns: [CursorDrawRun] = []

  /// Bottom to top.
  public var cursorDrawRuns: [CursorDrawRun] {
    extraCursorDrawRuns + (cursorDrawRun.map { [$0] } ?? [])
  }

  public init(
    rowDrawRuns: [RowDrawRun],
    cursorDrawRun: CursorDrawRun? = nil,
  ) {
    self.rowDrawRuns = rowDrawRuns
    self.cursorDrawRun = cursorDrawRun
  }

  public init(
    layout: GridLayout,
    font: Font,
    appearance: Appearance,
  ) {
    rowDrawRuns = []
    renderDrawRuns(for: layout, font: font, appearance: appearance)
  }

  /// Set reusingOld to false to reshape from scratch. Reuse ignores the font,
  /// so a font change has to bypass it wholesale.
  public mutating func renderDrawRuns(
    for layout: GridLayout,
    font: Font,
    appearance: Appearance,
    reusingOld: Bool = true,
  ) {
    rowDrawRuns = layout.rowLayouts
      .enumerated()
      .map { row, layout in
        .init(
          row: row,
          layout: layout,
          font: font,
          appearance: appearance,
          old: reusingOld && row < rowDrawRuns.count ? rowDrawRuns[row] : nil,
        )
      }
  }

  /// Visits every row overlapping `boundingRect`, top row first, with its
  /// origin. Rows rather than draw runs, so a caller can cache per row.
  public func forEachVisibleRow(
    boundingRect: IntegerRectangle,
    font: Font,
    _ body: (RowDrawRun, CGPoint) -> Void,
  ) {
    let fromRow = max(boundingRect.minRow, 0)
    let toRow = min(boundingRect.maxRow, rowDrawRuns.count)
    guard fromRow < toRow else {
      return
    }

    for row in fromRow ..< toRow {
      body(rowDrawRuns[row], .init(x: 0, y: Double(row) * font.cellHeight))
    }
  }

  public func visibleRowDrawRuns(
    boundingRect: IntegerRectangle,
    font: Font,
    upsideDownTransform: CGAffineTransform,
  )
  -> [VisibleRowDrawRun] {
    let fromRow = max(boundingRect.minRow, 0)
    let toRow = min(boundingRect.maxRow, rowDrawRuns.count)
    guard fromRow < toRow else {
      return []
    }

    return (fromRow ..< toRow).compactMap { row in
      let drawRuns = rowDrawRuns[row].visibleDrawRuns(
        columnsRange: boundingRect.columns,
        at: .init(x: 0, y: Double(row) * font.cellHeight),
        font: font,
        upsideDownTransform: upsideDownTransform,
      )
      guard !drawRuns.isEmpty else {
        return nil
      }
      return VisibleRowDrawRun(drawRuns: drawRuns)
    }
  }
}

public struct RowDrawRun: Sendable {
  /// Identifies one shaped row. The row index cannot, because a scroll moves
  /// RowDrawRun values between slots; the id travels with the content.
  public struct ID: Hashable, Sendable {
    fileprivate var rawValue: UInt64
  }

  private struct PartGlyphs {
    var glyphs: [CGGlyph] = []
    var positions: [CGPoint] = []
    var advances: [CGSize] = []
    var cellSymbols: [Int: GlyphRun.CellSymbol] = [:]
  }

  private static let nextRawID = Atomic<UInt64>(1)

  private static let reuseWindow = 3

  /// Fresh on every construction, preserved by assignment, so an unchanged id
  /// means unchanged geometry.
  public var id: ID = RowDrawRun.makeID()
  public var drawRuns: [DrawRun]

  public init(
    id: ID = RowDrawRun.makeID(),
    drawRuns: [DrawRun],
  ) {
    self.id = id
    self.drawRuns = drawRuns
  }

  public init(
    row: Int,
    layout: RowLayout,
    font: Font,
    appearance: Appearance,
    old: RowDrawRun?,
  ) {
    var drawRuns = layout.parts.map { part in
      let traits = appearance.fontTraits(for: part.highlightID)
      return DrawRun(
        rowPartContent: part.content,
        highlightID: part.highlightID,
        originColumn: part.originColumn,
        isBold: traits.isBold,
        isItalic: traits.isItalic,
      )
    }

    let isLigaturesEnabled = font.isLigaturesEnabled
    var oldIndex = 0
    var start = 0
    while start < drawRuns.count {
      var end = start + 1
      defer { start = end }
      guard !drawRuns[start].rowPartContent.isWhitespace else {
        continue
      }
      if isLigaturesEnabled, drawRuns[start].canShareGlyphShaping {
        while
          end < drawRuns.count,
          drawRuns[end].canShareGlyphShaping,
          drawRuns[end].isBold == drawRuns[start].isBold,
          drawRuns[end].isItalic == drawRuns[start].isItalic
        {
          end += 1
        }
      }
      if end - start > 1 {
        Self.shapeTextParts(&drawRuns, range: start ..< end, font: font)
        continue
      }
      let part = drawRuns[start]

      // Parts keep their order, so an unchanged part sits at or just past the
      // previous match: an edit earlier in the row shifts it by a part or two.
      var reusedIndex: Int?
      if let old {
        for candidate in oldIndex ..< min(oldIndex + Self.reuseWindow, old.drawRuns.endIndex)
          where old.drawRuns[candidate].shouldBeReused(for: layout.parts[start], isBold: part.isBold, isItalic: part.isItalic)
        {
          reusedIndex = candidate
          oldIndex = candidate + 1
          break
        }
      }
      if let reusedIndex, let old {
        drawRuns[start].glyphRuns = old.drawRuns[reusedIndex].glyphRuns
      } else {
        drawRuns[start].glyphRuns = DrawRun(
          rowPartContent: part.rowPartContent,
          originColumn: part.originColumn,
          highlightID: part.highlightID,
          font: font,
          isBold: part.isBold,
          isItalic: part.isItalic,
        ).glyphRuns
      }
    }
    self.drawRuns = drawRuns
  }

  public static func makeID() -> ID {
    .init(rawValue: nextRawID.wrappingAdd(1, ordering: .relaxed).oldValue)
  }

  private static func shapeTextParts(_ drawRuns: inout [DrawRun], range: Range<Int>, font: Font) {
    let shapingColumns = drawRuns[range.lowerBound].originColumn ..< drawRuns[range.upperBound - 1].columnsRange.upperBound
    let glyphRunsByPart: [[GlyphRun]]
    if shapingColumns.count > DrawRun.maxCachedCellsCount {
      glyphRunsByPart = glyphRunsShapedTogether(Array(drawRuns[range]), font: font)
    } else {
      let hash = SharedShaping.hash(of: drawRuns, range: range, font: font)
      if let cached = SharedShapingCache.shared.glyphRuns(for: drawRuns, range: range, font: font, hash: hash) {
        glyphRunsByPart = cached
      } else {
        let parts = Array(drawRuns[range])
        glyphRunsByPart = glyphRunsShapedTogether(parts, font: font)
        SharedShapingCache.shared.store(.init(parts: parts, font: font, glyphRunsByPart: glyphRunsByPart), hash: hash)
      }
    }
    for (index, glyphRuns) in zip(range, glyphRunsByPart) {
      drawRuns[index].glyphRuns = glyphRuns
      drawRuns[index].shapingColumns = shapingColumns
    }
  }

  private static func glyphRunsShapedTogether(_ parts: [DrawRun], font: Font) -> [[GlyphRun]] {
    let text = parts.reduce(into: "") { text, part in
      if case let .text(partText, _, _) = part.rowPartContent {
        text += partText
      }
    }
    let columnsCount = parts.reduce(0) { $0 + $1.columnsCount }
    let shaped = DrawRun(
      rowPartContent: .text(text, cellsCount: columnsCount, isDoubleWidth: false),
      originColumn: 0,
      highlightID: 0,
      font: font,
      isBold: parts[0].isBold,
      isItalic: parts[0].isItalic,
      recordsStringIndices: true,
    )
    let glyphRuns = shaped.glyphRuns ?? []

    var partAndColumnByUTF16: [(part: Int, column: Int)] = []
    partAndColumnByUTF16.reserveCapacity(text.utf16.count)
    let isASCII = text.utf8.count == columnsCount
    for (offset, part) in parts.enumerated() {
      if isASCII {
        for column in 0 ..< part.columnsCount {
          partAndColumnByUTF16.append((offset, column))
        }
      } else if case let .text(partText, _, _) = part.rowPartContent {
        for (column, character) in partText.enumerated() {
          partAndColumnByUTF16.append(
            contentsOf: repeatElement((offset, column), count: character.utf16.count),
          )
        }
      }
    }

    var glyphRunsByPart = [[GlyphRun]](repeating: [], count: parts.count)
    for glyphRun in glyphRuns {
      var byPart = [PartGlyphs](repeating: .init(), count: parts.count)
      for (index, stringIndex) in glyphRun.stringIndices.enumerated()
        where partAndColumnByUTF16.indices.contains(stringIndex)
      {
        let (partIndex, localColumn) = partAndColumnByUTF16[stringIndex]
        let columnOffset = parts[partIndex].originColumn - parts[0].originColumn
        byPart[partIndex].glyphs.append(glyphRun.glyphs[index])
        byPart[partIndex].positions.append(.init(
          x: glyphRun.positions[index].x - CGFloat(columnOffset) * font.cellWidth,
          y: glyphRun.positions[index].y,
        ))
        byPart[partIndex].advances.append(glyphRun.advances[index])
        if let symbol = glyphRun.cellSymbols?[index] {
          byPart[partIndex].cellSymbols[byPart[partIndex].glyphs.count - 1] = .init(
            scalar: symbol.scalar,
            column: localColumn,
            columnsCount: symbol.columnsCount,
          )
        }
      }
      for partIndex in parts.indices where !byPart[partIndex].glyphs.isEmpty {
        let glyphs = byPart[partIndex]
        glyphRunsByPart[partIndex].append(.init(
          appKitFont: glyphRun.appKitFont,
          textMatrix: glyphRun.textMatrix,
          glyphs: glyphs.glyphs,
          positions: glyphs.positions,
          advances: glyphs.advances,
          cellSymbols: glyphs.cellSymbols.isEmpty ? nil : glyphs.cellSymbols,
        ))
      }
    }
    return glyphRunsByPart
  }

  public func forEachVisibleDrawRun(
    columnsRange: Range<Int>,
    at origin: CGPoint,
    font: Font,
    upsideDownTransform: CGAffineTransform,
    _ body: (DrawRun, CGRect) -> Void,
  ) {
    for index in drawRuns.indices {
      let drawRun = drawRuns[index]
      guard drawRun.overlapsForDrawing(columnsRange) else {
        continue
      }
      body(drawRun, drawRun.rect(at: origin, font: font, upsideDownTransform: upsideDownTransform))
    }
  }

  func sharedShapingColumns(overlapping columns: Range<Int>) -> Range<Int>? {
    var sharedColumns: Range<Int>?
    for drawRun in drawRuns {
      guard let shapingColumns = drawRun.shapingColumns, shapingColumns.overlaps(columns) else {
        continue
      }
      sharedColumns = sharedColumns.map {
        min($0.lowerBound, shapingColumns.lowerBound) ..< max($0.upperBound, shapingColumns.upperBound)
      } ?? shapingColumns
    }
    return sharedColumns
  }

  func visibleDrawRuns(
    columnsRange: Range<Int>,
    at origin: CGPoint,
    font: Font,
    upsideDownTransform: CGAffineTransform,
  )
  -> [GridDrawRuns.VisibleDrawRun] {
    drawRuns.compactMap { drawRun in
      guard drawRun.overlapsForDrawing(columnsRange) else {
        return nil
      }

      return .init(
        drawRun: drawRun,
        rect: drawRun.rect(at: origin, font: font, upsideDownTransform: upsideDownTransform),
      )
    }
  }
}

public struct DrawRun: Sendable {
  /// Runs longer than this are shaped every time: less likely to recur
  /// verbatim, more expensive to keep.
  fileprivate static let maxCachedCellsCount = 64

  public var rowPartContent: RowPartContent
  public var highlightID: Highlight.ID
  public var originColumn: Int
  public var glyphRuns: [GlyphRun]? = nil
  /// What the glyphs were shaped for, so reuse can tell whether they still
  /// apply. Defaulted because the whitespace case draws no glyphs at all.
  public var isBold: Bool = false
  public var isItalic: Bool = false

  var shapingColumns: Range<Int>? = nil

  public var columnsCount: Int {
    rowPartContent.columnsCount
  }

  public var columnsRange: Range<Int> {
    originColumn ..< originColumn + columnsCount
  }

  fileprivate var canShareGlyphShaping: Bool {
    if case let .text(_, _, isDoubleWidth) = rowPartContent {
      return !isDoubleWidth
    }
    return false
  }

  public init(
    rowPartContent: RowPartContent,
    highlightID: Highlight.ID,
    originColumn: Int,
    glyphRuns: [GlyphRun]? = nil,
    isBold: Bool = false,
    isItalic: Bool = false,
    shapingColumns: Range<Int>? = nil,
  ) {
    self.rowPartContent = rowPartContent
    self.highlightID = highlightID
    self.originColumn = originColumn
    self.glyphRuns = glyphRuns
    self.isBold = isBold
    self.isItalic = isItalic
    self.shapingColumns = shapingColumns
  }

  public init(
    rowPartContent: RowPartContent,
    originColumn: Int,
    highlightID: Highlight.ID,
    font: Font,
    isBold: Bool,
    isItalic: Bool,
    recordsStringIndices: Bool = false,
  ) {
    // Cache any run that fits. The miss path below runs CoreText typesetting,
    // and a code buffer repeats the same identifiers constantly.
    let cacheKey: GlobalDrawRunsCache.Key? =
      if
        case let .text(_, cellsCount, _) = rowPartContent,
        cellsCount <= Self.maxCachedCellsCount
      {
        .init(
          content: rowPartContent,
          font: font,
          isBold: isBold,
          isItalic: isItalic,
          recordsStringIndices: recordsStringIndices,
        )
      } else {
        nil
      }
    if let cacheKey, let cachedDrawRun = GlobalDrawRunsCache.shared.drawRun(for: cacheKey) {
      // originColumn and highlightID are overwritten by the caller, and the
      // glyphs depend only on what the key covers, so sharing is safe.
      self = cachedDrawRun
    } else if case let .text(text, cellsCount, isDoubleWidth) = rowPartContent {
      let appKitFont = font.appKit(
        isBold: isBold,
        isItalic: isItalic,
        isDoubleWidth: isDoubleWidth,
      )

      // CFAttributedString with a prebuilt attribute dictionary: a Swift
      // dictionary literal is bridged to an NSDictionary on every call.
      let attributedString = CFAttributedStringCreate(
        nil,
        text as CFString,
        font.attributes(isBold: isBold, isItalic: isItalic, isDoubleWidth: isDoubleWidth),
      )!

      let ctTypesetter = CTTypesetterCreateWithAttributedStringAndOptions(
        attributedString,
        nil,
      )!
      let ctLine = CTTypesetterCreateLine(ctTypesetter, .init())

      var ascent: CGFloat = 0
      var descent: CGFloat = 0
      var leading: CGFloat = 0
      CTLineGetTypographicBounds(ctLine, &ascent, &descent, &leading)
      let bounds = CTLineGetBoundsWithOptions(ctLine, [])

      // A wide character is centered in its two cells by its own advance;
      // the filler after it would pull it left.
      let xOffset =
        if isDoubleWidth, let first = text.first {
          (2 * font.cellWidth - CTLineGetOffsetForStringIndex(ctLine, first.utf16.count, nil)) / 2
        } else {
          (font.cellWidth - bounds.width / Double(cellsCount)) / 2
        }
      // The font's leading rather than the line's, which only counts it when a
      // glyph of that font is in the run: a wide character's filler came
      // and went with the highlight, moving the character up and down.
      let yOffset = (font.cellHeight - (ascent + descent + CTFontGetLeading(appKitFont))) / 2 + descent
      let offset = CGPoint(x: xOffset, y: yOffset)

      // Walked as a CFArray rather than bridged with `as! [CTRun]`, which
      // allocates a Swift array and dynamic-casts every element.
      var cellSymbols: [Int: GlyphRun.CellSymbol] = [:]
      if text.utf8.contains(where: { $0 == 0xE2 || $0 == 0xEE }) {
        var utf16Offset = 0
        for (column, character) in text.enumerated() {
          let scalars = character.unicodeScalars
          if
            scalars.count == 1, let scalar = scalars.first,
            (0x2500 ... 0x259F).contains(scalar.value) || (0xE0B0 ... 0xE0B7).contains(scalar.value)
          {
            cellSymbols[utf16Offset] = .init(
              scalar: scalar.value,
              column: column,
              columnsCount: isDoubleWidth && column == 0 ? cellsCount : 1,
            )
          }
          utf16Offset += character.utf16.count
        }
      }

      let ctRuns = CTLineGetGlyphRuns(ctLine)
      let ctRunsCount = CFArrayGetCount(ctRuns)

      var glyphRuns = [GlyphRun]()
      glyphRuns.reserveCapacity(ctRunsCount)

      for ctRunIndex in 0 ..< ctRunsCount {
        let ctRun = unsafeBitCast(
          CFArrayGetValueAtIndex(ctRuns, ctRunIndex),
          to: CTRun.self,
        )
        let glyphCount = CTRunGetGlyphCount(ctRun)
        guard glyphCount > 0 else {
          continue
        }

        let glyphs =
          [CGGlyph](unsafeUninitializedCapacity: glyphCount)
        { buffer, initializedCount in
          CTRunGetGlyphs(ctRun, .init(), buffer.baseAddress!)
          initializedCount = glyphCount
        }

        // Offset in place. Reading the positions and then mapping over them
        // built a second array per run.
        let positions =
          [CGPoint](unsafeUninitializedCapacity: glyphCount)
        { buffer, initializedCount in
          CTRunGetPositions(ctRun, .init(), buffer.baseAddress!)
          for index in 0 ..< glyphCount {
            buffer[index] = buffer[index] + offset
          }
          initializedCount = glyphCount
        }

        let advances =
          [CGSize](unsafeUninitializedCapacity: glyphCount)
        { buffer, initializedCount in
          CTRunGetAdvances(ctRun, .init(), buffer.baseAddress!)
          initializedCount = glyphCount
        }

        // Read straight out of the CFDictionary, since casting it bridges the
        // whole thing to look up one entry.
        let attributesFont = CFDictionaryGetValue(
          CTRunGetAttributes(ctRun),
          Unmanaged.passUnretained(kCTFontAttributeName).toOpaque(),
        )
        .map { Unmanaged<NSFont>.fromOpaque($0).takeUnretainedValue() }

        var stringIndices: [CFIndex] = []
        if recordsStringIndices || !cellSymbols.isEmpty {
          stringIndices = [CFIndex](unsafeUninitializedCapacity: glyphCount) { buffer, count in
            CTRunGetStringIndices(ctRun, .init(), buffer.baseAddress!)
            count = glyphCount
          }
        }
        var symbols: [Int: GlyphRun.CellSymbol]? = nil
        if !cellSymbols.isEmpty {
          for (index, stringIndex) in stringIndices.enumerated() {
            if let symbol = cellSymbols[stringIndex] {
              if symbols == nil {
                symbols = [:]
              }
              symbols?[index] = symbol
            }
          }
        }

        glyphRuns.append(
          .init(
            appKitFont: attributesFont ?? appKitFont,
            textMatrix: CTRunGetTextMatrix(ctRun),
            glyphs: glyphs,
            positions: positions,
            advances: advances,
            cellSymbols: symbols,
            stringIndices: recordsStringIndices ? stringIndices : [],
          ),
        )
      }

      let drawRun = DrawRun(
        rowPartContent: rowPartContent,
        highlightID: highlightID,
        originColumn: originColumn,
        glyphRuns: glyphRuns,
        isBold: isBold,
        isItalic: isItalic,
      )
      if let cacheKey {
        GlobalDrawRunsCache.shared.store(drawRun, forKey: cacheKey)
      }
      self = drawRun
    } else {
      self.init(
        rowPartContent: rowPartContent,
        highlightID: highlightID,
        originColumn: originColumn,
        glyphRuns: nil,
        isBold: isBold,
        isItalic: isItalic,
      )
    }
  }

  /// The view rect this run occupies, given the origin of its row.
  public func rect(
    at origin: CGPoint,
    font: Font,
    upsideDownTransform: CGAffineTransform,
  )
  -> CGRect {
    CGRect(
      x: Double(columnsRange.lowerBound) * font.cellWidth + origin.x,
      y: origin.y,
      width: Double(columnsRange.count) * font.cellWidth,
      height: font.cellHeight,
    )
    .applying(upsideDownTransform)
  }

  public func drawBackground(
    to context: CGContext,
    at origin: CGPoint,
    font: Font,
    appearance: Appearance,
  ) {
    let rect = CGRect(
      origin: origin,
      size: .init(
        width: Double(rowPartContent.columnsCount) * font.cellWidth,
        height: font.cellHeight,
      ),
    )
    context.setFillColor(appearance.backgroundColor(for: highlightID).cg)
    context.fill([rect])
  }

  public func drawForeground(
    to context: CGContext,
    at rect: CGRect,
    font: Font,
    appearance: Appearance,
  ) {
    guard case let .text(_, cellsCount, _) = rowPartContent, let glyphRuns, !appearance.isTextHidden(for: highlightID) else {
      return
    }

    let decorations = appearance.decorations(for: highlightID)
    let specialColor = appearance.specialColor(for: highlightID)
    let specialCGColor = specialColor.cg

    context.setLineWidth(1)
    context.setStrokeColor(specialCGColor)

    if decorations.isStrikethrough {
      let strikethroughY = rect.height / 2 + rect.origin.y

      context.beginPath()
      context.move(to: .init(x: rect.minX, y: strikethroughY))
      context.addLine(to: .init(x: rect.maxX, y: strikethroughY))
      context.drawPath(using: .stroke)
    }

    if decorations.isOverline {
      let overlineY = rect.maxY - 0.5

      context.beginPath()
      context.move(to: .init(x: rect.minX, y: overlineY))
      context.addLine(to: .init(x: rect.maxX, y: overlineY))
      context.drawPath(using: .stroke)
    }

    let underlineY = rect.origin.y + 0.5

    if decorations.isUnderline || decorations.isUnderdashed || decorations.isUnderdotted {
      context.beginPath()
      if decorations.isUnderdashed {
        context.setLineDash(phase: 0.5, lengths: [2, 2])
      } else if decorations.isUnderdotted {
        context.setLineDash(phase: 0.5, lengths: [1, 1])
      }
      context.move(to: .init(x: rect.minX, y: underlineY))
      context.addLine(to: .init(x: rect.maxX, y: underlineY))
      context.drawPath(using: .stroke)
    } else if decorations.isUnderdouble {
      context.beginPath()
      context.move(to: .init(x: rect.minX, y: underlineY))
      context.addLine(to: .init(x: rect.maxX, y: underlineY))
      context.move(to: .init(x: rect.minX, y: underlineY + 3))
      context.addLine(to: .init(x: rect.maxX, y: underlineY + 3))
      context.drawPath(using: .stroke)
    } else if decorations.isUndercurl {
      context.beginPath()

      let widthDivider = 3

      let xStep = font.cellWidth / Double(widthDivider)
      let pointsCount = cellsCount * widthDivider + 1

      let oddUnderlineY = underlineY + 3
      let evenUnderlineY = underlineY

      context.move(to: .init(x: rect.minX, y: evenUnderlineY))
      for index in 1 ..< pointsCount {
        let isEven = index.isMultiple(of: 2)

        context.addLine(
          to: .init(
            x: rect.minX + Double(index) * xStep,
            y: isEven ? evenUnderlineY : oddUnderlineY,
          ),
        )
      }
      context.drawPath(using: .stroke)
    }

    context.setTextDrawingMode(.fill)
    context.setFillColor(appearance.foregroundColor(for: highlightID).cg)

    for glyphRun in glyphRuns {
      context.textMatrix = glyphRun.textMatrix
      context.textPosition = rect.origin
      CTFontDrawGlyphs(
        glyphRun.appKitFont,
        glyphRun.glyphs,
        glyphRun.positions,
        glyphRun.glyphs.count,
        context,
      )
    }
  }

  public func shouldBeReused(for rowPart: RowPart, isBold: Bool, isItalic: Bool) -> Bool {
    // Glyphs are shaped for a specific weight and slant, so unchanged text
    // still has to be reshaped when its highlight turns bold or italic.
    shapingColumns == nil
      && rowPart.columnsCount == columnsCount
      && self.isBold == isBold
      && self.isItalic == isItalic
      && !rowPart.content.isWhitespace
      && rowPart.content == rowPartContent
  }

  fileprivate func overlapsForDrawing(_ columns: Range<Int>) -> Bool {
    (shapingColumns ?? columnsRange).overlaps(columns)
  }
}

/// Unchecked only because `appKitFont: NSFont` is thread safe but not
/// annotated Sendable. Everything else here is a value type.
public struct GlyphRun: @unchecked Sendable {
  public struct CellSymbol: Sendable {
    public let scalar: UInt32
    public let column: Int
    public let columnsCount: Int
  }

  public var appKitFont: NSFont
  public var textMatrix: CGAffineTransform
  public var glyphs: [CGGlyph]
  public var positions: [CGPoint]
  public var advances: [CGSize]
  public var cellSymbols: [Int: CellSymbol]? = nil

  fileprivate var stringIndices: [Int] = []

  public init(
    appKitFont: NSFont,
    textMatrix: CGAffineTransform,
    glyphs: [CGGlyph],
    positions: [CGPoint],
    advances: [CGSize],
    cellSymbols: [Int: CellSymbol]? = nil,
    stringIndices: [Int] = [],
  ) {
    self.appKitFont = appKitFont
    self.textMatrix = textMatrix
    self.glyphs = glyphs
    self.positions = positions
    self.advances = advances
    self.cellSymbols = cellSymbols
    self.stringIndices = stringIndices
  }
}

public struct CursorDrawRun: Sendable {
  public struct Colors: Sendable {
    public var foreground: Color
    public var background: Color
  }

  public var origin: IntegerPoint
  public var columnsCount: Int
  public var style: CursorStyle
  public var cellFrame: CGRect
  public var highlightID: Highlight.ID
  public var parentOrigin: IntegerPoint
  public var parentDrawRun: DrawRun
  public var shouldDrawParentText: Bool
  /// The glyphs of the whole shaped group under the cursor, relative to
  /// `parentOrigin`. A ligature can extend into a neighbouring part.
  public var parentGlyphRuns: [GlyphRun]? = nil
  /// Instead of the highlight's.
  public var ownColors: Colors? = nil

  public var rectangle: IntegerRectangle {
    .init(
      origin: origin,
      size: .init(
        columnsCount: columnsCount,
        rowsCount: 1,
      ),
    )
  }

  /// A window that is not taking keys gets an outlined block rather than a
  /// filled one, so it does not look like it is. Only the block shape:
  /// hollowing a bar leaves nothing to see.
  public var isHollowWhenInactive: Bool {
    style.cursorShape == .block
  }

  public init(
    origin: IntegerPoint,
    columnsCount: Int,
    style: CursorStyle,
    cellFrame: CGRect,
    highlightID: Highlight.ID,
    parentOrigin: IntegerPoint,
    parentDrawRun: DrawRun,
    shouldDrawParentText: Bool,
    parentGlyphRuns: [GlyphRun]? = nil,
  ) {
    self.origin = origin
    self.columnsCount = columnsCount
    self.style = style
    self.cellFrame = cellFrame
    self.highlightID = highlightID
    self.parentOrigin = parentOrigin
    self.parentDrawRun = parentDrawRun
    self.shouldDrawParentText = shouldDrawParentText
    self.parentGlyphRuns = parentGlyphRuns
  }

  init?(
    layout: GridLayout,
    rowDrawRuns: [RowDrawRun],
    origin: IntegerPoint,
    columnsCount: Int,
    style: CursorStyle,
    font: Font,
    appearance: Appearance,
  ) {
    // Neovim can place the cursor on a row this grid does not have yet, so
    // fail rather than trap; the next cursor_goto puts it back.
    guard rowDrawRuns.indices.contains(origin.row) else {
      return nil
    }

    var parentOrigin: IntegerPoint?
    var parentDrawRun: DrawRun?
    var cursorColumnsRange: Range<Int>?

    var rowPartCellsCount = 0

    drawRunsLoop:
      for drawRun in rowDrawRuns[origin.row].drawRuns
    {
      if drawRun.columnsRange.contains(origin.column) {
        parentOrigin = .init(
          column: drawRun.originColumn,
          row: origin.row,
        )
        parentDrawRun = drawRun
        switch drawRun.rowPartContent {
        case let .text(text, _, isDoubleWidth):
          for (characterIndex, _) in text.enumerated() {
            let lowerBound = rowPartCellsCount + characterIndex
            // Only a wide part's first character covers two columns; the
            // filler that may follow it covers one, same as any other.
            let isWide = isDoubleWidth && characterIndex == 0
            let upperBound = lowerBound + (isWide ? 2 : 1)
            let range = lowerBound ..< upperBound
            if range.contains(origin.column) {
              cursorColumnsRange = range
              break drawRunsLoop
            }
          }

        case .whitespace:
          cursorColumnsRange = origin.column ..< origin.column + 1
          break drawRunsLoop
        }
        logger.fault("inconsistency error")
        break
      }

      rowPartCellsCount += drawRun.columnsCount
    }
    guard
      let parentOrigin,
      let parentDrawRun,
      let cursorColumnsRange,
      let cellFrame = style.cellFrame(
        columnsCount: cursorColumnsRange.count,
        font: font,
      )
    else {
      logger.fault("inconsistency error")
      return nil
    }
    self = .init(
      origin: origin,
      columnsCount: columnsCount,
      style: style,
      cellFrame: cellFrame,
      highlightID: style.attrID ?? Highlight.defaultID,
      parentOrigin: parentOrigin,
      parentDrawRun: parentDrawRun,
      shouldDrawParentText: style.shouldDrawParentText,
      parentGlyphRuns: style.shouldDrawParentText ? Self.glyphRunsUnderCursor(
        in: rowDrawRuns[origin.row].drawRuns,
        parent: parentDrawRun,
        cellWidth: font.cellWidth,
      ) : nil,
    )
  }

  private static func glyphRunsUnderCursor(
    in drawRuns: [DrawRun],
    parent: DrawRun,
    cellWidth: Double,
  )
  -> [GlyphRun]? {
    guard let shapingColumns = parent.shapingColumns else {
      return nil
    }
    var glyphRuns: [GlyphRun] = []
    for drawRun in drawRuns where shapingColumns.contains(drawRun.originColumn) {
      let columnOffset = drawRun.originColumn - parent.originColumn
      guard let runs = drawRun.glyphRuns else {
        continue
      }
      for run in runs {
        var run = run
        if columnOffset != 0 {
          let shift = CGFloat(columnOffset) * cellWidth
          run.positions = run.positions.map { CGPoint(x: $0.x + shift, y: $0.y) }
          run.cellSymbols = run.cellSymbols?.mapValues { symbol in
            .init(
              scalar: symbol.scalar,
              column: symbol.column + columnOffset,
              columnsCount: symbol.columnsCount,
            )
          }
        }
        glyphRuns.append(run)
      }
    }
    return glyphRuns
  }

  public mutating func updateParent(
    with layout: GridLayout,
    rowDrawRuns: [RowDrawRun],
    font: Font,
  ) {
    // Same trap as in init: this is reached from a scroll, whose rectangle can
    // name rows the grid no longer has.
    guard rowDrawRuns.indices.contains(origin.row) else {
      return
    }

    var currentColumn = 0
    for drawRun in rowDrawRuns[origin.row].drawRuns {
      if drawRun.columnsRange.contains(origin.column) {
        parentOrigin = .init(column: currentColumn, row: origin.row)
        parentDrawRun = drawRun
      }
      currentColumn += drawRun.columnsCount
    }
    parentGlyphRuns = shouldDrawParentText ? Self.glyphRunsUnderCursor(
      in: rowDrawRuns[origin.row].drawRuns,
      parent: parentDrawRun,
      cellWidth: font.cellWidth,
    ) : nil
  }

  /// attr_id 0 means "swap the foreground and background colors", and the
  /// colors it swaps are the ones of the cell the cursor is over. Taking the
  /// default pair instead loses whatever the text under it was highlighted in.
  public func colors(with appearance: Appearance)
    -> (foreground: Color, background: Color)
  {
    if let ownColors {
      return (ownColors.foreground, ownColors.background)
    }
    guard highlightID != .zero else {
      return (
        foreground: appearance.backgroundColor(for: parentDrawRun.highlightID),
        background: appearance.foregroundColor(for: parentDrawRun.highlightID),
      )
    }
    return (
      foreground: appearance.foregroundColor(for: highlightID),
      background: appearance.backgroundColor(for: highlightID),
    )
  }

  /// The four edges of `rect`, each `thickness` thick, drawn instead of filling
  /// it. They overlap at the corners, which costs nothing at one pixel.
  public func outlineRects(of rect: CGRect, thickness: CGFloat) -> [CGRect] {
    let thickness = min(thickness, min(rect.width, rect.height) / 2)
    return [
      .init(x: rect.minX, y: rect.minY, width: rect.width, height: thickness),
      .init(x: rect.minX, y: rect.maxY - thickness, width: rect.width, height: thickness),
      .init(x: rect.minX, y: rect.minY, width: thickness, height: rect.height),
      .init(x: rect.maxX - thickness, y: rect.minY, width: thickness, height: rect.height),
    ]
  }

  public func draw(
    to context: CGContext,
    font: Font,
    appearance: Appearance,
    upsideDownTransform: CGAffineTransform,
    isWindowKey: Bool,
  ) {
    let (cursorForegroundColor, cursorBackgroundColor) = colors(with: appearance)
    let isHollow = !isWindowKey && isHollowWhenInactive

    let offset = origin * font.cellSize
    let rect = cellFrame
      .offsetBy(dx: offset.x, dy: offset.y)
      .applying(upsideDownTransform)

    context.setAllowsAntialiasing(false)
    context.setShouldAntialias(false)

    context.setFillColor(cursorBackgroundColor.cg)
    context.fill(isHollow ? outlineRects(of: rect, thickness: 1) : [rect])

    // A hollow cursor leaves the row's own text showing through, so there is
    // nothing to redraw in the swapped colour.
    if
      !isHollow,
      shouldDrawParentText,
      !appearance.isTextHidden(for: parentDrawRun.highlightID),
      let glyphRuns = parentGlyphRuns ?? parentDrawRun.glyphRuns
    {
      context.clip(to: [rect])

      context.setFillColor(cursorForegroundColor.cg)

      let parentRectangle = IntegerRectangle(
        origin: .init(column: parentOrigin.column, row: parentOrigin.row),
        size: .init(
          columnsCount: parentDrawRun.columnsCount,
          rowsCount: 1,
        ),
      )
      let parentRect = (parentRectangle * font.cellSize)
        .applying(upsideDownTransform)

      context.setAllowsAntialiasing(true)
      context.setShouldAntialias(true)

      for glyphRun in glyphRuns {
        context.textMatrix = glyphRun.textMatrix
        context.textPosition = parentRect.origin
        CTFontDrawGlyphs(
          glyphRun.appKitFont,
          glyphRun.glyphs,
          glyphRun.positions,
          glyphRun.glyphs.count,
          context,
        )
      }
    }
  }
}

public final class GlobalDrawRunsCache: Sendable {
  /// The full identity of a shaped run, so Dictionary compares real keys
  /// rather than letting a hash collision swap two runs' glyphs.
  /// The font by identity, as Font compares, so a lookup retains no NSFont.
  public struct Key: Hashable, Sendable {
    public var content: RowPartContent
    public var fontID: Int
    public var wideFontID: Int? = nil
    public var lineSpace: Double
    public var isBold: Bool
    public var isItalic: Bool
    public var isLigaturesEnabled: Bool

    private var recordsStringIndices: Bool

    /// Computed once, so a lookup hashes one word instead of the whole text.
    private var contentHash: UInt64

    public init(
      content: RowPartContent,
      font: Font,
      isBold: Bool,
      isItalic: Bool,
      recordsStringIndices: Bool = false,
    ) {
      self.content = content
      fontID = font.id
      wideFontID = font.wideID
      lineSpace = font.lineSpace
      self.isBold = isBold
      self.isItalic = isItalic
      isLigaturesEnabled = font.isLigaturesEnabled
      self.recordsStringIndices = recordsStringIndices
      contentHash = content.fnv1aHash
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
      lhs.contentHash == rhs.contentHash
        && lhs.fontID == rhs.fontID
        && lhs.wideFontID == rhs.wideFontID
        && lhs.isBold == rhs.isBold
        && lhs.isItalic == rhs.isItalic
        && lhs.isLigaturesEnabled == rhs.isLigaturesEnabled
        && lhs.recordsStringIndices == rhs.recordsStringIndices
        && lhs.lineSpace == rhs.lineSpace
        && lhs.content.isIdentical(to: rhs.content)
    }

    public func hash(into hasher: inout Hasher) {
      hasher.combine(contentHash)
    }
  }

  public static let shared = GlobalDrawRunsCache()

  private let storage = Mutex(GenerationalCache<Key, DrawRun>(capacity: 4096))

  public func drawRun(for key: Key) -> DrawRun? {
    storage.withLock { $0.value(forKey: key) }
  }

  public func store(_ drawRun: DrawRun, forKey key: Key) {
    storage.withLock { $0.insert(drawRun, forKey: key) }
  }
}

/// Two generations rather than a true LRU, so insertion, lookup and eviction
/// are all O(1). Anything used this generation survives the next rollover.
private struct GenerationalCache<Key: Hashable & Sendable, Value: Sendable>: Sendable {
  /// Per generation, so the resident set is at most twice this.
  let capacity: Int

  private var current: [Key: Value] = [:]
  private var previous: [Key: Value] = [:]

  init(capacity: Int) {
    self.capacity = capacity
  }

  mutating func value(forKey key: Key) -> Value? {
    if let value = current[key] {
      return value
    }
    guard let value = previous[key] else {
      return nil
    }
    insert(value, forKey: key)
    return value
  }

  mutating func insert(_ value: Value, forKey key: Key) {
    current[key] = value
    if current.count > capacity {
      previous = current
      current = [:]
    }
  }
}

private struct SharedShaping: Sendable {
  var contents: [RowPartContent]
  var fontID: Int
  var lineSpace: Double
  var isBold: Bool
  var isItalic: Bool
  var glyphRunsByPart: [[GlyphRun]]

  init(parts: [DrawRun], font: Font, glyphRunsByPart: [[GlyphRun]]) {
    contents = parts.map(\.rowPartContent)
    fontID = font.id
    lineSpace = font.lineSpace
    isBold = parts[0].isBold
    isItalic = parts[0].isItalic
    self.glyphRunsByPart = glyphRunsByPart
  }

  static func hash(of drawRuns: [DrawRun], range: Range<Int>, font: Font) -> UInt64 {
    var hash = RowPartContent.fnv1aSeed ^ UInt64(truncatingIfNeeded: font.id << 2)
    hash ^= (drawRuns[range.lowerBound].isBold ? 1 : 0) | (drawRuns[range.lowerBound].isItalic ? 2 : 0)
    for index in range {
      drawRuns[index].rowPartContent.combineFNV1a(into: &hash)
    }
    return hash
  }

  func matches(_ drawRuns: [DrawRun], range: Range<Int>, font: Font) -> Bool {
    contents.count == range.count
      && fontID == font.id
      && lineSpace == font.lineSpace
      && isBold == drawRuns[range.lowerBound].isBold
      && isItalic == drawRuns[range.lowerBound].isItalic
      && contents.indices.allSatisfy { contents[$0].isIdentical(to: drawRuns[range.lowerBound + $0].rowPartContent) }
  }
}

/// Keyed by hash alone, so a lookup builds no key; the entry is then compared
/// in full, and a collision only costs shaping again.
private final class SharedShapingCache: Sendable {
  static let shared = SharedShapingCache()

  private let storage = Mutex(GenerationalCache<UInt64, SharedShaping>(capacity: 2048))

  func glyphRuns(for drawRuns: [DrawRun], range: Range<Int>, font: Font, hash: UInt64) -> [[GlyphRun]]? {
    guard
      let shaping = storage.withLock({ $0.value(forKey: hash) }),
      shaping.matches(drawRuns, range: range, font: font)
    else {
      return nil
    }
    return shaping.glyphRunsByPart
  }

  func store(_ shaping: SharedShaping, hash: UInt64) {
    storage.withLock { $0.insert(shaping, forKey: hash) }
  }
}
