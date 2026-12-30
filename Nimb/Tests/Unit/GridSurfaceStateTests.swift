// SPDX-License-Identifier: MIT

@testable import NimbRendering
import CoreGraphics
import Metal
import NimbState
import Testing

/// Grid 1 fills the surface, and grid 2 is its lower right quarter.
@MainActor
struct GridSurfaceStateTests {
  private static let size = CGSize(width: 800, height: 600)
  private static let quarter = CGRect(x: 400, y: 0, width: 400, height: 300)

  private var surface = GridSurfaceState()
  private var sequence = 0

  init() {
    show(1, at: .init(origin: .zero, size: Self.size))
    show(2, at: Self.quarter)
    setOrder([1, 2])
  }

  @Test mutating func `grids come back to front, without those that have nothing to show`() {
    show(3, at: Self.quarter)
    surface.setGrid(3, isActive: false)
    show(4, at: Self.quarter)
    update(4, nil)
    show(5, at: .zero)
    setOrder([2, 5, 4, 3, 1])
    let frame = take(at: 1)
    #expect(frame.grids.map(\.id) == [2, 1])
    #expect(frame.grids.first?.frame == Self.quarter)
    #expect(frame.layers.isEmpty && frame.cursor == nil)
    #expect(!surface.hasPendingFrame)
  }

  @Test mutating func `only a change asks for a frame`() {
    _ = take(at: 1)
    surface.setGrid(2, frame: Self.quarter)
    surface.setGrid(2, isActive: true)
    surface.floatEffects = .init()
    setOrder([1, 2])
    #expect(!surface.hasPendingFrame)

    let changes: [(inout GridSurfaceState) -> Void] = [
      { $0.setGrid(2, frame: .init(x: 0, y: 0, width: 400, height: 300)) },
      { $0.setGrid(2, isActive: false) },
      { $0.floatEffects.isTranslucent = false },
      { $0.setOrder([2, 1], floats: [:], cellSize: .zero) },
      { $0.setOrder([1, 2], floats: [2: .window], cellSize: .zero) },
    ]
    for change in changes {
      var changed = surface
      change(&changed)
      #expect(changed.hasPendingFrame)
    }
  }

  @Test mutating func `a scroll asks for frames until the text is in place`() {
    update(2, frame(scrolledBy: 32))
    let first = take(at: 0)
    #expect(first.grids[0].scrollOffset == 0)
    #expect(first.grids[1].scrollOffset < 0)
    #expect(surface.hasPendingFrame)
    #expect(take(at: 3).grids[1].scrollOffset == 0)
    #expect(!surface.hasPendingFrame)
  }

  @Test mutating func `a jump is smeared, unless motion blur is off`() {
    update(2, frame(scrolledBy: 96, isJump: true))
    var sharp = surface
    sharp.isMotionBlurred = false
    #expect(take(at: 0).grids[1].isBlurred)
    #expect(!sharp.takeFrame(at: 0, scale: 2, surfaceSize: Self.size).grids[1].isBlurred)
  }

  @Test mutating func `the earliest redraw is reported once`() {
    update(1, frame(), redrawReceivedAt: 5)
    update(2, frame(), redrawReceivedAt: 3)
    #expect(take(at: 6).redrawReceivedAt == 3)
    #expect(take(at: 7).redrawReceivedAt == nil)
  }

  @Test mutating func `a first frame is news once, and again after a reset`() {
    let firstFrames = take(at: 1).firstFrames
    #expect(surface.signalFirstFrames(firstFrames) == [1, 2])
    #expect(surface.signalFirstFrames(firstFrames).isEmpty)
    #expect(take(at: 2).firstFrames.isEmpty)

    surface.resetFirstFrame(gridID: 2)
    #expect(surface.signalFirstFrames(firstFrames).isEmpty)
    #expect(surface.signalFirstFrames(take(at: 3).firstFrames) == [2])
  }

