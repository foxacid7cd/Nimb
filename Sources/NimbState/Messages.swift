// SPDX-License-Identifier: MIT

import NimbCore
import NimbNeovim

public enum MessagesCorner: String, CaseIterable, Sendable {
  case left
  case right
}

/// Messages as ext_messages reports them, laid out for the grid Nimb shows them
/// in, along with what Neovim would put beside them in the last row.
struct Messages: Sendable {
  struct Message: Sendable {
    var id: Value
    var kind: String
    var chunks: [TextChunk]
    /// The `lastNumber` of when it was shown or last changed.
    var number: Int
    /// Printed by the command typed last.
    var isTyped: Bool
    var repeatsCount = 1
    /// Stays until a key is pressed, rather than for a few seconds.
    var awaitsKey = false
    private(set) var newlinesCount: Int

    var linesCount: Int {
      chunks.last?.text.last?.isNewline == true ? newlinesCount : newlinesCount + 1
    }

    /// Shell output matters most at its end, and anything else at its start.
    var showsEnd: Bool {
      kind.hasPrefix("shell_")
    }

    init(_ event: UIEvent.MsgShow, number: Int) throws {
      id = event.id
      kind = event.kind
      chunks = try event.content.map(TextChunk.init(raw:))
      self.number = number
      isTyped = event.trigger == "typed_cmd"
      newlinesCount = Self.newlinesCount(in: chunks)
    }

    private static func newlinesCount(in chunks: [TextChunk]) -> Int {
      chunks.reduce(into: 0) { count, chunk in
        count += chunk.text.utf8.count { $0 == 0x0A }
      }
    }

    mutating func append(_ message: Self) {
      id = message.id
      number = message.number
      chunks += message.chunks
      newlinesCount += message.newlinesCount
      // A long build prints far more than there is room to show.
      if showsEnd, chunks.count > 1000 {
        chunks.removeFirst(500)
      }
    }

    func rows(columnsCount: Int, maxRowsCount: Int, appearance: Appearance) -> [[Cell]] {
      var text = PanelText(columnsCount: columnsCount)
      if showsEnd {
        text.appendLines(lastLines(maxRowsCount), appearance: appearance)
      } else {
        text.appendLines(chunks.trimmingNewlines(), appearance: appearance, maxRowsCount: maxRowsCount)
      }
      if repeatsCount > 1 {
        text.append(" (\(repeatsCount))", highlightID: appearance.panelHighlightID(for: .moreMsg))
      }
      let isCutOff = text.rows.count > maxRowsCount || showsEnd && linesCount > maxRowsCount
      guard isCutOff, maxRowsCount > 1 else {
        return Array(text.rows.prefix(maxRowsCount))
      }

      let rowsCount = text.rows.count
      let shownRows = showsEnd ? max(0, rowsCount - maxRowsCount + 1) ..< rowsCount : 0 ..< maxRowsCount - 1
      let shownLinesCount = text.lineRows.count { shownRows.contains($0) }
      var more = PanelText(columnsCount: columnsCount)
      more.append(
        "[+\(max(1, linesCount - shownLinesCount))] g< to see all",
        highlightID: appearance.panelHighlightID(for: .moreMsg),
      )
      let shown = Array(text.rows[shownRows])
      return showsEnd ? more.rows + shown : shown + more.rows
    }

    private func lastLines(_ count: Int) -> [TextChunk] {
      var newlinesCount = 0
      var first = chunks.endIndex
      while first > chunks.startIndex, newlinesCount <= count {
        first -= 1
        newlinesCount += Self.newlinesCount(in: [chunks[first]])
      }
      return Array(chunks[first...]).trimmingNewlines()
    }
  }

  /// Each of these says how things are now, so the next one replaces it.
  private static let statusKinds: Set = ["", "completion", "search_count", "undo", "wildlist"]

  private static let modesInTitleBar = ["INSERT", "REPLACE", "SELECT", "TERMINAL", "VISUAL"]

  private(set) var shown = [Message]()
  /// Grows with every message.
  private(set) var lastNumber = 0
  private(set) var mode = ""
  private(set) var pendingKeys = ""
  private(set) var ruler = ""

  /// The most recent message, which another may replace or add to.
  private var lastID: Value? = nil
  /// The `lastNumber` of when Neovim last finished a frame.
  private var frameNumber = 0
  private var isFrameEmpty = false

  /// What the title bar shows of the last row.
  var status: String {
    [mode, pendingKeys, ruler].filter { !$0.isEmpty }.joined(separator: "  ")
  }

  init() { }

  private static func text(of content: [Value]) throws -> String {
    try content.map { try TextChunk(raw: $0).text }.joined().split(separator: " ").joined(separator: " ")
  }

