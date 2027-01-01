// SPDX-License-Identifier: MIT

import CoreGraphics
import NimbCore
import NimbRendering
import NimbState
import Testing

/// Builds each frame of a random redraw session with one builder that keeps its
/// caches, and again with a fresh one, and compares what they would draw.
@MainActor
@Suite(.enabled(if: GridMetalRenderer.shared != nil, "needs a Metal device"))
struct GridMetalSceneBuilderTests {
  /// An instance where it ends up on screen, with its row's offset applied.
  private struct Instance: Hashable, Comparable, CustomStringConvertible {
    var values: [Int]

    var description: String {
      values.map(String.init).joined(separator: ",")
    }

    static func < (lhs: Self, rhs: Self) -> Bool {
      lhs.values.lexicographicallyPrecedes(rhs.values)
    }
  }

  private struct Drawn: Equatable {
    var backgrounds: [Instance]
    var cursorLine: [Instance]
    var decorations: [Instance]
    var glyphs: [Instance]
    var cursor: [Instance]
    var cursorGlyphs: [Instance]

    func difference(from other: Self) -> String? {
      for (name, mine, theirs) in [
        ("backgrounds", backgrounds, other.backgrounds),
        ("cursor line", cursorLine, other.cursorLine),
        ("decorations", decorations, other.decorations),
        ("glyphs", glyphs, other.glyphs),
        ("cursor", cursor, other.cursor),
        ("cursor glyphs", cursorGlyphs, other.cursorGlyphs),
      ] where mine != theirs {
        let missing = Set(theirs).subtracting(mine).sorted().prefix(3)
        let extra = Set(mine).subtracting(theirs).sorted().prefix(3)
        return "\(name): \(mine.count) vs \(theirs.count), missing \(Array(missing)), extra \(Array(extra))"
      }
      return nil
    }
  }

  @MainActor
  private struct Session {
    var harness = ReducerHarness()
    var generator: SeededGenerator
    var columns = 20
    var rows = 8
    var log = [String]()

    init(seed: UInt64) {
      generator = SeededGenerator(seed: seed)
    }

    mutating func int(_ range: ClosedRange<Int>) -> Int {
      Int.random(in: range, using: &generator)
    }

    mutating func chance(_ probability: Double) -> Bool {
      Double.random(in: 0 ..< 1, using: &generator) < probability
    }

    mutating func cells(_ count: Int) -> Value {
      var cells = [Value]()
      while cells.count < count {
        let highlightID = Value.integer(int(0 ... 4))
        if count - cells.count >= 2, chance(0.1) {
          cells += [["字", highlightID], [""]]
        } else {
          let character = ["a", "b", " ", "x", "═", "▌"][int(0 ... 5)]
          cells.append([.string(character), highlightID])
        }
      }
      return .array(cells)
    }

    mutating func line(row: Int, from column: Int = 0) -> Value {
      Redraw.call("grid_line", [1, .integer(row), .integer(column), cells(columns - column), false])
    }

    mutating func highlight() -> Value {
      let id = int(1 ... 4)
      var attributes: [Value: Value] = [
        "foreground": .integer(int(0 ... 0xFFFFFF)),
        "background": .integer(chance(0.3) ? 0x000000 : int(0 ... 0xFFFFFF)),
      ]
      for name in ["bold", "italic", "dim", "conceal", "underline", "undercurl", "strikethrough", "underdouble", "overline"]
        where chance(0.2)
      {
        attributes[.string(name)] = true
      }
      if chance(0.5) {
        attributes["special"] = .integer(int(0 ... 0xFFFFFF))
      }
      let info: Value = chance(0.3) ? [["kind": "ui", "ui_name": "CursorLine", "id": .integer(id)]] : []
      return Redraw.call("hl_attr_define", [.integer(id), .dictionary(attributes), [:], info])
    }

