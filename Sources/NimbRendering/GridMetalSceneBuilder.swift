// SPDX-License-Identifier: MIT

import AppKit
import CoreText
import Metal
import NimbCore
import NimbState
import Synchronization

public final class GridMetalSceneBuilder {
  /// How the text in the scroll region moved since the previous frame.
  private struct TextMove {
    static let still = Self(rows: 0)

    /// Rows up. A jump counts as one screen, as if the two were next to each other.
    var rows: Int
    var isJump = false
    /// Neovim drew every row anew, so one that looks the same did not stay put.
    var isRedrawn = false

    /// Rows to animate.
    var animatedRows: Int {
      isJump ? rows.signum() * min(abs(rows), GridMetalSceneBuilder.jumpSlideRows) : rows
    }
  }

  /// One row's geometry, in the coordinates it was built at. Kept whole so an
  /// unchanged row can be copied out again rather than rebuilt.
  private struct CachedRow {
    var slot: Int
    var originY: CGFloat
    /// Where the row was last shown.
    var y: CGFloat
    var backgroundQuads: [GridMetalQuadInstance] = []
    var cursorLineQuads: [GridMetalQuadInstance] = []
    /// Backgrounds of the cursor line's cells that differ from its own.
    var cursorLineOverlayQuads: [GridMetalQuadInstance] = []
    var decorationQuads: [GridMetalQuadInstance] = []
    var glyphs = GridMetalGlyphs()
  }

  /// Everything a cached row depends on other than its own content; a change to
  /// any of it invalidates every row. Colours are baked into cached vertices.
  private struct CacheContext: Equatable {
    var fontID: Int
    var scale: CGFloat
    var thinStrokes: ThinStrokes
    var columns: Range<Int>
  }

  private static let jumpSlideRows = 6

  /// Shared by all builders, since a grid's number can come back with another
  /// builder while the surface still has buffers for it.
  private static let lastRevision = Atomic<UInt64>(0)

  private let renderer: GridMetalRenderer
  /// Instance counts from the previous frame, used to size this frame's arrays
  /// up front rather than growing them from empty.
  private var previousSceneCounts = GridMetalSceneCounts()

  /// This frame's rows, keyed by row id. `carriedRows` holds last frame's;
  /// whatever is left in it scrolled off or was rebuilt, and is dropped.
  private var cachedRows: [RowDrawRun.ID: CachedRow] = [:]
  private var carriedRows: [RowDrawRun.ID: CachedRow] = [:]
  private var cacheContext: CacheContext? = nil
  private var cachedStaticScene: GridMetalScene? = nil
  private var cachedStaticBounds: CGRect? = nil
  private var staticRevision: UInt64 = 0
  /// Rows that scrolled out of the region, kept past its edge so an animated
  /// scroll has something to show where they were.
  private var ghostRows: [CachedRow] = []
  private var ghostRegion: Range<CGFloat>? = nil
  private var frameScroll: (region: Range<CGFloat>?, scrolledBy: CGFloat?, isJump: Bool) = (nil, nil, false)

  /// Row slots handed out to cached rows, and the ones going spare. A slot is
  /// baked into the row's instances, so it outlives scrolling. Zero, the
  /// cursors' and that of 'cursorline' are reserved.
  private var nextSlot = GridMetalScene.cursorLineSlot + 1
  private var freeSlots: [Int] = []

  public init(renderer: GridMetalRenderer) {
    self.renderer = renderer
  }

  private static func textScroll(_ scroll: Grid.ScrollUpdate?, snapshot: GridDrawSnapshot) -> GridMetalTextScroll? {
    guard let scroll, let rectangle = scroll.rectangle, scroll.rowsCount != 0 else {
      return nil
    }
    return .init(
      rect: (rectangle * snapshot.font.cellSize).applying(snapshot.upsideDownTransform),
      shift: CGFloat(scroll.rowsCount) * snapshot.font.cellHeight,
    )
  }

