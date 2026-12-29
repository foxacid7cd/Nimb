// SPDX-License-Identifier: MIT

import CoreGraphics
import NimbCore
import NimbRendering
import NimbState
import Testing

@MainActor
struct GridCoreGraphicsRendererTests {
  private struct Pixel: Equatable {
    static let clear = Self(red: 0, green: 0, blue: 0, alpha: 0)
    static let foreground = Self(red: 0xFF, green: 0xFF, blue: 0xFF, alpha: 0xFF)
    static let background = Self(red: 0, green: 0, blue: 0x80, alpha: 0xFF)
    static let highlighted = Self(red: 0xFF, green: 0, blue: 0, alpha: 0xFF)

    var red: UInt8
    var green: UInt8
    var blue: UInt8
    var alpha: UInt8

    var isSpecial: Bool {
      Int(green) - Int(red) > 0x40
    }
  }

  private static let columns = 4
  private static let rows = 3

  private var harness = ReducerHarness()

  private var cellSize: CGSize {
    harness.state.font.cellSize
  }

  private var bounds: CGRect {
    .init(x: 0, y: 0, width: Double(Self.columns) * cellSize.width, height: Double(Self.rows) * cellSize.height)
  }

  private var upsideDownTransform: CGAffineTransform {
    CGAffineTransform(scaleX: 1, y: -1).translatedBy(x: 0, y: -bounds.height)
  }

  init() throws {
    try harness.redraw(
      Redraw.call("mode_info_set", [true, [["cursor_shape": "block", "attr_id": 0]]]),
      Redraw.call("mode_change", ["normal", 0]),
      Redraw.call("grid_resize", [1, .integer(Self.columns), .integer(Self.rows)]),
      Redraw.call("default_colors_set", [0xFFFFFF, 0x000080, 0x00FF00, 0, 0]),
      Redraw.call("hl_attr_define", [1, ["background": 0xFF0000], [:], []]),
      Redraw.flush,
    )
  }

  @Test mutating func `backgrounds and text fill their own cells`() throws {
    try harness.redraw(Redraw.line(row: 0, column: 1, " ", highlightID: 1), Redraw.line(row: 1, column: 2, "█"), Redraw.flush)
    let image = try draw()
    #expect(center(of: .init(column: 1, row: 0), in: image) == .highlighted)
    #expect(center(of: .init(column: 0, row: 0), in: image) == .background)
    #expect(center(of: .init(column: 1, row: 1), in: image) == .background)
    #expect(center(of: .init(column: 2, row: 1), in: image) == .foreground)
  }

  @Test mutating func `only the rows asked for are drawn`() throws {
    try harness.redraw(Redraw.line(row: 1, " ", highlightID: 1), Redraw.flush)
    let row = CGRect(x: 0, y: cellSize.height, width: bounds.width, height: cellSize.height)
    let image = try draw(clipRect: row.insetBy(dx: 0, dy: 1))
    #expect(center(of: .init(column: 0, row: 0), in: image) == .clear)
    #expect(center(of: .init(column: 0, row: 1), in: image) == .highlighted)
    #expect(center(of: .init(column: 0, row: 2), in: image) == .clear)
  }

  @Test(arguments: ["underline", "undercurl", "underdouble", "underdotted", "underdashed"])
  mutating func `underlines are drawn low in the cell, in the special color`(attribute: String) throws {
    let rows = try specialRows(attribute)
    #expect(!rows.isEmpty)
    #expect(rows.allSatisfy { Double($0) > cellSize.height * 0.6 }, "\(rows)")
  }

  @Test(arguments: ["underline", "strikethrough", "overline"], [1, 2])
  mutating func `a line is one device pixel thick`(attribute: String, scale: Int) throws {
    #expect(try specialRows(attribute, scale: scale).count == 1)
  }

  @Test(arguments: ["underdashed", "underdotted"])
  mutating func `a line after a dashed one is solid`(attribute: String) throws {
    try harness.redraw(
      Redraw.call(
        "hl_attr_define",
        [2, [.string(attribute): true, "special": 0x00FF00], [:], []],
        [3, ["underline": true, "special": 0x00FF00], [:], []],
      ),
      Redraw.line(row: 0, "aaaa", highlightID: 2),
      Redraw.line(row: 1, "aaaa", highlightID: 3),
      Redraw.flush,
    )
    let lines = try draw(scale: 2).map { $0.count(where: \.isSpecial) }.filter { $0 > 0 }
    try #require(lines.count == 2)
    #expect(lines[0] < lines[1])
    #expect(abs(Double(lines[1]) - bounds.width * 2) <= 1)
  }

