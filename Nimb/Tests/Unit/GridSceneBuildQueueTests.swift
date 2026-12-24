// SPDX-License-Identifier: MIT

import Foundation
import NimbCore
import NimbRendering
import NimbState
import Synchronization
import Testing

/// Serialized because every queue shares one build lock, which some tests hold.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct GridSceneBuildQueueTests {
  private struct Build {
    var gridID: Grid.ID
    var updates: State.Updates
    var isShowingCursor: Bool
    var isOnMainThread: Bool
  }

  private final class FakeBuilder: GridSceneBuilding, Sendable {
    let started: AsyncStream<Void>

    private let startedContinuation: AsyncStream<Void>.Continuation
    private let isHeld: Bool
    private let gate = DispatchSemaphore(value: 0)
    private let recorded = Mutex<[Build]>([])

    var builds: [Build] {
      recorded.withLock { $0 }
    }

    /// Held, each build waits for a `release()`.
    init(isHeld: Bool = false) {
      self.isHeld = isHeld
      (started, startedContinuation) = AsyncStream.makeStream()
    }

    func release() {
      gate.signal()
    }

    func makeFrame(
      gridID: Grid.ID,
      snapshot: GridDrawSnapshot,
      updates: State.Updates,
      bounds _: CGRect,
      scale _: CGFloat,
    )
      -> GridPreparedMetalFrame?
    {
      startedContinuation.yield()
      if isHeld {
        gate.wait()
      }
      recorded.withLock {
        $0.append(.init(
          gridID: gridID,
          updates: updates,
          isShowingCursor: snapshot.cursorBlinkingPhase,
          isOnMainThread: pthread_main_np() != 0,
        ))
      }
      return nil
    }
  }

  @MainActor
  private final class FakeTarget: GridRenderTarget {
    private(set) var delivered = [(gridID: Grid.ID, input: GridRenderInput)]()
    private(set) var rendersCount = 0

    private let renders: AsyncStream<Void>
    private let rendersContinuation: AsyncStream<Void>.Continuation

    init() {
      (renders, rendersContinuation) = AsyncStream.makeStream()
    }

    func update(gridID: Grid.ID, renderInput: GridRenderInput?) {
      if let renderInput {
        delivered.append((gridID, renderInput))
      }
    }

    func render() {
      rendersCount += 1
      rendersContinuation.yield()
    }

    func nextRender() async {
      for await _ in renders {
        return
      }
    }
  }

  private let queue = GridSceneBuildQueue()
  private let builder = FakeBuilder()
  private let target = FakeTarget()

  @Test func `a batch keeps the order it was submitted in and renders once`() async {
    queue.setPaused(true)
    for gridID in [3, 1, 2] {
      submit(gridID)
    }
    queue.setPaused(false)
    await target.nextRender()

    #expect(target.delivered.map(\.gridID) == [3, 1, 2])
    #expect(target.delivered.map(\.input.sequence) == [1, 2, 3])
    #expect(target.rendersCount == 1)
  }

  @Test func `requests for one grid become one build of the newest snapshot`() async throws {
    queue.setPaused(true)
    submit(1, updates: .init(isTitleUpdated: true), isShowingCursor: true, redrawReceivedAt: 5)
    submit(1, updates: .init(isCursorUpdated: true), isShowingCursor: false)
    queue.setPaused(false)
    await target.nextRender()

    let build = try #require(builder.builds.first)
    #expect(builder.builds.count == 1)
    #expect(!build.isShowingCursor)
    #expect(build.updates.isTitleUpdated)
    #expect(build.updates.isCursorUpdated)
    let input = try #require(target.delivered.first?.input)
    #expect(input.updates.isTitleUpdated)
    #expect(input.redrawReceivedAt == 5)
    #expect(input.sequence == 2)
  }

  @Test func `nothing is built while paused`() async {
    queue.setPaused(true)
    submit(1)

    let otherTarget = FakeTarget()
    submit(2, to: GridSceneBuildQueue(), target: otherTarget, builder: FakeBuilder())
    await otherTarget.nextRender()
    #expect(builder.builds.isEmpty)

    queue.setPaused(false)
    await target.nextRender()
    #expect(target.delivered.map(\.gridID) == [1])
  }

  @Test func `only an immediate build runs on the main thread`() async {
    submit(1)
    await target.nextRender()
    _ = buildNow(1)
    #expect(builder.builds.map(\.isOnMainThread) == [false, true])
  }

  @Test func `an immediate build takes over the pending request`() async {
    queue.setPaused(true)
    submit(1, updates: .init(isTitleUpdated: true), redrawReceivedAt: 5)
    submit(2)
    let input = buildNow(1, updates: .init(isCursorUpdated: true))
    #expect(input.updates.isTitleUpdated)
    #expect(input.updates.isCursorUpdated)
    #expect(input.redrawReceivedAt == 5)
    #expect(input.sequence == 3)

    queue.setPaused(false)
    await target.nextRender()
    #expect(target.delivered.map(\.gridID) == [2])
    #expect(builder.builds.map(\.gridID) == [1, 2])
  }

  @Test func `a request made during a build is built after it`() async {
    let builder = FakeBuilder(isHeld: true)
    submit(1, builder: builder)
    await wait(for: builder.started)
    submit(1, builder: builder)
    builder.release()
    builder.release()
    await target.nextRender()
    await target.nextRender()
    #expect(target.delivered.map(\.input.sequence) == [1, 2])
  }

  @Test func `a pause during a build holds back what comes after it`() async {
    let builder = FakeBuilder(isHeld: true)
    submit(1, builder: builder)
    await wait(for: builder.started)
    queue.setPaused(true)
    submit(2, builder: builder)
    builder.release()
    await target.nextRender()
    #expect(target.delivered.map(\.gridID) == [1])

    queue.setPaused(false)
    builder.release()
    await target.nextRender()
    #expect(target.delivered.map(\.gridID) == [1, 2])
  }

  @Test func `an immediate build never misses updates submitted before it`() async throws {
    let snapshot = snapshot()
    for _ in 0 ..< 100 {
      let builder = FakeBuilder()
      let slowBuilder = FakeBuilder(isHeld: true)
      submit(1, builder: builder, updates: .init(isTitleUpdated: true))
      // Lets the queue reach grid 1 while grid 2 holds the lock, as when a
      // layout change builds several grids in a row.
      await Task.yield()
      DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(1)) {
        slowBuilder.release()
      }
      for (gridID, builder) in [(2, slowBuilder), (1, builder)] {
        _ = queue.buildNow(
          gridID: gridID,
          builder: builder,
          snapshot: snapshot,
          updates: .init(isCursorUpdated: true),
          bounds: .zero,
          scale: 2,
          redrawReceivedAt: nil,
        )
      }

      let builds = builder.builds
      let immediate = try #require(builds.firstIndex { $0.isOnMainThread })
      let seen = builds[...immediate].map(\.updates.isTitleUpdated)
      #expect(seen.contains(true))
    }
  }

  private func wait(for stream: AsyncStream<Void>) async {
    for await _ in stream {
      return
    }
  }

  private func snapshot(isShowingCursor: Bool = true) -> GridDrawSnapshot {
    .init(
      size: .init(columnsCount: 1, rowsCount: 1),
      drawRuns: .init(rowDrawRuns: []),
      upsideDownTransform: .identity,
      font: Font(),
      appearance: Appearance(),
      cursorBlinkingPhase: isShowingCursor,
      isBusy: false,
      isWindowKey: true,
    )
  }

  private func submit(
    _ gridID: Grid.ID,
    to queue: GridSceneBuildQueue? = nil,
    target: FakeTarget? = nil,
    builder: FakeBuilder? = nil,
    updates: State.Updates = .init(),
    isShowingCursor: Bool = true,
    redrawReceivedAt: TimeInterval? = nil,
  ) {
    (queue ?? self.queue).submit(
      gridID: gridID,
      target: target ?? self.target,
      builder: builder ?? self.builder,
      snapshot: snapshot(isShowingCursor: isShowingCursor),
      updates: updates,
      bounds: .zero,
      scale: 2,
      redrawReceivedAt: redrawReceivedAt,
    )
  }

  private func buildNow(
    _ gridID: Grid.ID,
    builder: FakeBuilder? = nil,
    updates: State.Updates = .init(),
  )
    -> GridRenderInput
  {
    queue.buildNow(
      gridID: gridID,
      builder: builder ?? self.builder,
      snapshot: snapshot(),
      updates: updates,
      bounds: .zero,
      scale: 2,
      redrawReceivedAt: nil,
    )
  }
}