  /// nil when the text moved in a way that cannot be followed.
  private static func textMove(gridID: Grid.ID, updates: State.Updates, snapshot: GridDrawSnapshot) -> TextMove? {
    if let scroll = updates.gridScrolls[gridID] {
      guard
        let rectangle = scroll.rectangle,
        let rows = snapshot.scrollRows,
        rectangle.rows == rows,
        rectangle.columns == 0 ..< snapshot.size.columnsCount,
        abs(scroll.rowsCount) < rows.count
      else {
        return nil
      }
      return .init(rows: scroll.rowsCount)
    }
    // Neovim redraws instead of scrolling from two rows short of a screen.
    guard
      let rows = snapshot.scrollRows,
      rows.count > 3,
      let scrolled = updates.viewportScrolls[gridID],
      abs(scrolled) >= rows.count - 2
    else {
      return .still
    }
    return .init(
      rows: max(-rows.count, min(rows.count, scrolled)),
      isJump: abs(scrolled) >= rows.count,
      isRedrawn: true,
    )
  }

  public func makeFrame(
    gridID: Grid.ID,
    snapshot: GridDrawSnapshot,
    updates: State.Updates,
    bounds: CGRect,
    scale: CGFloat,
  )
  -> GridPreparedMetalFrame? {
    measuringRenderStage("scene build", .sceneBuild) {
      let glyphAtlas = renderer.glyphAtlas(scale: scale)
      glyphAtlas.beginFrame()
      let scene = buildScene(
        gridID: gridID,
        snapshot: snapshot,
        updates: updates,
        bounds: bounds,
        glyphAtlas: glyphAtlas,
        scale: scale,
      )
      guard let atlasTextures = glyphAtlas.finishFrame() else {
        cacheContext = nil
        return nil
      }

      return .init(
        scene: scene,
        staticRevision: staticRevision,
        atlasTextures: atlasTextures,
        clearColor: snapshot.appearance.defaultBackgroundColor.metalClearColor,
        scrollRegion: frameScroll.region,
        scrolledBy: frameScroll.scrolledBy,
        isJump: frameScroll.isJump,
        textScroll: Self.textScroll(updates.gridScrolls[gridID], snapshot: snapshot),
      )
    }
  }

  private func takeSlot() -> Int {
    if let slot = freeSlots.popLast() {
      return slot
    }
    defer { nextSlot += 1 }
    return nextSlot
  }

  private func releaseSlots(of rows: some Sequence<CachedRow>) {
    for row in rows {
      freeSlots.append(row.slot)
    }
  }