  @Test mutating func `a strikethrough crosses the middle`() throws {
    let rows = try specialRows("strikethrough")
    #expect(!rows.isEmpty)
    #expect(rows.allSatisfy { abs(Double($0) - cellSize.height / 2) < 2 }, "\(rows)")
  }

  @Test mutating func `an overline is drawn at the top`() throws {
    let rows = try specialRows("overline")
    #expect(!rows.isEmpty)
    #expect(rows.allSatisfy { Double($0) < cellSize.height * 0.2 }, "\(rows)")
  }

  @Test mutating func `dim text is fainter and concealed text is not there`() throws {
    try harness.redraw(
      Redraw.call("hl_attr_define", [2, ["dim": true], [:], []], [3, ["conceal": true], [:], []]),
      Redraw.line(row: 0, "█", highlightID: 2),
      Redraw.line(row: 1, "█", highlightID: 3),
      Redraw.flush,
    )
    let image = try draw()
    #expect(center(of: .init(column: 0, row: 0), in: image) == .init(red: 0x80, green: 0x80, blue: 0xC0, alpha: 0xFF))
    #expect(center(of: .init(column: 0, row: 1), in: image) == .background)
  }

  @Test(arguments: [(.always, 1, true), (.retinaDarkBackgrounds, 2, true), (.retinaDarkBackgrounds, 1, false)] as [(ThinStrokes, Int, Bool)])
  mutating func `thin strokes put less ink on the page`(thinStrokes: ThinStrokes, scale: Int, isThin: Bool) throws {
    func ink(_ image: [[Pixel]]) -> Int {
      image.joined().reduce(0) { $0 + Int($1.red) }
    }
    try harness.redraw(Redraw.line(row: 1, "mill"), Redraw.flush)
    let normal = try ink(draw(scale: scale))
    harness.apply(Actions.SetThinStrokes(value: thinStrokes))
    let ink = try ink(draw(scale: scale))
    #expect(ink > 0)
    #expect((ink < normal) == isThin)
  }

  @Test mutating func `undecorated text has no special color`() throws {
    #expect(try specialRows("bold").isEmpty)
  }

  @Test mutating func `the cursor swaps the colors, and is hollow in a window without the keyboard`() throws {
    let cell = IntegerPoint(column: 1, row: 1)
    try harness.redraw(Redraw.call("grid_cursor_goto", [1, 1, 1]), Redraw.flush)

    #expect(try center(of: cell, in: draw()) == .foreground)
    let hollow = try draw(isWindowKey: false)
    #expect(center(of: cell, in: hollow) == .background)
    #expect(hollow.joined().contains(.foreground))
    #expect(try !draw(cursorBlinkingPhase: false).joined().contains(.foreground))
    #expect(try !draw(isBusy: true).joined().contains(.foreground))

    try harness.redraw(Redraw.line(row: 1, column: 1, "█"), Redraw.flush)
    #expect(try center(of: cell, in: draw()) == .background)
  }

  @Test mutating func `extra cursors are drawn along with the main one`() throws {
    let first = IntegerPoint(column: 1, row: 0)
    let second = IntegerPoint(column: 2, row: 2)
    try harness.redraw(
      Redraw.call("win_pos", [1, Redraw.window(5), 0, 0, .integer(Self.columns), .integer(Self.rows)]),
      Redraw.call("grid_cursor_goto", [1, 1, 1]),
      Redraw.flush,
    )
    harness.apply(Actions.SetExtraCursors(value: .init(
      positions: [.init(data: .init([5])): [first, second]],
      background: 0xFF0000,
    )))
    let image = try draw()
    #expect(center(of: first, in: image) == .highlighted)
    #expect(center(of: second, in: image) == .highlighted)
    #expect(center(of: .init(column: 1, row: 1), in: image) == .foreground)
    #expect(try !draw(cursorBlinkingPhase: false).joined().contains(.highlighted))
    #expect(try dirtyRects(.init(isCursorBlinkingPhaseUpdated: true)).count == 3)
  }

