// SPDX-License-Identifier: MIT

import CoreGraphics
import NimbCore
import NimbState

/// The CoreGraphics/CoreText drawing, shared by both layers. Drawing this way
/// needs a plain layer, which is what GridCoreGraphicsLayer is for.
public enum GridCoreGraphicsRenderer {
  public static func draw(
    snapshot: GridDrawSnapshot,
    in ctx: CGContext,
    clipRect: CGRect,
    scale: CGFloat,
  ) {
    ctx.saveGState()
    defer { ctx.restoreGState() }

    let boundingRect = IntegerRectangle(
      frame: clipRect.applying(snapshot.upsideDownTransform),
      cellSize: snapshot.font.cellSize,
    )
    let visibleRowDrawRuns = snapshot.drawRuns.visibleRowDrawRuns(
      boundingRect: boundingRect,
      font: snapshot.font,
      upsideDownTransform: snapshot.upsideDownTransform,
    )

    ctx.setAllowsAntialiasing(false)
    ctx.setAllowsFontSmoothing(false)
    ctx.setShouldAntialias(false)
    ctx.setShouldSmoothFonts(false)
    for rowDrawRuns in visibleRowDrawRuns {
      for visibleDrawRun in rowDrawRuns.drawRuns {
        visibleDrawRun.drawRun.drawBackground(
          to: ctx,
          at: visibleDrawRun.rect.origin,
          font: snapshot.font,
          appearance: snapshot.appearance,
        )
      }
    }

    ctx.setAllowsAntialiasing(true)
    ctx.setAllowsFontSmoothing(!snapshot.font.isThinStrokes)
    ctx.setShouldAntialias(true)
    ctx.setShouldSmoothFonts(!snapshot.font.isThinStrokes)
    for rowDrawRuns in visibleRowDrawRuns {
      for visibleDrawRun in rowDrawRuns.drawRuns {
        visibleDrawRun.drawRun.drawForeground(
          to: ctx,
          at: visibleDrawRun.rect,
          font: snapshot.font,
          appearance: snapshot.appearance,
          scale: scale,
        )
      }
    }

    guard snapshot.cursorBlinkingPhase, !snapshot.isBusy else {
      return
    }
    for cursorDrawRun in snapshot.drawRuns.cursorDrawRuns where boundingRect.contains(cursorDrawRun.origin) {
      ctx.saveGState()
      cursorDrawRun.draw(
        to: ctx,
        font: snapshot.font,
        appearance: snapshot.appearance,
        upsideDownTransform: snapshot.upsideDownTransform,
        isWindowKey: snapshot.isWindowKey,
      )
      ctx.restoreGState()
    }
  }

  public static func dirtyRects(
    snapshot: GridDrawSnapshot,
    updates: State.Updates,
    gridID: Grid.ID,
    bounds: CGRect,
  )
    -> [CGRect]
  {
    let upsideDownTransform = CGAffineTransform(scaleX: 1, y: -1)
      .translatedBy(x: 0, y: -Double(snapshot.size.rowsCount) * snapshot.font.cellHeight)

    if updates.isFontUpdated || updates.isAppearanceUpdated {
      return [bounds]
    }

    var dirtyRects: [CGRect] = []

    if let gridUpdate = updates.gridUpdates[gridID] {
      switch gridUpdate {
      case .dirtyRectangles:
        for rectangle in gridUpdate.coalescedRectangles {
          dirtyRects.append(
            (rectangle * snapshot.font.cellSize)
              .insetBy(
                dx: -snapshot.font.cellSize.width,
                dy: -snapshot.font.cellSize.height * 0.5,
              )
              .applying(upsideDownTransform),
          )
        }

      case .needsDisplay:
        return [bounds]
      }
    }

    if updates.isCursorBlinkingPhaseUpdated || updates.isBusyUpdated || updates.isWindowKeyUpdated {
      dirtyRects += snapshot.drawRuns.cursorDrawRuns.map { cursorDrawRun in
        (cursorDrawRun.rectangle * snapshot.font.cellSize)
          .applying(upsideDownTransform)
      }
    }

    return dirtyRects
  }
}