  private func buildScene(
    gridID: Grid.ID,
    snapshot: GridDrawSnapshot,
    updates: State.Updates,
    bounds: CGRect,
    glyphAtlas: GridMetalGlyphAtlas,
    scale: CGFloat,
  )
  -> GridMetalScene {
    let boundingRect = IntegerRectangle(
      frame: bounds.applying(snapshot.upsideDownTransform),
      cellSize: snapshot.font.cellSize,
    )

    let context = CacheContext(
      fontID: snapshot.font.id,
      scale: scale,
      thinStrokes: snapshot.font.thinStrokes,
      columns: boundingRect.columns,
    )
    let cellHeight = snapshot.font.cellHeight
    let scrollRegion = snapshot.scrollRows.map { rows in
      let rect = CGRect(
        x: 0,
        y: CGFloat(rows.lowerBound) * cellHeight,
        width: 0,
        height: CGFloat(rows.count) * cellHeight,
      )
      .applying(snapshot.upsideDownTransform)
      return rect.minY ..< rect.maxY
    }

    if
      cacheContext == context,
      cachedStaticBounds == bounds,
      !updates.isFontUpdated,
      !updates.isAppearanceUpdated,
      !updates.isHighlightsUpdated,
      updates.gridUpdates[gridID] == nil,
      !updates.updatedLayoutGridIDs.contains(gridID),
      var scene = cachedStaticScene,
      glyphAtlas.usePages(scene.glyphs.pages)
    {
      renderStats.count(.staticScenesReused)
      frameScroll = (scrollRegion, scrollRegion == nil ? nil : 0, false)
      appendCursorsIfVisible(
        snapshot: snapshot,
        boundingRect: boundingRect,
        glyphAtlas: glyphAtlas,
        scale: scale,
        to: &scene,
      )
      previousSceneCounts = .init(scene: scene)
      return scene
    }

    var textMove = Self.textMove(gridID: gridID, updates: updates, snapshot: snapshot)
    if
      scrollRegion == nil
      || scrollRegion != ghostRegion
      || cacheContext != context
      || cachedStaticBounds != bounds
      || updates.isAppearanceUpdated
    {
      textMove = nil
    }
    if textMove == nil {
      releaseSlots(of: ghostRows)
      ghostRows.removeAll()
    }

    var scene = GridMetalScene()
    previousSceneCounts.reserve(in: &scene)

    if cacheContext != context || updates.isAppearanceUpdated {
      releaseSlots(of: cachedRows.values)
      cachedRows.removeAll(keepingCapacity: true)
      cacheContext = context
    }

    swap(&cachedRows, &carriedRows)
    // Whatever is still in cachedRows belonged to rows dropped a frame ago;
    // their slots go back on the free list before this frame hands any out.
    releaseSlots(of: cachedRows.values)
    cachedRows.removeAll(keepingCapacity: true)
    let leavingRows = textMove.map { rowsLeaving($0, region: scrollRegion, cellHeight: cellHeight) } ?? []

    // A row at a time rather than a draw run at a time: the row's id moves with
    // its contents, so an unchanged row stays recognisable after a scroll.
    snapshot.drawRuns.forEachVisibleRow(
      boundingRect: boundingRect,
      font: snapshot.font,
    ) { rowDrawRun, rowOrigin in
      renderStats.count(.rowsVisited)
      let rowOriginY = CGRect(
        x: 0,
        y: rowOrigin.y,
        width: 0,
        height: snapshot.font.cellHeight,
      )
      .applying(snapshot.upsideDownTransform)
      .origin.y
      let row = Int((rowOrigin.y / cellHeight).rounded())
      let kind: GridMetalRowKind = snapshot.scrollRows?.contains(row) == true ? .scrolling : .fixed

      // Taken out once, so the slot is still in hand if the reuse check below
      // declines, rather than stranding it and allocating a fresh one.
      let carried = carriedRows.removeValue(forKey: rowDrawRun.id)

      if var carried {
        let delta = rowOriginY - carried.originY
        // Cached glyph origins are snapped to whole device pixels, so the row
        // can only shift by a whole number of them and keep that snapping.
        let deltaPixels = delta * scale
        if
          (deltaPixels.rounded() - deltaPixels).magnitude < 1e-6,
          glyphAtlas.usePages(carried.glyphs.pages)
        {
          renderStats.count(.rowsReused)
          carried.y = rowOriginY
          setRowOffset(Float(delta), kind: kind, forSlot: carried.slot, in: &scene)
          append(carried, kind: kind, to: &scene)
          cachedRows[rowDrawRun.id] = carried
          return
        }
      }

      renderStats.count(.rowsBuilt)
      let built = buildRow(
        rowDrawRun: rowDrawRun,
        rowOrigin: rowOrigin,
        rowOriginY: rowOriginY,
        slot: carried?.slot ?? takeSlot(),
        columns: boundingRect.columns,
        snapshot: snapshot,
        glyphAtlas: glyphAtlas,
        scale: scale,
      )
      setRowOffset(0, kind: kind, forSlot: built.slot, in: &scene)
      append(built, kind: kind, to: &scene)
      cachedRows[rowDrawRun.id] = built
    }

    if let textMove, let scrollRegion {
      appendGhostRows(
        leavingRows,
        scrolledBy: CGFloat(textMove.rows) * cellHeight,
        region: scrollRegion,
        cellHeight: cellHeight,
        glyphAtlas: glyphAtlas,
        to: &scene,
      )
    }
    ghostRegion = scrollRegion
    frameScroll = (
      scrollRegion,
      textMove.map { CGFloat($0.animatedRows) * cellHeight },
      textMove?.isJump == true,
    )

    let cursorRow = snapshot.drawRuns.cursorDrawRun?.origin.row
    setRowOffset(
      0,
      kind: cursorRow.flatMap { snapshot.scrollRows?.contains($0) } == true ? .scrolling : .fixed,
      forSlot: GridMetalScene.cursorSlot,
      in: &scene,
    )
    setRowOffset(
      0,
      kind: snapshot.scrollRows == nil ? .fixed : .scrolling,
      forSlot: GridMetalScene.extraCursorsSlot,
      in: &scene,
    )
    setRowOffset(0, kind: .cursorLine, forSlot: GridMetalScene.cursorLineSlot, in: &scene)

    cachedStaticScene = scene
    cachedStaticBounds = bounds
    staticRevision = Self.lastRevision.wrappingAdd(1, ordering: .relaxed).newValue
    appendCursorsIfVisible(
      snapshot: snapshot,
      boundingRect: boundingRect,
      glyphAtlas: glyphAtlas,
      scale: scale,
      to: &scene,
    )

    previousSceneCounts = .init(scene: scene)
    return scene
  }