    /// One redraw batch, the way Neovim would send it.
    mutating func batch() -> [Value] {
      switch int(0 ... 11) {
      case 0 ... 3:
        log.append("lines")
        return (0 ..< int(1 ... 3)).map { _ in line(row: int(0 ... rows - 1)) }

      case 4 ... 5:
        let top = int(0 ... rows - 2)
        let bottom = int(top + 2 ... rows)
        let count = int(1 ... bottom - top - 1) * (chance(0.5) ? 1 : -1)
        log.append("scroll \(top)..<\(bottom) by \(count)")
        let vacated = count > 0 ? bottom - count ..< bottom : top ..< top - count
        return [Redraw.call("grid_scroll", [1, .integer(top), .integer(bottom), 0, .integer(columns), .integer(count), 0])]
          + vacated.map { line(row: $0) }

      case 6:
        columns = int(4 ... 24)
        rows = int(2 ... 10)
        log.append("resize \(columns)x\(rows)")
        return [Redraw.call("grid_resize", [1, .integer(columns), .integer(rows)])] + (0 ..< rows).map { line(row: $0) }

      case 7:
        log.append("clear")
        return [Redraw.call("grid_clear", [1])]

      case 8 ... 9:
        let row = int(0 ... rows - 1)
        let column = int(0 ... columns - 1)
        log.append("cursor \(column),\(row)")
        return [Redraw.call("grid_cursor_goto", [1, .integer(row), .integer(column)])]

      case 10:
        log.append("highlight")
        return [highlight()]

      default:
        log.append("default colors")
        return [Redraw.call("default_colors_set", [.integer(int(0 ... 0xFFFFFF)), .integer(int(0 ... 0xFFFFFF)), .integer(int(0 ... 0xFFFFFF)), 0, 0])]
      }
    }

    func snapshot(cursorBlinkingPhase: Bool = true, isWindowKey: Bool = true, scrolls: Bool) throws -> (GridDrawSnapshot, CGRect) {
      let state = harness.state
      let grid = try #require(state.outerGrid)
      let bounds = CGRect(
        x: 0,
        y: 0,
        width: CGFloat(grid.size.columnsCount) * state.font.cellWidth,
        height: CGFloat(grid.size.rowsCount) * state.font.cellHeight,
      )
      let snapshot = GridDrawSnapshot(
        size: grid.size,
        drawRuns: grid.drawRuns,
        upsideDownTransform: CGAffineTransform(scaleX: 1, y: -1).translatedBy(x: 0, y: -bounds.height),
        font: state.font,
        appearance: state.appearance,
        cursorBlinkingPhase: cursorBlinkingPhase,
        isBusy: false,
        isWindowKey: isWindowKey,
        scrollRows: scrolls ? 0 ..< grid.size.rowsCount : nil,
      )
      return (snapshot, bounds)
    }
  }

  private static func quantized(_ value: Float) -> Int {
    Int((value * 100).rounded())
  }

  private static func drawn(_ scene: GridMetalScene) -> Drawn {
    func offset(_ slot: Float) -> (y: Float, kind: Float)? {
      let row = scene.rowOffsets[Int(slot)]
      return row.y == GridMetalRowKind.ghost.rawValue ? nil : (row.x, row.y)
    }
    func quads(_ quads: [GridMetalQuadInstance]) -> [Instance] {
      quads.compactMap { quad in
        guard let (y, kind) = offset(quad.rowSlot) else {
          return nil
        }
        let values = [quad.origin.x, quad.origin.y + y, quad.size.x, quad.size.y] + quad.color.elements + [kind]
        return Instance(values: values.map(quantized))
      }
      .sorted()
    }
    func glyphs(_ glyphs: GridMetalGlyphs) -> [Instance] {
      glyphs.batches.flatMap { batch in
        glyphs.instances[batch.start ..< batch.start + batch.count].compactMap { glyph in
          guard let (y, kind) = offset(glyph.rowSlot) else {
            return nil
          }
          let geometry = [glyph.origin.x, glyph.origin.y + y, glyph.size.x, glyph.size.y]
          let atlas = [glyph.uvOrigin.x, glyph.uvOrigin.y, glyph.uvSize.x, glyph.uvSize.y].map { $0 * 1000 }
          let values = geometry + atlas + glyph.color.elements + [glyph.backgroundLuminance, kind, Float(batch.page)]
          return Instance(values: values.map(quantized))
        }
      }
      .sorted()
    }
    return .init(
      backgrounds: quads(scene.backgroundQuads),
      cursorLine: quads(scene.cursorLineQuads),
      decorations: quads(scene.decorationQuads),
      glyphs: glyphs(scene.glyphs),
      cursor: quads(scene.cursorQuads),
      cursorGlyphs: glyphs(scene.cursorGlyphs),
    )
  }