  @Test mutating func `a floating window fades in, and out once it is gone`() throws {
    setOrder([1, 2], floats: [2: .window])
    let opening = take(at: 1)
    #expect(opening.grids.map(\.id) == [1])
    #expect(opening.allGrids.map(\.id) == [1, 2])
    #expect(try #require(opening.layers.first?.first).progress < 1)
    #expect(surface.hasPendingFrame)

    let open = try #require(take(at: 2).layers.first?.first)
    #expect(open.progress == 1 && !open.isClosing)
    #expect(!surface.hasPendingFrame)

    setOrder([1])
    let closing = try #require(take(at: 3).layers.first?.first)
    #expect(closing.grid.id == 2 && closing.isClosing && closing.progress < 1)
    #expect(surface.hasPendingFrame)

    #expect(take(at: 4).allGrids.map(\.id) == [1])
    #expect(!surface.hasPendingFrame)
  }

  @Test mutating func `a removed window still fades out`() throws {
    setOrder([1, 2], floats: [2: .window])
    _ = take(at: 1)
    _ = take(at: 2)

    surface.removeGrid(2)
    setOrder([1])
    #expect(try #require(take(at: 3).layers.first?.first).grid.id == 2)
    #expect(take(at: 4).allGrids.map(\.id) == [1])
  }

  @Test mutating func `a grid that comes back does not show what it had`() {
    surface.removeGrid(2)
    update(2, frame())
    surface.setGrid(2, frame: Self.quarter)
    surface.setGrid(2, isActive: true)
    #expect(take(at: 1).grids.map(\.id) == [1])

    update(2, frame())
    #expect(take(at: 2).grids.map(\.id) == [1, 2])
  }

  @Test mutating func `floats without effects are drawn as any other grid`() {
    setOrder([1, 2], floats: [2: .messages])
    #expect(take(at: 1).grids.map(\.id) == [1, 2])

    setOrder([1, 2], floats: [2: .window])
    surface.floatEffects.isEnabled = false
    let frame = take(at: 2)
    #expect(frame.grids.map(\.id) == [1, 2])
    #expect(frame.layers.isEmpty)
    #expect(!surface.hasPendingFrame)
  }

  @Test mutating func `the cursor sits on whole pixels, and goes when it blinks out`() throws {
    update(2, frame(cursorAt: .init(10.3, 20)))
    let cursor = try #require(take(at: 1).cursor)
    #expect(cursor.grid.id == 2)
    #expect(cursor.corners.first == .init(410.5, 20))
    #expect(cursor.scrollClip == nil)
    #expect(!surface.hasPendingFrame)

    update(2, frame(cursorAt: .init(10.3, 20), isCursorHidden: true))
    #expect(take(at: 2).cursor == nil)
  }

  @Test mutating func `the cursor rides a scroll inside the scrolling rows`() throws {
    update(2, frame(scrolledBy: 32, cursorAt: .init(10, 20)))
    let frame = take(at: 0)
    let cursor = try #require(frame.cursor)
    #expect(cursor.scrollOffset < 0)
    #expect(cursor.scrollOffset == frame.grids[1].scrollOffset)
    #expect(cursor.corners.first == .init(410, 20 + cursor.scrollOffset))
    #expect(cursor.scrollClip == .init(x: 400, y: 16, width: 400, height: 268))
  }

  @Test mutating func `the cursor glides, unless it stays on its text or has to jump`() {
    update(2, frame(cursorAt: .init(10, 20)))
    _ = take(at: 1)

    var scrolled = self
    let textScroll = GridMetalTextScroll(rect: .init(x: 0, y: 0, width: 400, height: 300), shift: 64)
    scrolled.update(2, frame(cursorAt: .init(10, 84), textScroll: textScroll))
    var reset = self
    reset.update(2, frame(cursorAt: .init(10, 84)))
    reset.surface.resetCursorAnimation()
    var still = self
    still.update(2, frame(cursorAt: .init(10, 84)))
    still.surface.isCursorAnimated = false
    update(2, frame(cursorAt: .init(10, 84)))

    let landed = SIMD2<Double>(410, 84)
    #expect(scrolled.take(at: 2).cursor?.corners.first == landed)
    #expect(reset.take(at: 2).cursor?.corners.first == landed)
    #expect(still.take(at: 2).cursor?.corners.first == landed)
    #expect(take(at: 2).cursor?.corners.first != landed)
    #expect(surface.hasPendingFrame)
  }