  private func appendCursorsIfVisible(
    snapshot: GridDrawSnapshot,
    boundingRect: IntegerRectangle,
    glyphAtlas: GridMetalGlyphAtlas,
    scale: CGFloat,
    to scene: inout GridMetalScene,
  ) {
    // Hidden while Neovim is busy, as busy_start asks. Not tied to the
    // mouse: 'mouse' being off says nothing about the cursor.
    let isShown = snapshot.cursorBlinkingPhase && !snapshot.isBusy
    if isShown {
      for cursorDrawRun in snapshot.drawRuns.extraCursorDrawRuns where boundingRect.contains(cursorDrawRun.origin) {
        appendCursorInstances(
          cursorDrawRun,
          snapshot: snapshot,
          glyphAtlas: glyphAtlas,
          scale: scale,
          rowSlot: GridMetalScene.extraCursorsSlot,
          quads: &scene.extraCursorQuads,
          glyphs: &scene.extraCursorGlyphs,
        )
      }
    }

    guard
      let cursorDrawRun = snapshot.drawRuns.cursorDrawRun,
      boundingRect.contains(cursorDrawRun.origin)
    else {
      return
    }
    let isHollow = !snapshot.isWindowKey && cursorDrawRun.isHollowWhenInactive
    // A filled cursor is drawn over the grids, which decide whether a hidden one shows.
    guard isShown || !isHollow else {
      return
    }
    appendCursorInstances(
      cursorDrawRun,
      snapshot: snapshot,
      glyphAtlas: glyphAtlas,
      scale: scale,
      rowSlot: GridMetalScene.cursorSlot,
      quads: &scene.cursorQuads,
      glyphs: &scene.cursorGlyphs,
    )
    if !isHollow {
      scene.cursor = .init(quad: scene.cursorQuads[scene.cursorQuads.count - 1], isHidden: !isShown)
    }
  }

  /// Turns one row into instances, in the coordinates given by `rowOrigin`.
  /// This is the work the cache exists to skip.
  private func buildRow(
    rowDrawRun: RowDrawRun,
    rowOrigin: CGPoint,
    rowOriginY: CGFloat,
    slot: Int,
    columns: Range<Int>,
    snapshot: GridDrawSnapshot,
    glyphAtlas: GridMetalGlyphAtlas,
    scale: CGFloat,
  )
  -> CachedRow {
    var row = CachedRow(slot: slot, originY: rowOriginY, y: rowOriginY)
    row.glyphs.instances.reserveCapacity(rowDrawRun.drawRuns.reduce(0) { count, drawRun in
      count + (drawRun.glyphRuns?.reduce(0) { $0 + $1.glyphs.count } ?? 0)
    })
    var backgroundEnd: Int? = nil
    var cursorLineEnd: Int? = nil
    var cursorLineOverlayEnd: Int? = nil
    let clearColor = snapshot.appearance.defaultBackgroundColor

    // Extends the last quad when the run carries on from it in the same colour.
    func append(
      _ color: Color,
      in rect: CGRect,
      columns: Range<Int>,
      to quads: inout [GridMetalQuadInstance],
      end: inout Int?,
    ) {
      let color = color.metal
      if end == columns.lowerBound, let last = quads.indices.last, quads[last].color == color {
        quads[last].size.x = Float(rect.maxX) - quads[last].origin.x
      } else {
        quads.append(quadInstance(rect: rect, color: color, rowSlot: slot))
      }
      end = columns.upperBound
    }

    rowDrawRun.forEachVisibleDrawRun(
      columnsRange: columns,
      at: rowOrigin,
      font: snapshot.font,
      upsideDownTransform: snapshot.upsideDownTransform,
    ) { drawRun, rect in
      let background = snapshot.appearance.backgroundColor(for: drawRun.highlightID)
      let columns = drawRun.columnsRange
      var rowBackground = background
      if let cursorLine = snapshot.appearance.cursorLineBackground(for: drawRun.highlightID) {
        append(cursorLine.color, in: rect, columns: columns, to: &row.cursorLineQuads, end: &cursorLineEnd)
        if background != cursorLine.color {
          append(background, in: rect, columns: columns, to: &row.cursorLineOverlayQuads, end: &cursorLineOverlayEnd)
        }
        rowBackground = cursorLine.under
      }
      if rowBackground.alpha != 0, !(rowBackground.alpha == 1 && rowBackground == clearColor) {
        append(rowBackground, in: rect, columns: columns, to: &row.backgroundQuads, end: &backgroundEnd)
      }

      appendDecorationInstances(
        for: drawRun,
        rect: rect,
        font: snapshot.font,
        appearance: snapshot.appearance,
        glyphAtlas: glyphAtlas,
        scale: scale,
        rowSlot: slot,
        to: &row.decorationQuads,
        undercurls: &row.glyphs,
      )

      if let glyphRuns = drawRun.glyphRuns, !snapshot.appearance.isTextHidden(for: drawRun.highlightID) {
        appendGlyphInstances(
          glyphRuns,
          in: rect,
          color: snapshot.appearance.foregroundColor(for: drawRun.highlightID),
          background: background,
          snapshot: snapshot,
          glyphAtlas: glyphAtlas,
          scale: scale,
          rowSlot: slot,
          to: &row.glyphs,
        )
      }
    }

    return row
  }