  mutating func show(_ event: UIEvent.MsgShow) throws {
    guard event.kind != "empty" else {
      isFrameEmpty = lastNumber == frameNumber
      return
    }
    lastNumber += 1
    let message = try Message(event, number: lastNumber)
    let last = shown.lastIndex { $0.id == lastID }
    lastID = event.id

    // The pattern searched for. Its count follows, if there is one.
    guard event.kind != "search_cmd" else {
      return
    }
    if let index = shown.firstIndex(where: { $0.id == event.id }) ?? (event.replaceLast ? last : nil) {
      shown[index] = message
      return
    }
    if event.append, let last {
      shown[last].append(message)
      return
    }
    if Self.statusKinds.contains(event.kind) {
      shown.removeAll { $0.kind == event.kind && $0.number <= frameNumber }
    } else if let last = shown.last, last.kind == event.kind, last.chunks == message.chunks {
      shown[shown.count - 1] = message
      shown[shown.count - 1].repeatsCount = last.repeatsCount + 1
      return
    }
    shown.append(message)
  }

  mutating func clear() {
    shown = []
    lastID = nil
  }

  /// Ends the frame at a flush. Returns whether that changed what shows.
  mutating func endFrame() -> Bool {
    let isCleared = isFrameEmpty && lastNumber == frameNumber && !shown.isEmpty
    if isCleared {
      clear()
    }
    isFrameEmpty = false
    frameNumber = lastNumber

    let linesCount = shown.reduce(into: 0) { count, message in
      count += message.isTyped ? message.linesCount : 0
    }
    if linesCount > 1 {
      for index in shown.indices where shown[index].isTyped {
        shown[index].awaitsKey = true
      }
    }
    return isCleared
  }

  /// Drops what was left to read while typing the command line that closed.
  /// Returns whether there was any.
  mutating func commandLineClosed() -> Bool {
    lastID = nil
    for index in shown.indices {
      shown[index].isTyped = false
    }
    return removeAll(where: \.awaitsKey)
  }

  /// Drops messages that had their time, except long ones not typed for, which
  /// then wait for a key. Returns whether that changed any.
  mutating func expire(through number: Int) -> Bool {
    var isChanged = false
    for index in shown.indices where shown[index].number <= number && !shown[index].awaitsKey {
      isChanged = true
      shown[index].awaitsKey = shown[index].linesCount > 1
    }
    shown.removeAll { $0.number <= number && !$0.awaitsKey }
    return isChanged
  }

  mutating func dismiss(through number: Int) -> Bool {
    removeAll { $0.number <= number && $0.awaitsKey }
  }

  mutating func setMode(_ content: [Value]) throws {
    let text = try Self.text(of: content)
    let name = Self.modesInTitleBar.lazy.map { "-- \($0) --" }.first { text.hasPrefix($0) }
    mode = String(text.dropFirst(name?.count ?? 0).drop { $0 == " " })
  }

  mutating func setPendingKeys(_ content: [Value]) throws {
    pendingKeys = try Self.text(of: content)
  }

  mutating func setRuler(_ content: [Value]) throws {
    ruler = try Self.text(of: content)
  }

  /// In a lower corner, over the windows that end at `bottomRow`.
  func panel(outerSize: IntegerSize, bottomRow: Int, corner: MessagesCorner, appearance: Appearance) -> Panel? {
    let margin = Panel.margin(in: outerSize)
    let maxColumnsCount = outerSize.columnsCount - margin * 8
    let maxRowsCount = max(1, min(outerSize.rowsCount / 2, bottomRow - margin * 3))

    var rows = [[Cell]]()
    for message in shown.reversed() {
      let messageRows = message.rows(
        columnsCount: maxColumnsCount,
        maxRowsCount: maxRowsCount,
        appearance: appearance,
      )
      guard rows.count + messageRows.count <= maxRowsCount else {
        break
      }
      rows = messageRows + rows
    }
    guard let widest = rows.lazy.map(\.count).max(), widest > 0 else {
      return nil
    }

    let size = IntegerSize(columnsCount: widest + margin * 4, rowsCount: rows.count + margin * 2)
    let column =
      switch corner {
      case .left:
        margin * 2
      case .right:
        max(0, outerSize.columnsCount - size.columnsCount - margin * 2)
      }
    return .init(
      rectangle: .init(
        origin: .init(
          column: column,
          row: max(0, bottomRow - size.rowsCount - margin),
        ),
        size: size,
      ),
      rows: Panel.padded(
        rows,
        columnsCount: size.columnsCount,
        margin: margin,
        highlightID: appearance.panelHighlightID(for: Highlight.defaultID),
      ),
    )
  }

  private mutating func removeAll(where shouldRemove: (Message) -> Bool) -> Bool {
    let count = shown.count
    shown.removeAll(where: shouldRemove)
    return shown.count < count
  }
}
