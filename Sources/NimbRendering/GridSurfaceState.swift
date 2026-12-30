// SPDX-License-Identifier: MIT

import CoreGraphics
import NimbState
import QuartzCore

/// The newest frame of every grid on the surface, where each goes, and the
/// animations between one surface frame and the next.
public struct GridSurfaceState: Sendable {
  public enum FloatKind: Sendable {
    case window
    /// Neovim's messages and command line, which look like the rest of the screen.
    case messages
  }

  public struct FloatEffects: Equatable, Sendable {
    /// Off, floating windows are opaque and flat.
    public var isEnabled: Bool
    public var isAnimated: Bool
    public var isTranslucent: Bool

    public init(isEnabled: Bool = true, isAnimated: Bool = true, isTranslucent: Bool = true) {
      self.isEnabled = isEnabled
      self.isAnimated = isAnimated
      self.isTranslucent = isTranslucent
    }
  }

  private struct Entry {
    var latest = GridLatestFrame()
    /// In the surface's points, origin at the bottom left.
    var frame = CGRect.zero
    var isActive = false
    var firstFrameGeneration = 0
    var hasSignalledFirstFrame = false
  }

  /// Whether what the surface shows is out of date.
  public var hasPendingFrame = false
  public var isMotionBlurred = true
  /// Off, the cursor jumps straight to where it goes.
  public var isCursorAnimated = true
  public var cursorShader = CursorShader.glide
  public var floatEffects = FloatEffects() {
    didSet {
      if floatEffects != oldValue {
        hasPendingFrame = true
      }
    }
  }

  private var grids = [Grid.ID: Entry]()
  /// Back to front.
  private var order = [Grid.ID]()
  private var redrawReceivedAt: CFTimeInterval? = nil
  private var frameClock = GridFrameClock()
  private var cursorAnimation = GridCursorAnimation()
  private var cursorGridID: Grid.ID? = nil
  /// The floating windows among `order`.
  private var floats = [Grid.ID: FloatKind]()
  private var floatAnimation = GridFloatAnimation()
  /// The floating windows of the last frame.
  private var drawnFloats = [GridSurfaceFrame.DrawnGrid]()
  private var closingFloats = [GridSurfaceFrame.DrawnGrid]()
  private var cellSize = CGSize.zero

  /// Seconds between the display's refreshes.
  public var refreshPeriod: CFTimeInterval {
    get { frameClock.refreshPeriod }
    set { frameClock.refreshPeriod = newValue }
  }

  public init() { }

  /// Ignores a grid that has no place yet, or was removed while its frame was built.
  public mutating func update(gridID: Grid.ID, with input: GridRenderInput?, at now: CFTimeInterval) {
    guard var entry = grids[gridID], entry.latest.update(with: input, at: now) else {
      return
    }
    grids[gridID] = entry
    // Carries the cursor with the text it sits on, so only a move across the
    // text animates.
    if
      let textScroll = input?.metalFrame?.textScroll,
      cursorGridID == gridID,
      let target = cursorAnimation.target,
      textScroll.rect.contains(CGPoint(x: target.midX - entry.frame.minX, y: target.midY - entry.frame.minY))
    {
      cursorAnimation.shift(by: .init(0, textScroll.shift))
    }
    if let received = input?.redrawReceivedAt {
      redrawReceivedAt = min(redrawReceivedAt ?? received, received)
    }
  }

  public mutating func setGrid(_ gridID: Grid.ID, frame: CGRect) {
    guard grids[gridID, default: .init()].frame != frame else {
      return
    }
    grids[gridID, default: .init()].frame = frame
    hasPendingFrame = true
  }

  public mutating func setGrid(_ gridID: Grid.ID, isActive: Bool) {
    guard grids[gridID, default: .init()].isActive != isActive else {
      return
    }
    grids[gridID, default: .init()].isActive = isActive
    hasPendingFrame = true
  }

  /// A floating window that was on screen still closes with its last frame.
  public mutating func removeGrid(_ gridID: Grid.ID) {
    grids[gridID] = nil
  }

