// SPDX-License-Identifier: MIT

import AppKit
import QuartzCore
import Synchronization

/// Shows finished grid frames on the display's refresh from a thread of its
/// own, so main-thread work can neither delay nor bunch them.
final nonisolated class GridDisplayClock: NSObject, @unchecked Sendable {
  /// Layers are only shown from inside the clock's transaction.
  private struct PendingLayer: @unchecked Sendable {
    let layer: GridLayer
  }

  private struct State {
    var pending = [ObjectIdentifier: PendingLayer]()
    var isRunning = false
  }

  static let shared = GridDisplayClock()

  private let state = Mutex(State())
  private let runLoop: CFRunLoop
  /// Only touched on the clock thread.
  private var displayLink: CADisplayLink? = nil

  override private init() {
    let started = DispatchSemaphore(value: 0)
    nonisolated(unsafe) var runLoop: CFRunLoop?
    let thread = Thread {
      runLoop = CFRunLoopGetCurrent()
      RunLoop.current.add(NSMachPort(), forMode: .default)
      started.signal()
      while true {
        RunLoop.current.run(mode: .default, before: .distantFuture)
      }
    }
    thread.name = "foxacid7cd.Nimb.display-clock"
    thread.qualityOfService = .userInteractive
    thread.start()
    started.wait()
    self.runLoop = runLoop!
    super.init()
  }

  /// Follows the display `view` is on.
  @MainActor
  func attach(to view: NSView) {
    let link = view.displayLink(target: self, selector: #selector(tick))
    link.isPaused = true
    perform { [self] in
      displayLink?.invalidate()
      link.add(to: .current, forMode: .default)
      displayLink = link
      link.isPaused = !state.withLock(\.isRunning)
    }
  }

  /// Shows the layer's ready frame on the next refresh.
  func requestShow(_ layer: GridLayer) {
    let shouldStart = state.withLock { state in
      state.pending[ObjectIdentifier(layer)] = .init(layer: layer)
      defer { state.isRunning = true }
      return !state.isRunning
    }
    if shouldStart {
      perform { [self] in
        if let displayLink {
          displayLink.isPaused = false
        } else {
          tick()
        }
      }
    }
  }

  /// One transaction for every grid, so they change on the same refresh.
  @objc private func tick() {
    let layers = state.withLock { state in
      defer { state.pending.removeAll(keepingCapacity: true) }
      state.isRunning = !state.pending.isEmpty
      return Array(state.pending.values)
    }
    guard !layers.isEmpty else {
      displayLink?.isPaused = true
      return
    }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    for pending in layers {
      pending.layer.showReadyFrame()
    }
    CATransaction.commit()
  }

  private func perform(_ block: @escaping () -> Void) {
    CFRunLoopPerformBlock(runLoop, CFRunLoopMode.defaultMode.rawValue, block)
    CFRunLoopWakeUp(runLoop)
  }
}