  /// Copies a row's instances into the scene. Always a bulk append: a row that
  /// moved is handled by its slot offset, never by rewriting its instances.
  /// Only 'cursorline' leaves its row while the rows scroll, and has no ghosts.
  private func append(_ row: CachedRow, kind: GridMetalRowKind, to scene: inout GridMetalScene) {
    renderStats.count(
      .assembledInstances,
      by: row.backgroundQuads.count + row.cursorLineQuads.count + row.cursorLineOverlayQuads.count
        + row.decorationQuads.count + row.glyphs.instances.count,
    )
    scene.backgroundQuads.append(contentsOf: row.backgroundQuads)
    switch kind {
    case .fixed:
      scene.cursorLineQuads.append(contentsOf: row.cursorLineQuads)

    case .scrolling:
      scene.cursorLineQuads.append(contentsOf: row.cursorLineQuads.lazy.map { quad in
        var quad = quad
        quad.origin.y += Float(row.y - row.originY)
        quad.rowSlot = Float(GridMetalScene.cursorLineSlot)
        return quad
      })

    case .cursorLine,
         .ghost:
      break
    }
    scene.cursorLineQuads.append(contentsOf: row.cursorLineOverlayQuads)
    scene.decorationQuads.append(contentsOf: row.decorationQuads)
    scene.glyphs.append(contentsOf: row.glyphs)
  }

  private func setRowOffset(
    _ offset: Float,
    kind: GridMetalRowKind,
    forSlot slot: Int,
    in scene: inout GridMetalScene,
  ) {
    if scene.rowOffsets.count <= slot {
      scene.rowOffsets.append(contentsOf: repeatElement(.zero, count: slot + 1 - scene.rowOffsets.count))
    }
    scene.rowOffsets[slot] = .init(offset, kind.rawValue)
  }

  /// Copies of last frame's rows that a redraw moves out of the region, taken
  /// before the new rows claim the ones that happen to look the same.
  private func rowsLeaving(_ move: TextMove, region: Range<CGFloat>?, cellHeight: CGFloat) -> [CachedRow] {
    guard move.isRedrawn, let region else {
      return []
    }
    let tolerance = 0.5
    let shift = CGFloat(move.rows) * cellHeight
    let reach = CGFloat(abs(move.animatedRows)) * cellHeight
    return carriedRows.values.filter { row in
      let y = row.y + shift
      return row.y >= region.lowerBound - tolerance
        && row.y + cellHeight <= region.upperBound + tolerance
        && (y + cellHeight <= region.lowerBound + tolerance || y >= region.upperBound - tolerance)
        && y + cellHeight > region.lowerBound - reach
        && y < region.upperBound + reach
    }
    .map { row in
      var copy = row
      copy.slot = takeSlot()
      for index in copy.backgroundQuads.indices {
        copy.backgroundQuads[index].rowSlot = Float(copy.slot)
      }
      for index in copy.cursorLineOverlayQuads.indices {
        copy.cursorLineOverlayQuads[index].rowSlot = Float(copy.slot)
      }
      for index in copy.decorationQuads.indices {
        copy.decorationQuads[index].rowSlot = Float(copy.slot)
      }
      for index in copy.glyphs.instances.indices {
        copy.glyphs.instances[index].rowSlot = Float(copy.slot)
      }
      return copy
    }
  }