  @Test func `extra cursors blink with the main one and scroll with the text`() throws {
    let renderer = try #require(GridMetalRenderer.shared)
    var session = Session(seed: 0)
    _ = try session.harness.frame(
      Redraw.call("mode_info_set", [true, [["cursor_shape": "block", "attr_id": 0]]]),
      Redraw.call("mode_change", ["normal", 0]),
      Redraw.call("grid_resize", [1, 10, 6]),
      Redraw.call("win_pos", [1, Redraw.window(5), 0, 0, 10, 6]),
      Redraw.call("default_colors_set", [0xDDDDDD, 0x202020, 0xFF0000, 0, 0]),
      Redraw.line(row: 1, "abc"),
      Redraw.flush,
    )
    session.harness.apply(Actions.SetExtraCursors(value: .init(
      positions: [.init(data: .init([5])): [.init(column: 1, row: 1), .init(column: 0, row: 3)]],
    )))
    let builder = GridMetalSceneBuilder(renderer: renderer)
    for (isShown, count) in [(true, 2), (false, 0), (true, 2)] {
      let (snapshot, bounds) = try session.snapshot(cursorBlinkingPhase: isShown, scrolls: true)
      let frame = try #require(builder.makeFrame(gridID: 1, snapshot: snapshot, updates: .init(), bounds: bounds, scale: 2))
      #expect(frame.scene.extraCursorQuads.count == count)
      #expect(frame.scene.extraCursorGlyphs.instances.isEmpty != isShown)
      #expect(frame.scene.rowOffsets[GridMetalScene.extraCursorsSlot].y == GridMetalRowKind.scrolling.rawValue)
      #expect(frame.scene.cursor == nil)
    }
  }