  public mutating func setOrder(_ order: [Grid.ID], floats: [Grid.ID: FloatKind], cellSize: CGSize) {
    self.cellSize = cellSize
    guard self.order != order || self.floats != floats else {
      return
    }
    self.order = order
    self.floats = floats
    hasPendingFrame = true
  }

  /// Puts the cursor where it goes in the next frame at once.
  public mutating func resetCursorAnimation() {
    cursorAnimation = .init()
  }

  public mutating func resetFirstFrame(gridID: Grid.ID) {
    grids[gridID, default: .init()].firstFrameGeneration += 1
    grids[gridID, default: .init()].hasSignalledFirstFrame = false
  }

  /// Which of the first frames just drawn are still news.
  public mutating func signalFirstFrames(_ firstFrames: [(id: Grid.ID, generation: Int)]) -> [Grid.ID] {
    firstFrames.compactMap { id, generation in
      guard let entry = grids[id], entry.firstFrameGeneration == generation, !entry.hasSignalledFirstFrame else {
        return nil
      }
      grids[id]?.hasSignalledFirstFrame = true
      return id
    }
  }

  /// The grids to draw, back to front, with the first frames this pass shows,
  /// and the cursor. Asks for another frame while anything is mid-animation.
  public mutating func takeFrame(at now: CFTimeInterval, scale: CGFloat, surfaceSize: CGSize) -> GridSurfaceFrame {
    let now = frameClock.nextFrameTime(at: now)
    let drawnGrids = order.compactMap { drawGrid($0, at: now, scale: scale) }
    var frame = makeFrame(drawnGrids, at: now, surfaceSize: surfaceSize)
    frame.cursor = drawCursor(in: drawnGrids, at: now, scale: scale)
    frame.redrawReceivedAt = redrawReceivedAt
    redrawReceivedAt = nil
    return frame
  }

  private mutating func drawGrid(_ id: Grid.ID, at now: CFTimeInterval, scale: CGFloat) -> GridSurfaceFrame.DrawnGrid? {
    guard
      var entry = grids[id],
      entry.isActive,
      let metalFrame = entry.latest.input?.metalFrame,
      !entry.frame.isEmpty
    else {
      return nil
    }
    let blurTravel = isMotionBlurred ? entry.latest.scrollSpring.blurTravel(at: now) : 0
    let scrollOffset = entry.latest.scrollSpring.offset(at: now, scale: scale)
    let cursorLineOffset = entry.latest.cursorLineSpring.offset(at: now, scale: scale)
    grids[id] = entry
    if !entry.latest.scrollSpring.isAtRest || !entry.latest.cursorLineSpring.isAtRest {
      hasPendingFrame = true
    }
    return .init(
      id: id,
      metalFrame: metalFrame,
      frame: entry.frame,
      firstFrameGeneration: entry.hasSignalledFirstFrame ? nil : entry.firstFrameGeneration,
      scrollOffset: scrollOffset,
      cursorLineOffset: cursorLineOffset,
      blurTravel: blurTravel * scale < 1 ? 0 : blurTravel,
    )
  }

  /// Splits the grids into those below and the layers of floating windows.
  private mutating func makeFrame(
    _ drawnGrids: [GridSurfaceFrame.DrawnGrid],
    at now: CFTimeInterval,
    surfaceSize: CGSize,
  )
  -> GridSurfaceFrame {
    let progress = updateFloats(drawnGrids.filter { floats[$0.id] == .window }, at: now)
    let openFloats = drawnGrids.filter { floats[$0.id] != nil }
    let shownFloats = openFloats + closingFloats
    let layers = GridFloatLayers(
      frames: shownFloats.map { ($0.frame, floats[$0.id] == .messages) },
      surfaceSize: surfaceSize,
      cellSize: cellSize,
    ).layers
    guard floatEffects.isEnabled, layers.joined().contains(where: { $0.style != .plain }) else {
      return .init(grids: drawnGrids)
    }
    return .init(
      grids: drawnGrids.filter { floats[$0.id] == nil },
      layers: layers.map { layer in
        layer.map { item in
          .init(
            grid: shownFloats[item.index],
            style: item.style,
            isAttached: item.host != nil,
            progress: progress(shownFloats[item.host ?? item.index].id),
            isClosing: item.index >= openFloats.count,
            isTranslucent: floatEffects.isTranslucent,
          )
        }
      },
    )
  }