  /// Moves last frame's ghosts and the region's rows that just left it along
  /// with the text, and keeps those that ended up within a region's height
  /// past its edge. `leavingRows` stand in for the latter after a redraw.
  private func appendGhostRows(
    _ leavingRows: [CachedRow],
    scrolledBy delta: CGFloat,
    region: Range<CGFloat>,
    cellHeight: CGFloat,
    glyphAtlas: GridMetalGlyphAtlas,
    to scene: inout GridMetalScene,
  ) {
    let tolerance = 0.5
    var candidates = ghostRows + leavingRows
    ghostRows.removeAll()
    if delta != 0, leavingRows.isEmpty {
      for (id, row) in carriedRows
        where row.y >= region.lowerBound - tolerance && row.y + cellHeight <= region.upperBound + tolerance
      {
        candidates.append(row)
        carriedRows.removeValue(forKey: id)
      }
    }

    let reach = region.upperBound - region.lowerBound
    for var row in candidates {
      row.y += delta
      let isOutside = row.y + cellHeight <= region.lowerBound + tolerance
        || row.y >= region.upperBound - tolerance
      let isNear = row.y + cellHeight > region.lowerBound - reach
        && row.y < region.upperBound + reach
      guard isOutside, isNear, glyphAtlas.usePages(row.glyphs.pages) else {
        freeSlots.append(row.slot)
        continue
      }
      setRowOffset(Float(row.y - row.originY), kind: .ghost, forSlot: row.slot, in: &scene)
      append(row, kind: .ghost, to: &scene)
      ghostRows.append(row)
    }
  }

  private func appendGlyphInstances(
    _ glyphRuns: [GlyphRun],
    in rect: CGRect,
    color: Color,
    background: Color,
    snapshot: GridDrawSnapshot,
    glyphAtlas: GridMetalGlyphAtlas,
    scale: CGFloat,
    rowSlot: Int,
    clipRect: CGRect? = nil,
    to glyphs: inout GridMetalGlyphs,
  ) {
    let base = snapshot.appearance.defaultBackgroundColor
    let cellWidth = snapshot.font.cellWidth
    let isThinStrokes = snapshot.font.thinStrokes.applies(to: color, on: background, over: base, scale: scale)
    // The shader's contrast curve would add weight back to thin strokes.
    let backgroundLuminance = isThinStrokes ? -1 : Float(background.luminance(over: base))
    let color = color.metal

    for glyphRun in glyphRuns {
      let fontID = glyphAtlas.fontID(for: glyphRun.appKitFont, isThinStrokes: isThinStrokes)
      for index in glyphRun.glyphs.indices {
        let entry: GridMetalGlyphAtlas.GlyphEntry
        let glyphRect: CGRect
        let luminance: Float
        if let symbol = glyphRun.cellSymbols?[index] {
          guard let cell = cellEntry(
            for: symbol.scalar,
            column: symbol.column,
            columnsCount: symbol.columnsCount,
            in: rect,
            cellWidth: cellWidth,
            glyphAtlas: glyphAtlas,
            scale: scale,
          ) else {
            continue
          }
          entry = cell.entry
          glyphRect = cell.rect
          luminance = -1
        } else {
          guard let fontEntry = glyphAtlas.entry(
            for: glyphRun.glyphs[index],
            font: glyphRun.appKitFont,
            fontID: fontID,
          ) else {
            continue
          }
          entry = fontEntry
          glyphRect = .init(
            x: ((rect.origin.x + glyphRun.positions[index].x + CGFloat(entry.origin.x)) * scale).rounded() / scale,
            y: ((rect.origin.y + glyphRun.positions[index].y + CGFloat(entry.origin.y)) * scale).rounded() / scale,
            width: CGFloat(entry.size.x),
            height: CGFloat(entry.size.y),
          )
          luminance = backgroundLuminance
        }

        if
          let clipRect,
          let clippedInstance = clippedGlyphInstance(
            rect: glyphRect,
            uvOrigin: entry.uvOrigin,
            uvSize: entry.uvSize,
            color: color,
            backgroundLuminance: luminance,
            rowSlot: rowSlot,
            clipRect: clipRect,
          )
        {
          glyphs.append(clippedInstance, page: entry.page)
        } else if clipRect == nil {
          glyphs.append(
            .init(
              origin: .init(Float(glyphRect.origin.x), Float(glyphRect.origin.y)),
              size: .init(Float(glyphRect.width), Float(glyphRect.height)),
              uvOrigin: entry.uvOrigin,
              uvSize: entry.uvSize,
              color: color,
              rowSlot: Float(rowSlot),
              backgroundLuminance: luminance,
            ),
            page: entry.page,
          )
        }
      }
    }
  }

