// SPDX-License-Identifier: MIT

// Explicitly nonisolated: the app target defaults to MainActor, and the whole
// point of this type is to run off it.

import AppKit
import NimbCore
import NimbState
import Synchronization

/// Turns grid snapshots into Metal frames away from the main actor. One drain
/// task for all grids, so delivery stays ordered and the atlas sees one thread.
final nonisolated class GridSceneBuildQueue: Sendable {
  /// Unchecked because it carries a CALayer and a builder, both reached only
  /// from the drain task. `bounds`/`scale` are captured at submit time.
  private struct Request: @unchecked Sendable {
    let gridID: Grid.ID
    let target: GridsSurfaceLayer
    let builder: GridMetalSceneBuilder
    let snapshot: GridDrawSnapshot
    var updates: State.Updates
    let bounds: CGRect
    let scale: CGFloat
    var redrawReceivedAt: TimeInterval? = nil
    var sequence = 0
  }

  private struct Storage {
    /// Latest request per grid. A grid that submits twice before the drain
    /// reaches it only gets built once, at its newest snapshot.
    var requests = [Grid.ID: Request]()
    /// Submission order, so grids are built in the order they were asked for
    /// rather than in dictionary order.
    var gridIDs = [Grid.ID]()
    var isDraining = false
    /// Set while no window shows the grids: requests keep coalescing, and the
    /// latest one per grid is built once they are visible again.
    var isPaused = false
    var nextSequence = 1
  }

  static let shared = GridSceneBuildQueue()

  private let storage = Mutex(Storage())
  /// Builds share the glyph atlas, so the drain and buildNow take turns.
  private let buildLock = Mutex(())

  private init() { }

  @MainActor
  func submit(
    gridID: Grid.ID,
    target: GridsSurfaceLayer,
    builder: GridMetalSceneBuilder,
    snapshot: GridDrawSnapshot,
    updates: State.Updates,
    bounds: CGRect,
    scale: CGFloat,
    redrawReceivedAt: TimeInterval?,
  ) {
    var request = Request(
      gridID: gridID,
      target: target,
      builder: builder,
      snapshot: snapshot,
      updates: updates,
      bounds: bounds,
      scale: scale,
      redrawReceivedAt: redrawReceivedAt,
    )

    let shouldStartDraining = storage.withLock { state in
      if let previous = state.requests[gridID] {
        var updates = previous.updates
        updates.formUnion(request.updates)
        request.updates = updates
        request.redrawReceivedAt = request.redrawReceivedAt ?? previous.redrawReceivedAt
        renderStats.count(.coalescedSceneRequests)
      } else {
        state.gridIDs.append(gridID)
      }
      request.sequence = state.nextSequence
      state.nextSequence += 1
      state.requests[gridID] = request
      guard !state.isDraining, !state.isPaused else {
        return false
      }
      state.isDraining = true
      return true
    }

    if shouldStartDraining {
      Task { await drain() }
    }
  }

  @MainActor
  func setPaused(_ isPaused: Bool) {
    let shouldStartDraining = storage.withLock { state in
      state.isPaused = isPaused
      guard !isPaused, !state.isDraining, !state.gridIDs.isEmpty else {
        return false
      }
      state.isDraining = true
      return true
    }
    if shouldStartDraining {
      Task { await drain() }
    }
  }

  /// Builds on the caller, for a frame presented in step with a layout change.
  /// Takes over any request still pending for the grid, updates included.
  @MainActor
  func buildNow(
    gridID: Grid.ID,
    builder: GridMetalSceneBuilder,
    snapshot: GridDrawSnapshot,
    updates: State.Updates,
    bounds: CGRect,
    scale: CGFloat,
    redrawReceivedAt: TimeInterval?,
  )
  -> GridRenderInput {
    var updates = updates
    var redrawReceivedAt = redrawReceivedAt
    let sequence = storage.withLock { state in
      if let pending = state.requests.removeValue(forKey: gridID) {
        var merged = pending.updates
        merged.formUnion(updates)
        updates = merged
        redrawReceivedAt = redrawReceivedAt ?? pending.redrawReceivedAt
        state.gridIDs.removeAll { $0 == gridID }
      }
      defer { state.nextSequence += 1 }
      return state.nextSequence
    }
    let metalFrame = buildLock.withLock { _ in
      builder.makeFrame(gridID: gridID, snapshot: snapshot, updates: updates, bounds: bounds, scale: scale)
    }
    return .init(
      snapshot: snapshot,
      updates: updates,
      metalFrame: metalFrame,
      redrawReceivedAt: redrawReceivedAt,
      sequence: sequence,
    )
  }

  /// Explicitly off the main actor: a bare `Task {}` from `submit` would
  /// inherit its isolation and put the build back where it came from.
  @concurrent
  private func drain() async {
    while true {
      let gridIDs = takePendingGridIDs()
      guard !gridIDs.isEmpty else {
        return
      }

      let frames = gridIDs.compactMap { gridID -> (Request, GridPreparedMetalFrame?)? in
        guard let request = storage.withLock({ $0.requests.removeValue(forKey: gridID) }) else {
          return nil
        }
        let frame = buildLock.withLock { _ in
          request.builder.makeFrame(
            gridID: request.gridID,
            snapshot: request.snapshot,
            updates: request.updates,
            bounds: request.bounds,
            scale: request.scale,
          )
        }
        return (request, frame)
      }

      await MainActor.run {
        for (request, metalFrame) in frames {
          request.target.update(
            gridID: request.gridID,
            renderInput: .init(
              snapshot: request.snapshot,
              updates: request.updates,
              metalFrame: metalFrame,
              redrawReceivedAt: request.redrawReceivedAt,
              sequence: request.sequence,
            ),
          )
        }
        // Every grid draws into the one surface, so one present covers the batch.
        frames.first?.0.target.render()
      }
    }
  }

  private func takePendingGridIDs() -> [Grid.ID] {
    storage.withLock { state in
      guard !state.gridIDs.isEmpty, !state.isPaused else {
        // Cleared under the same lock submit checks, so a request arriving now
        // starts a new drain rather than waiting on one that is returning.
        state.isDraining = false
        return []
      }

      let gridIDs = state.gridIDs
      state.gridIDs = []
      return gridIDs
    }
  }
}
