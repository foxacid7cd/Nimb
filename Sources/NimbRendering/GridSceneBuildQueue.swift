// SPDX-License-Identifier: MIT

import Foundation
import NimbCore
import NimbState
import Synchronization

public protocol GridSceneBuilding: AnyObject {
  func makeFrame(
    gridID: Grid.ID,
    snapshot: GridDrawSnapshot,
    updates: State.Updates,
    bounds: CGRect,
    scale: CGFloat,
  )
    -> GridPreparedMetalFrame?
}

extension GridMetalSceneBuilder: GridSceneBuilding { }

public protocol GridRenderTarget: AnyObject {
  @MainActor
  func update(gridID: Grid.ID, renderInput: GridRenderInput?)
  @MainActor
  func render()
}

/// Turns a window's grid snapshots into Metal frames away from the main actor.
/// One drain task for its grids, so delivery stays ordered.
public final class GridSceneBuildQueue: Sendable {
  /// Unchecked because the target is reached only on the main actor and the
  /// builder only under `buildLock`. `bounds`/`scale` are captured at submit time.
  private struct Request: @unchecked Sendable {
    let gridID: Grid.ID
    let target: any GridRenderTarget
    let builder: any GridSceneBuilding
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

  /// Every window's builds share the glyph atlas, so they all take turns.
  private static let buildLock = Mutex(())

  private let storage = Mutex(Storage())

  public init() { }

  @MainActor
  public func submit(
    gridID: Grid.ID,
    target: any GridRenderTarget,
    builder: any GridSceneBuilding,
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
  public func setPaused(_ isPaused: Bool) {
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
  public func buildNow(
    gridID: Grid.ID,
    builder: any GridSceneBuilding,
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
    let metalFrame = Self.buildLock.withLock { _ in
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
        // Taken under the build lock, so buildNow finds the request either
        // still pending or already built, never lost between the two.
        Self.buildLock.withLock { _ in
          guard let request = storage.withLock({ $0.requests.removeValue(forKey: gridID) }) else {
            return nil
          }
          let frame = request.builder.makeFrame(
            gridID: request.gridID,
            snapshot: request.snapshot,
            updates: request.updates,
            bounds: request.bounds,
            scale: request.scale,
          )
          return (request, frame)
        }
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