  @Test mutating func `the cursor and its line stay put while the text scrolls past`() throws {
    update(2, frame(cursorAt: .init(10, 20), hasCursorLine: true))
    _ = take(at: 0)
    update(2, frame(scrolledBy: 32, cursorAt: .init(10, 20), hasCursorLine: true))
    let frame = take(at: 0)
    #expect(frame.grids[1].scrollOffset < 0 && frame.grids[1].cursorLineOffset == 0)
    #expect(try #require(frame.cursor).corners.first == .init(410, 20))
  }

  @Test mutating func `the cursor line glides along with the cursor`() throws {
    update(2, frame(cursorAt: .init(10, 20), hasCursorLine: true))
    _ = take(at: 1)
    update(2, frame(cursorAt: .init(10, 84), hasCursorLine: true))
    _ = take(at: 2)
    let frame = take(at: 2.02)
    let distance = try #require(frame.cursor?.corners.first).y - 84
    #expect(distance < 0)
    #expect(abs(frame.grids[1].cursorLineOffset - distance) <= 0.25)
    #expect(take(at: 4).grids[1].cursorLineOffset == 0)
  }

  private mutating func show(_ id: Grid.ID, at rect: CGRect) {
    surface.setGrid(id, frame: rect)
    surface.setGrid(id, isActive: true)
    update(id, frame())
  }

  private mutating func setOrder(_ order: [Grid.ID], floats: [Grid.ID: GridSurfaceState.FloatKind] = [:]) {
    surface.setOrder(order, floats: floats, cellSize: .init(width: 8, height: 16))
  }

  private mutating func update(_ id: Grid.ID, _ metalFrame: GridPreparedMetalFrame?, redrawReceivedAt: Double? = nil) {
    sequence += 1
    var input = GridRenderInput(sequence: sequence, metalFrame: metalFrame)
    input.redrawReceivedAt = redrawReceivedAt
    surface.update(gridID: id, with: input, at: 0)
  }

  private mutating func take(at now: Double) -> GridSurfaceFrame {
    surface.hasPendingFrame = false
    return surface.takeFrame(at: now, scale: 2, surfaceSize: Self.size)
  }

  private func frame(
    scrolledBy: CGFloat? = nil,
    isJump: Bool = false,
    cursorAt origin: SIMD2<Float>? = nil,
    isCursorHidden: Bool = false,
    hasCursorLine: Bool = false,
    textScroll: GridMetalTextScroll? = nil,
  )
  -> GridPreparedMetalFrame {
    var scene = GridMetalScene()
    scene.rowOffsets[GridMetalScene.cursorSlot].y = GridMetalRowKind.scrolling.rawValue
    scene.cursor = origin.map { origin in
      .init(
        quad: .init(origin: origin, size: .init(8, 16), color: .one, rowSlot: Float(GridMetalScene.cursorSlot)),
        isHidden: isCursorHidden,
      )
    }
    if hasCursorLine, let origin {
      scene.cursorLineQuads = [
        .init(origin: .init(0, origin.y), size: .init(400, 16), color: .one, rowSlot: Float(GridMetalScene.cursorLineSlot)),
      ]
    }
    return .init(
      scene: scene,
      staticRevision: 0,
      atlasTextures: [:],
      clearColor: .init(),
      scrollRegion: 16 ..< 284,
      scrolledBy: scrolledBy,
      isJump: isJump,
      textScroll: textScroll,
    )
  }
}