  private func appendCursorInstances(
    _ cursorDrawRun: CursorDrawRun,
    snapshot: GridDrawSnapshot,
    glyphAtlas: GridMetalGlyphAtlas,
    scale: CGFloat,
    rowSlot: Int,
    quads: inout [GridMetalQuadInstance],
    glyphs: inout GridMetalGlyphs,
  ) {
    let (cursorForegroundColor, cursorBackgroundColor) = cursorDrawRun
      .colors(with: snapshot.appearance)

    let offset = cursorDrawRun.origin * snapshot.font.cellSize
    let cursorRect = cursorDrawRun.cellFrame
      .offsetBy(dx: offset.x, dy: offset.y)
      .applying(snapshot.upsideDownTransform)

    let isHollow = !snapshot.isWindowKey && cursorDrawRun.isHollowWhenInactive
    let cursorRects = isHollow
      ? cursorDrawRun.outlineRects(of: cursorRect)
      : [cursorRect]
    for rect in cursorRects {
      quads.append(quadInstance(rect: rect, color: cursorBackgroundColor.metal, rowSlot: rowSlot))
    }

    // A hollow cursor leaves the row's own text showing through, so there is
    // nothing to redraw in the swapped colour.
    if
      !isHollow,
      cursorDrawRun.shouldDrawParentText,
      !snapshot.appearance.isTextHidden(for: cursorDrawRun.parentDrawRun.highlightID),
      let glyphRuns = cursorDrawRun.parentGlyphRuns ?? cursorDrawRun.parentDrawRun.glyphRuns
    {
      let parentRectangle = IntegerRectangle(
        origin: .init(column: cursorDrawRun.parentOrigin.column, row: cursorDrawRun.parentOrigin.row),
        size: .init(columnsCount: cursorDrawRun.parentDrawRun.columnsCount, rowsCount: 1),
      )
      let parentRect = (parentRectangle * snapshot.font.cellSize)
        .applying(snapshot.upsideDownTransform)

      appendGlyphInstances(
        glyphRuns,
        in: parentRect,
        color: cursorForegroundColor,
        background: cursorBackgroundColor,
        snapshot: snapshot,
        glyphAtlas: glyphAtlas,
        scale: scale,
        rowSlot: rowSlot,
        clipRect: cursorRect,
        to: &glyphs,
      )
    }
  }