  @Test mutating func `only what changed needs drawing again`() throws {
    try harness.redraw(Redraw.call("grid_cursor_goto", [1, 2, 3]), Redraw.flush)
    #expect(try dirtyRects(.init()).isEmpty)
    #expect(try dirtyRects(.init(isFontUpdated: true)) == [bounds])
    #expect(try dirtyRects(.init(isAppearanceUpdated: true)) == [bounds])
    #expect(try dirtyRects(.init(gridUpdates: [1: .needsDisplay])) == [bounds])
    #expect(try dirtyRects(.init(gridUpdates: [7: .needsDisplay])).isEmpty)

    let cell = IntegerRectangle(origin: .init(column: 1, row: 0), size: .init(columnsCount: 1, rowsCount: 1))
    let text = try #require(dirtyRects(.init(gridUpdates: [1: .dirtyRectangles([cell])])).first)
    #expect(text.contains(rect(of: cell)))
    #expect(!text.intersects(rect(of: cell.applying(offset: .init(columnsCount: 0, rowsCount: 2)))))

    let cursor = IntegerRectangle(origin: .init(column: 3, row: 2), size: .init(columnsCount: 1, rowsCount: 1))
    #expect(try dirtyRects(.init(isCursorBlinkingPhaseUpdated: true)) == [rect(of: cursor)])
  }

  private func rect(of rectangle: IntegerRectangle) -> CGRect {
    (rectangle * cellSize).applying(upsideDownTransform)
  }

  private func dirtyRects(_ updates: State.Updates) throws -> [CGRect] {
    try GridCoreGraphicsRenderer.dirtyRects(snapshot: snapshot(), updates: updates, gridID: 1, bounds: bounds)
  }

  /// Rows of pixels within the cell of a decorated letter that have the special color.
  private mutating func specialRows(_ attribute: String, scale: Int = 1) throws -> [Int] {
    try harness.redraw(
      Redraw.call("hl_attr_define", [2, [.string(attribute): true, "special": 0x00FF00], [:], []]),
      Redraw.line(row: 1, "aa", highlightID: 2),
      Redraw.flush,
    )
    let top = Int(cellSize.height) * scale
    return try draw(scale: scale).enumerated().filter { $0.element.contains(where: \.isSpecial) }.map { $0.offset - top }
  }

  private func snapshot(
    cursorBlinkingPhase: Bool = true,
    isBusy: Bool = false,
    isWindowKey: Bool = true,
  ) throws
  -> GridDrawSnapshot {
    let grid = try #require(harness.state.outerGrid)
    return .init(
      size: grid.size,
      drawRuns: grid.drawRuns,
      upsideDownTransform: upsideDownTransform,
      font: harness.state.font,
      appearance: harness.state.appearance,
      cursorBlinkingPhase: cursorBlinkingPhase,
      isBusy: isBusy,
      isWindowKey: isWindowKey,
    )
  }

  /// Rows of pixels from the top.
  private func draw(
    clipRect: CGRect? = nil,
    cursorBlinkingPhase: Bool = true,
    isBusy: Bool = false,
    isWindowKey: Bool = true,
    scale: Int = 1,
  ) throws
  -> [[Pixel]] {
    let width = Int((bounds.width * Double(scale)).rounded(.up))
    let height = Int((bounds.height * Double(scale)).rounded(.up))
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    try bytes.withUnsafeMutableBytes { buffer in
      let context = try #require(CGContext(
        data: buffer.baseAddress,
        width: width,
        height: height,
        bitsPerComponent: 8,
        bytesPerRow: width * 4,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
      ))
      context.scaleBy(x: Double(scale), y: Double(scale))
      try GridCoreGraphicsRenderer.draw(
        snapshot: snapshot(cursorBlinkingPhase: cursorBlinkingPhase, isBusy: isBusy, isWindowKey: isWindowKey),
        in: context,
        clipRect: clipRect ?? bounds,
        scale: Double(scale),
      )
    }
    return (0 ..< height).map { y in
      (0 ..< width).map { x in
        let index = (y * width + x) * 4
        return .init(red: bytes[index], green: bytes[index + 1], blue: bytes[index + 2], alpha: bytes[index + 3])
      }
    }
  }

  private func center(of cell: IntegerPoint, in image: [[Pixel]]) -> Pixel {
    let x = Int((Double(cell.column) + 0.5) * cellSize.width)
    let y = Int((Double(cell.row) + 0.5) * cellSize.height)
    return image[y][x]
  }
}