  /// Moves the opening and closing of floating windows on, and returns how much
  /// of each to show.
  private mutating func updateFloats(_ windows: [GridSurfaceFrame.DrawnGrid], at now: CFTimeInterval) -> (Grid.ID) -> Double {
    let visible = Dictionary(uniqueKeysWithValues: windows.map { ($0.id, $0.frame) })
    floatAnimation.update(visible: visible, at: now, isAnimated: floatEffects.isEnabled && floatEffects.isAnimated)
    let animation = floatAnimation
    let closing = animation.closing(at: now)
    closingFloats += drawnFloats.filter { visible[$0.id] == nil }.map(\.still)
    closingFloats.removeAll { closing[$0.id] == nil || visible[$0.id] != nil }
    drawnFloats = windows
    if !closing.isEmpty || visible.keys.contains(where: { animation.progress(of: $0, at: now) < 1 }) {
      hasPendingFrame = true
    }
    return { visible[$0] == nil ? closing[$0] ?? 1 : animation.progress(of: $0, at: now) }
  }

  private mutating func drawCursor(
    in drawnGrids: [GridSurfaceFrame.DrawnGrid],
    at now: CFTimeInterval,
    scale: CGFloat,
  )
  -> GridSurfaceFrame.DrawnCursor? {
    guard
      let grid = drawnGrids.last(where: { $0.metalFrame.scene.cursor != nil }),
      let cursor = grid.metalFrame.scene.cursor
    else {
      return nil
    }
    let quad = cursor.quad
    let rowOffset = grid.metalFrame.scene.rowOffsets[GridMetalScene.cursorSlot]
    let minX = grid.frame.minX + CGFloat(quad.origin.x)
    let minY = grid.frame.minY + CGFloat(quad.origin.y) + CGFloat(rowOffset.x)
    // Edges on whole pixels, so at rest it covers the pixels the quad did.
    let snapped = { (value: CGFloat) in (value * scale).rounded() / scale }
    let rect = CGRect(
      x: snapped(minX),
      y: snapped(minY),
      width: snapped(minX + CGFloat(quad.size.x)) - snapped(minX),
      height: snapped(minY + CGFloat(quad.size.y)) - snapped(minY),
    )
    cursorAnimation.move(to: rect, at: now, isAnimated: isCursorAnimated)
    cursorGridID = grid.id
    var corners = cursorAnimation.corners(at: now)
    if !cursorAnimation.isAtRest {
      hasPendingFrame = true
    }
    // A blink or busy_start hides it only once it has landed.
    guard !cursor.isHidden || !cursorAnimation.isAtRest else {
      return nil
    }
    var tail = cursorAnimation.tail
    var scrollClip: CGRect? = nil
    if grid.scrollOffset != 0, rowOffset.y == GridMetalRowKind.scrolling.rawValue, let region = grid.metalFrame.scrollRegion {
      corners = corners.map { $0 + .init(0, grid.scrollOffset) }
      tail += .init(0, grid.scrollOffset)
      scrollClip = .init(
        x: grid.frame.minX,
        y: grid.frame.minY + region.lowerBound,
        width: grid.frame.width,
        height: region.upperBound - region.lowerBound,
      )
    }
    return .init(
      grid: grid,
      corners: corners,
      color: quad.color,
      tail: tail,
      effectRadius: min(rect.width, rect.height) / 2,
      scrollOffset: scrollClip == nil ? 0 : grid.scrollOffset,
      scrollClip: scrollClip,
      shader: cursorShader,
      shaderTime: Float(now.truncatingRemainder(dividingBy: 4096)),
    )
  }
}
