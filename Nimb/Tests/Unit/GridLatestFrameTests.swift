// SPDX-License-Identifier: MIT

@testable import NimbRendering
import CoreGraphics
import Metal
import NimbState
import Testing

@MainActor
struct GridLatestFrameTests {
  private var latest = GridLatestFrame()

  @Test mutating func `a frame older than the current one changes nothing`() {
    let results = [
      update(sequence: 2, frame(), at: 0),
      update(sequence: 1, frame(scrolledBy: 32), at: 0),
    ]
    #expect(results == [true, false])
    #expect(latest.input?.sequence == 2)
    #expect(latest.scrollSpring.isAtRest)

    update(sequence: 3, frame(), at: 0)
    #expect(latest.input?.sequence == 3)
  }

  @Test mutating func `a frame without a sequence is always taken`() {
    update(sequence: 2, frame(), at: 0)
    update(sequence: 0, frame(), at: 0)
    #expect(latest.input?.sequence == 0)
  }

  @Test mutating func `no input drops the current frame`() {
    update(sequence: 2, frame(), at: 0)
    let isTaken = latest.update(with: nil, at: 0)
    #expect(isTaken)
    #expect(latest.input == nil)
  }

  @Test mutating func `a scroll starts the text where it was`() {
    update(sequence: 1, frame(scrolledBy: 32), at: 0)
    #expect(latest.scrollSpring.offset(at: 0, scale: 2) == -32)
    #expect(latest.scrollSpring.blurTravel(at: 0) == 0)
  }

  @Test mutating func `a scroll starts no further off than the region is tall`() {
    update(sequence: 1, frame(scrolledBy: 500), at: 0)
    #expect(latest.scrollSpring.offset(at: 0, scale: 2) == -300)
  }

  @Test mutating func `a jump smears the text`() {
    update(sequence: 1, frame(scrolledBy: 96, isJump: true), at: 0)
    #expect(latest.scrollSpring.offset(at: 0, scale: 2) == -96)
    #expect(latest.scrollSpring.blurTravel(at: 0) > 0)
  }

  @Test mutating func `a scroll goes on through frames that do not move the text`() {
    update(sequence: 1, frame(scrolledBy: 32), at: 0)
    var undisturbed = latest.scrollSpring
    update(sequence: 2, frame(), at: 0.01)
    update(sequence: 3, nil, at: 0.02)
    #expect(latest.scrollSpring.offset(at: 0.03, scale: 2) == undisturbed.offset(at: 0.03, scale: 2))
    #expect(!latest.scrollSpring.isAtRest)
  }

  @Test mutating func `text that moved some other way stops the scroll`() {
    update(sequence: 1, frame(scrolledBy: 32), at: 0)
    update(sequence: 2, frame(scrolledBy: nil), at: 0.01)
    #expect(latest.scrollSpring.isAtRest)
  }

  @Test mutating func `a grid that no longer scrolls smoothly stops the scroll`() {
    update(sequence: 1, frame(scrolledBy: 32), at: 0)
    update(sequence: 2, frame(region: nil), at: 0.01)
    #expect(latest.scrollSpring.isAtRest)
  }

  @Test mutating func `the cursor line stays where it is while the text scrolls past`() {
    update(sequence: 1, frame(cursorLineY: 300), at: 0)
    update(sequence: 2, frame(scrolledBy: 32, cursorLineY: 300), at: 0)
    #expect(latest.scrollSpring.offset(at: 0, scale: 2) == -32)
    #expect(latest.cursorLineSpring.isAtRest)
  }

  @Test mutating func `the cursor line moves along with its text`() {
    update(sequence: 1, frame(cursorLineY: 100), at: 0)
    update(sequence: 2, frame(scrolledBy: 32, cursorLineY: 132), at: 0)
    for time in [0, 0.01, 0.05] {
      let offset = latest.scrollSpring.offset(at: time, scale: 2)
      #expect(latest.cursorLineSpring.offset(at: time, scale: 2) == offset)
    }
  }

  @Test mutating func `the cursor line does not slide on a jump`() {
    update(sequence: 1, frame(cursorLineY: 100), at: 0)
    update(sequence: 2, frame(scrolledBy: 96, isJump: true, cursorLineY: 200), at: 0)
    #expect(latest.cursorLineSpring.isAtRest)
  }

  @discardableResult
  private mutating func update(sequence: Int, _ metalFrame: GridPreparedMetalFrame?, at now: Double) -> Bool {
    latest.update(with: .init(sequence: sequence, metalFrame: metalFrame), at: now)
  }

  private func frame(
    region: Range<CGFloat>? = 16 ..< 316,
    scrolledBy: CGFloat? = 0,
    isJump: Bool = false,
    cursorLineY: Float? = nil,
  )
    -> GridPreparedMetalFrame
  {
    var scene = GridMetalScene()
    scene.cursorLineQuads = cursorLineY.map { y in
      [.init(origin: .init(0, y), size: .init(80, 16), color: .one, rowSlot: Float(GridMetalScene.cursorLineSlot))]
    } ?? []
    return .init(
      scene: scene,
      staticRevision: 0,
      atlasTextures: [:],
      clearColor: .init(),
      scrollRegion: region,
      scrolledBy: scrolledBy,
      isJump: isJump,
    )
  }
}

@MainActor
extension GridRenderInput {
  /// Of an empty grid, for tests of what happens to its frames.
  init(sequence: Int, metalFrame: GridPreparedMetalFrame?) {
    self.init(
      snapshot: .init(
        size: .init(columnsCount: 1, rowsCount: 1),
        drawRuns: .init(rowDrawRuns: []),
        upsideDownTransform: .identity,
        font: Font(),
        appearance: Appearance(),
        cursorBlinkingPhase: true,
        isBusy: false,
        isWindowKey: true,
      ),
      updates: .init(),
      metalFrame: metalFrame,
      sequence: sequence,
    )
  }
}