  @Test(arguments: [false, true])
  func `a blinked out cursor keeps its place only when filled`(isWindowKey: Bool) throws {
    let renderer = try #require(GridMetalRenderer.shared)
    var session = Session(seed: 0)
    _ = try session.harness.frame(
      Redraw.call("mode_info_set", [true, [["cursor_shape": "block", "attr_id": 0]]]),
      Redraw.call("mode_change", ["normal", 0]),
      Redraw.call("grid_resize", [1, 10, 6]),
      Redraw.call("default_colors_set", [0xDDDDDD, 0x202020, 0xFF0000, 0, 0]),
      Redraw.call("grid_cursor_goto", [1, 2, 3]),
      Redraw.flush,
    )
    let (shown, bounds) = try session.snapshot(isWindowKey: isWindowKey, scrolls: false)
    let (hidden, _) = try session.snapshot(cursorBlinkingPhase: false, isWindowKey: isWindowKey, scrolls: false)
    let shownFrame = try #require(GridMetalSceneBuilder(renderer: renderer)
      .makeFrame(gridID: 1, snapshot: shown, updates: .init(), bounds: bounds, scale: 2))
    let hiddenFrame = try #require(GridMetalSceneBuilder(renderer: renderer)
      .makeFrame(gridID: 1, snapshot: hidden, updates: .init(), bounds: bounds, scale: 2))

    if isWindowKey {
      #expect(shownFrame.scene.cursor?.isHidden == false)
      #expect(hiddenFrame.scene.cursor?.isHidden == true)
      #expect(hiddenFrame.scene.cursor?.quad.origin == shownFrame.scene.cursor?.quad.origin)
    } else {
      #expect(shownFrame.scene.cursorQuads.map { min($0.size.x, $0.size.y) } == [1, 1, 1, 1])
      #expect(hiddenFrame.scene.cursor == nil)
      #expect(hiddenFrame.scene.cursorQuads.isEmpty)
    }
  }

  @Test(arguments: [false, true])
  func `a scroll reports the rows it moved, smooth or not`(isSmooth: Bool) throws {
    let renderer = try #require(GridMetalRenderer.shared)
    var session = Session(seed: 0)
    _ = try session.harness.frame(
      Redraw.call("grid_resize", [1, 10, 6]),
      Redraw.call("default_colors_set", [0xDDDDDD, 0x202020, 0xFF0000, 0, 0]),
      Redraw.flush,
    )
    let updates = try session.harness.frame(Redraw.call("grid_scroll", [1, 1, 5, 0, 10, 2, 0]), Redraw.flush)
    let (snapshot, bounds) = try session.snapshot(scrolls: isSmooth)
    let frame = try #require(GridMetalSceneBuilder(renderer: renderer)
      .makeFrame(gridID: 1, snapshot: snapshot, updates: updates, bounds: bounds, scale: 2))
    let cellSize = snapshot.font.cellSize
    // Rows 1 to 4 of 6, with y up.
    #expect(frame.textScroll == .init(
      rect: .init(x: 0, y: cellSize.height, width: 10 * cellSize.width, height: 4 * cellSize.height),
      shift: 2 * cellSize.height,
    ))
  }

  @Test(arguments: [("underline", 1 ... 1), ("underdouble", 2 ... 2), ("underdashed", 3 ... 99), ("underdotted", 5 ... 99)])
  func `each kind of underline has its own pattern`(attribute: String, quadsCount: ClosedRange<Int>) throws {
    let renderer = try #require(GridMetalRenderer.shared)
    var session = Session(seed: 0)
    let updates = try session.harness.frame(
      Redraw.call("grid_resize", [1, 4, 1]),
      Redraw.call("hl_attr_define", [1, [.string(attribute): true, "special": 0xFF0000], [:], []]),
      Redraw.line(row: 0, "aaaa", highlightID: 1),
      Redraw.flush,
    )
    let (snapshot, bounds) = try session.snapshot(scrolls: false)
    let quads = try #require(GridMetalSceneBuilder(renderer: renderer)
      .makeFrame(gridID: 1, snapshot: snapshot, updates: updates, bounds: bounds, scale: 2)).scene.decorationQuads
    #expect(quadsCount.contains(quads.count), "\(quads.count) quads")
    #expect(quads.allSatisfy { $0.color.elements == [1, 0, 0, 1] && $0.size.y == 1 })
    #expect(quads.allSatisfy { $0.origin.x >= 0 && Double($0.origin.x + $0.size.x) <= bounds.width + 0.25 })
  }

  @Test func `an undercurl is one unbroken line across its cells`() throws {
    let renderer = try #require(GridMetalRenderer.shared)
    var session = Session(seed: 0)
    let updates = try session.harness.frame(
      Redraw.call("grid_resize", [1, 4, 1]),
      Redraw.call("hl_attr_define", [1, ["undercurl": true, "special": 0xFF0000], [:], []]),
      Redraw.line(row: 0, "aaaa", highlightID: 1),
      Redraw.flush,
    )
    let (snapshot, bounds) = try session.snapshot(scrolls: false)
    let scene = try #require(GridMetalSceneBuilder(renderer: renderer)
      .makeFrame(gridID: 1, snapshot: snapshot, updates: updates, bounds: bounds, scale: 2)).scene
    let cells = scene.glyphs.instances.filter { $0.color.elements == [1, 0, 0, 1] }
    #expect(scene.decorationQuads.isEmpty)
    #expect(cells.count == 4)
    #expect(zip(cells, cells.dropFirst()).allSatisfy { $0.origin.x + $0.size.x == $1.origin.x })
  }

  @Test func `thin strokes redraw text that did not change`() throws {
    let renderer = try #require(GridMetalRenderer.shared)
    let builder = GridMetalSceneBuilder(renderer: renderer)
    var session = Session(seed: 0)
    func isCorrectedForContrast(_ updates: State.Updates) throws -> [Bool] {
      let (snapshot, bounds) = try session.snapshot(scrolls: false)
      let frame = try #require(builder.makeFrame(gridID: 1, snapshot: snapshot, updates: updates, bounds: bounds, scale: 2))
      return frame.scene.glyphs.instances.map { $0.backgroundLuminance >= 0 }
    }
    let first = try session.harness.frame(
      Redraw.call("grid_resize", [1, 4, 2]),
      Redraw.call("default_colors_set", [0xDDDDDD, 0x202020, 0xFF0000, 0, 0]),
      Redraw.call("hl_attr_define", [1, ["foreground": 0x202020, "background": 0xDDDDDD], [:], []]),
      Redraw.line(row: 0, "aa"),
      Redraw.line(row: 1, "aa", highlightID: 1),
      Redraw.flush,
    )
    #expect(try isCorrectedForContrast(first) == [true, true, true, true])
    let dark = try session.harness.frame(Actions.SetThinStrokes(value: .darkBackgrounds))
    #expect(try isCorrectedForContrast(dark).count(where: \.self) == 2)
    let always = try session.harness.frame(Actions.SetThinStrokes(value: .always))
    #expect(try isCorrectedForContrast(always) == [false, false, false, false])
  }

  /// Rows to scroll by, rows to animate and rows shown past the edge.
  @Test(arguments: [(14, 14, 14, false), (-14, -14, 14, false), (16, 6, 6, true), (-300, -6, 6, true)])
  func `a redraw that scrolls the window slides the old rows out`(scrolled: Int, animated: Int, ghosts: Int, isJump: Bool) throws {
    let renderer = try #require(GridMetalRenderer.shared)
    let builder = GridMetalSceneBuilder(renderer: renderer)
    var session = Session(seed: 0)
    let lines = { (first: String) in (0 ..< 16).map { Redraw.line(row: $0, $0 == 0 ? first : "same") } }
    func frame(_ calls: [Value], updates change: (inout State.Updates) -> Void = { _ in }) throws -> GridPreparedMetalFrame {
      var updates = try #require(try session.harness.apply(Actions.ApplyUIEvents(uiEvents: Redraw.events(calls + [Redraw.flush]))))
      change(&updates)
      let (snapshot, bounds) = try session.snapshot(scrolls: true)
      return try #require(builder.makeFrame(gridID: 1, snapshot: snapshot, updates: updates, bounds: bounds, scale: 2))
    }
    _ = try frame([
      Redraw.call("grid_resize", [1, 10, 16]),
      Redraw.call("default_colors_set", [0xDDDDDD, 0x202020, 0xFF0000, 0, 0]),
    ] + lines("old"))
    _ = try frame([Redraw.line(row: 1, "same")])
    let jumped = try frame(lines("new")) { $0.viewportScrolls = [1: scrolled] }

    let distance: CGFloat = .init(animated) * session.harness.state.font.cellHeight
    #expect(jumped.isJump == isJump)
    #expect(jumped.scrolledBy == distance)
    #expect(jumped.scene.rowOffsets.count { $0.y == GridMetalRowKind.ghost.rawValue } == ghosts)
  }

  @Test func `the cursor line leaves nothing in the rows that scroll out`() throws {
    let renderer = try #require(GridMetalRenderer.shared)
    let builder = GridMetalSceneBuilder(renderer: renderer)
    var session = Session(seed: 0)
    func scene(_ calls: Value...) throws -> GridMetalScene {
      let updates = try session.harness.frame(Actions.ApplyUIEvents(uiEvents: Redraw.events(calls + [Redraw.flush])))
      let (snapshot, bounds) = try session.snapshot(scrolls: true)
      return try #require(builder.makeFrame(gridID: 1, snapshot: snapshot, updates: updates, bounds: bounds, scale: 2)).scene
    }
    let cursorLine: Value = ["kind": "ui", "ui_name": "CursorLine", "id": 1]
    let before = try scene(
      Redraw.call("grid_resize", [1, 4, 4]),
      Redraw.call("default_colors_set", [0xDDDDDD, 0x202020, 0xFF0000, 0, 0]),
      Redraw.call(
        "hl_attr_define",
        [1, ["background": 0x404040], [:], [cursorLine]],
        [2, ["background": 0x00FF00], [:], [cursorLine, ["kind": "ui", "ui_name": "Search", "id": 2]]],
      ),
      Redraw.line(row: 0, "aa", highlightID: 1),
      Redraw.line(row: 0, column: 2, "bb", highlightID: 2),
    )
    let after = try scene(
      Redraw.call("grid_scroll", [1, 0, 4, 0, 4, 1, 0]),
      Redraw.line(row: 0, "aaaa", highlightID: 1),
      Redraw.line(row: 3, "    "),
    )

    let slot = Float(GridMetalScene.cursorLineSlot)
    let lines = [before, after].map { $0.cursorLineQuads.filter { $0.rowSlot == slot } }
    #expect(lines.map(\.count) == [1, 1])
    #expect(lines[0][0].origin == lines[1][0].origin && lines[0][0].size == lines[1][0].size)
    #expect(before.cursorLineQuads.count == 2)
    let left = after.cursorLineQuads.filter { $0.rowSlot != slot }
    #expect(left.map(\.color.elements) == [[0, 1, 0, 1]])
    #expect(left.allSatisfy { after.rowOffsets[Int($0.rowSlot)].y == GridMetalRowKind.ghost.rawValue })
  }

  @Test func `no two builders give a scene the same revision`() throws {
    let renderer = try #require(GridMetalRenderer.shared)
    var session = Session(seed: 0)
    let updates = try session.harness.frame(Redraw.call("grid_resize", [1, 4, 1]), Redraw.flush)
    let (snapshot, bounds) = try session.snapshot(scrolls: false)
    let revisions = try (0 ..< 3).map { _ in
      try #require(GridMetalSceneBuilder(renderer: renderer)
        .makeFrame(gridID: 1, snapshot: snapshot, updates: updates, bounds: bounds, scale: 2)).staticRevision
    }
    #expect(Set(revisions).count == 3)
  }

  @Test(arguments: 0 ..< 40)
  func `a builder with caches draws what a fresh one does`(seed: UInt64) throws {
    let renderer = try #require(GridMetalRenderer.shared)
    let builder = GridMetalSceneBuilder(renderer: renderer)
    var session = Session(seed: seed)
    let scrolls = seed.isMultiple(of: 2)
    try session.harness.redraw(
      Redraw.call("mode_info_set", [true, [["cursor_shape": "block", "attr_id": 0]]]),
      Redraw.call("mode_change", ["normal", 0]),
      Redraw.call("grid_resize", [1, .integer(session.columns), .integer(session.rows)]),
      Redraw.call("default_colors_set", [0xDDDDDD, 0x202020, 0xFF0000, 0, 0]),
    )

    for step in 0 ..< 40 {
      let updates: State.Updates
      var cursorBlinkingPhase = true
      if step > 0, session.chance(0.1) {
        session.log.append("blink")
        updates = .init()
        cursorBlinkingPhase = false
      } else {
        let calls = session.batch() + [Redraw.flush]
        let frameUpdates = try session.harness.apply(Actions.ApplyUIEvents(uiEvents: Redraw.events(calls)))
        updates = try #require(frameUpdates)
      }
      let (snapshot, bounds) = try session.snapshot(cursorBlinkingPhase: cursorBlinkingPhase, scrolls: scrolls)
      let cached = try #require(builder.makeFrame(gridID: 1, snapshot: snapshot, updates: updates, bounds: bounds, scale: 2))
      let fresh = try #require(GridMetalSceneBuilder(renderer: renderer)
        .makeFrame(gridID: 1, snapshot: snapshot, updates: .init(), bounds: bounds, scale: 2))
      if let difference = Self.drawn(cached.scene).difference(from: Self.drawn(fresh.scene)) {
        Issue.record("seed \(seed) after \(session.log.joined(separator: " → ")): \(difference)")
        return
      }
    }
    session.harness.expectClean()
  }
}

private extension SIMD4<Float> {
  var elements: [Float] {
    [x, y, z, w]
  }
}