  private func appendDecorationInstances(
    for drawRun: DrawRun,
    rect: CGRect,
    font: Font,
    appearance: Appearance,
    glyphAtlas: GridMetalGlyphAtlas,
    scale: CGFloat,
    rowSlot: Int,
    to quads: inout [GridMetalQuadInstance],
    undercurls: inout GridMetalGlyphs,
  ) {
    guard case let .text(_, cellsCount, _) = drawRun.rowPartContent else {
      return
    }

    let decorations = appearance.decorations(for: drawRun.highlightID)
    guard decorations != .init() else {
      return
    }

    let color = appearance.specialColor(for: drawRun.highlightID).metal
    for lineRect in DecorationLayout(scale: scale).lineRects(for: decorations, in: rect) {
      quads.append(quadInstance(rect: lineRect, color: color, rowSlot: rowSlot))
    }

    guard decorations.isUndercurl else {
      return
    }
    for column in 0 ..< cellsCount {
      let startsHigh = !(column * DecorationLayout.undercurlStepsPerCell).isMultiple(of: 2)
      guard let (entry, cellRect) = cellEntry(
        for: GridMetalCellRaster.undercurls[startsHigh ? 1 : 0],
        column: column,
        columnsCount: 1,
        in: rect,
        cellWidth: font.cellWidth,
        glyphAtlas: glyphAtlas,
        scale: scale,
      ) else {
        continue
      }
      undercurls.append(
        .init(
          origin: .init(Float(cellRect.origin.x), Float(cellRect.origin.y)),
          size: .init(Float(cellRect.width), Float(cellRect.height)),
          uvOrigin: entry.uvOrigin,
          uvSize: entry.uvSize,
          color: color,
          rowSlot: Float(rowSlot),
          backgroundLuminance: -1,
        ),
        page: entry.page,
      )
    }
  }

  /// A character Nimb draws itself, filling its cells to the nearest device pixel.
  private func cellEntry(
    for scalar: UInt32,
    column: Int,
    columnsCount: Int,
    in rect: CGRect,
    cellWidth: CGFloat,
    glyphAtlas: GridMetalGlyphAtlas,
    scale: CGFloat,
  )
  -> (entry: GridMetalGlyphAtlas.GlyphEntry, rect: CGRect)? {
    let x = rect.minX + CGFloat(column) * cellWidth
    let minX = (x * scale).rounded()
    let maxX = ((x + CGFloat(columnsCount) * cellWidth) * scale).rounded()
    let minY = (rect.minY * scale).rounded()
    let maxY = (rect.maxY * scale).rounded()
    guard let entry = glyphAtlas.cellEntry(for: scalar, width: Int(maxX - minX), height: Int(maxY - minY)) else {
      return nil
    }
    return (entry, .init(x: minX / scale, y: minY / scale, width: (maxX - minX) / scale, height: (maxY - minY) / scale))
  }

  private func quadInstance(
    rect: CGRect,
    color: SIMD4<Float>,
    rowSlot: Int,
  )
  -> GridMetalQuadInstance {
    .init(
      origin: .init(Float(rect.origin.x), Float(rect.origin.y)),
      size: .init(Float(rect.width), Float(rect.height)),
      color: color,
      rowSlot: Float(rowSlot),
    )
  }

  private func clippedGlyphInstance(
    rect: CGRect,
    uvOrigin: SIMD2<Float>,
    uvSize: SIMD2<Float>,
    color: SIMD4<Float>,
    backgroundLuminance: Float,
    rowSlot: Int,
    clipRect: CGRect,
  )
  -> GridMetalGlyphInstance? {
    let intersection = rect.intersection(clipRect)
    guard !intersection.isNull, !intersection.isEmpty, rect.width > 0, rect.height > 0 else {
      return nil
    }

    let left = Float((intersection.minX - rect.minX) / rect.width)
    let right = Float((rect.maxX - intersection.maxX) / rect.width)
    // Flipped coordinates, like the atlas: minY is the glyph's top row.
    let top = Float((intersection.minY - rect.minY) / rect.height)
    let bottom = Float((rect.maxY - intersection.maxY) / rect.height)

    return .init(
      origin: .init(Float(intersection.origin.x), Float(intersection.origin.y)),
      size: .init(Float(intersection.width), Float(intersection.height)),
      uvOrigin: .init(
        uvOrigin.x + uvSize.x * left,
        uvOrigin.y + uvSize.y * top,
      ),
      uvSize: .init(
        uvSize.x * max(0, 1 - left - right),
        uvSize.y * max(0, 1 - top - bottom),
      ),
      color: color,
      rowSlot: Float(rowSlot),
      backgroundLuminance: backgroundLuminance,
    )
  }
}

extension Color {
  /// Built straight from the stored components, with no NSColor round trip.
  /// Called for every quad and every glyph instance.
  var metal: SIMD4<Float> {
    .init(Float(red), Float(green), Float(blue), Float(alpha))
  }

  /// Premultiplied, as the surface is.
  var metalClearColor: MTLClearColor {
    .init(red: red * alpha, green: green * alpha, blue: blue * alpha, alpha: alpha)
  }
}
