// SPDX-License-Identifier: MIT

import NimbCore
import NimbNeovim

/// The command line and its completions as ext_cmdline and ext_wildmenu report
/// them, laid out for the grids Nimb shows them in.
public struct CommandLine: Sendable {
  struct Chunk: Sendable {
    var highlightID: Highlight.ID
    var text: String

    init(highlightID: Highlight.ID, text: String) {
      self.highlightID = highlightID
      self.text = text
    }

    init(raw: Value) throws {
      guard
        case let .array(chunk) = raw,
        chunk.count >= 2,
        case let .integer(highlightID) = chunk[0],
        case let .string(text) = chunk[1]
      else {
        throw Failure("invalid cmdline chunk", raw)
      }
      self.highlightID = highlightID
      self.text = text
    }
  }

  /// One command line. Another nests in it while `<C-r>=` asks for an expression.
  struct Level: Sendable {
    var chunks: [Chunk]
    /// In bytes, as Neovim counts it.
    var cursorOffset: Int
    var firstCharacter: String
    var prompt: String
    var indent: Int
    /// What `<C-v>` and the like show at the cursor while they wait for a key.
    var pendingCharacter: (text: String, shiftsText: Bool)? = nil

    init(_ event: UIEvent.CmdlineShow) throws {
      chunks = try event.content.map(Chunk.init(raw:))
      cursorOffset = event.pos
      firstCharacter = event.firstc
      prompt = event.prompt
      indent = event.indent
    }
  }

  struct Panel {
    var rectangle: IntegerRectangle
    var rows: [[Cell]]
    var cursor: IntegerPoint? = nil
    var showsMessages = false
  }

  private static let maxCompletionRowsCount = 10

  var levels = [Int: Level]()
  /// Lines already entered of a command that takes several, such as `:if`.
  var blockLines = [[Chunk]]()
  /// The question a prompt such as `:confirm`'s is about, which Neovim prints
  /// as a message.
  var messageLines = [[Chunk]]()
  var completions = [String]()
  var selectedCompletion = -1

  var isPrompt: Bool {
    levels.max { $0.key < $1.key }.map { $0.value.firstCharacter.isEmpty && !$0.value.prompt.isEmpty } ?? false
  }

  var isVisible: Bool {
    !levels.isEmpty || !blockLines.isEmpty
  }

  init() { }

  fileprivate static func hasMargins(in outerSize: IntegerSize) -> Bool {
    outerSize.columnsCount >= 20 && outerSize.rowsCount >= 10
  }

  func panel(outerSize: IntegerSize, appearance: Appearance) -> Panel {
    let margin = Self.hasMargins(in: outerSize) ? 1 : 0
    let columnsCount = min(outerSize.columnsCount, max(60, min(100, outerSize.columnsCount / 2)))
    let origin = IntegerPoint(
      column: (outerSize.columnsCount - columnsCount) / 2,
      row: outerSize.rowsCount / 5,
    )
    let highlightID = appearance.observedHighlights[.normalFloat] ?? Highlight.defaultID

    func makeText(withMessages: Bool) -> CommandLineText {
      var text = CommandLineText(columnsCount: columnsCount - margin * 4)
      func append(_ line: [Chunk]) {
        for chunk in line {
          text.append(chunk.text, highlightID: chunk.highlightID(over: highlightID, appearance: appearance))
        }
      }
      for line in withMessages ? messageLines : [] {
        text.startLine()
        append(line)
      }
      for line in blockLines {
        text.startLine()
        text.append(":", highlightID: highlightID)
        append(line)
      }
      for (_, level) in levels.sorted(by: { $0.key < $1.key }) {
        text.startLine()
        text.append(level, highlightID: highlightID, appearance: appearance)
      }
      return text
    }

    let maxShownCount = min(outerSize.rowsCount / 2, outerSize.rowsCount - origin.row - margin * 2)
    var showsMessages = !messageLines.isEmpty
    var text = makeText(withMessages: showsMessages)
    if showsMessages, text.rows.count > maxShownCount {
      showsMessages = false
      text = makeText(withMessages: false)
    }

    // Past half the screen, only the rows around the cursor show.
    let shownCount = max(1, min(text.rows.count, maxShownCount))
    let lastRow = text.cursor?.row ?? text.rows.count - 1
    let firstRow = max(0, min(lastRow - shownCount + 1, text.rows.count - shownCount))

    let blank = Cell(character: " ", isDoubleWidth: false, highlightID: highlightID)
    let blankRows = [[Cell]](repeating: .init(repeating: blank, count: columnsCount), count: margin)
    let side = [Cell](repeating: blank, count: margin * 2)
    let rows = text.rows[firstRow ..< firstRow + shownCount].map { row in
      side + row + [Cell](repeating: blank, count: columnsCount - side.count - row.count)
    }
    return .init(
      rectangle: .init(
        origin: origin,
        size: .init(columnsCount: columnsCount, rowsCount: shownCount + margin * 2),
      ),
      rows: blankRows + rows + blankRows,
      cursor: text.cursor.map { cursor in
        .init(column: cursor.column + side.count, row: cursor.row - firstRow + margin)
      },
      showsMessages: showsMessages,
    )
  }

  func completionsPanel(below panel: Panel, outerSize: IntegerSize, appearance: Appearance) -> Panel? {
    let origin = IntegerPoint(
      column: panel.rectangle.minColumn + (Self.hasMargins(in: outerSize) ? 2 : 0),
      row: panel.rectangle.maxRow,
    )
    let rowsCount = min(completions.count, Self.maxCompletionRowsCount, outerSize.rowsCount - origin.row)
    guard rowsCount > 0 else {
      return nil
    }
    let firstIndex = max(0, min(selectedCompletion - rowsCount / 2, completions.count - rowsCount))
    let maxColumnsCount = panel.rectangle.maxColumn - origin.column

    var rows = (firstIndex ..< firstIndex + rowsCount).map { index in
      let name: Appearance.ObservedHighlightName = index == selectedCompletion ? .pmenuSel : .pmenu
      var text = CommandLineText(columnsCount: maxColumnsCount)
      text.append(" " + completions[index] + " ", highlightID: appearance.observedHighlights[name] ?? Highlight.defaultID)
      return text.rows[0]
    }
    let columnsCount = rows.lazy.map(\.count).max() ?? 0
    for index in rows.indices {
      var blank = rows[index][0]
      blank.isDoubleWidth = false
      rows[index] += [Cell](repeating: blank, count: columnsCount - rows[index].count)
    }
    return .init(
      rectangle: .init(origin: origin, size: .init(columnsCount: columnsCount, rowsCount: rowsCount)),
      rows: rows,
    )
  }
}

private extension CommandLine.Chunk {
  /// A highlight that sets no background would show the editor's in the panel.
  func highlightID(over panelID: Highlight.ID, appearance: Appearance) -> Highlight.ID {
    guard highlightID != Highlight.defaultID else {
      return panelID
    }
    let isSeamless = appearance.highlights[highlightID]?.backgroundColor != nil
      || appearance.backgroundColor(for: panelID) == appearance.defaultBackgroundColor
    return isSeamless ? highlightID : panelID
  }
}

public extension State {
  /// Where plugins should take the command line to be, as `vim.g.ui_cmdline_pos`
  /// has it: the panel's last row, counted from 1, and the column of its `:`.
  var commandLinePosition: IntegerPoint? {
    guard let outerGrid else {
      return nil
    }
    let panel = commandLine.panel(outerSize: outerGrid.size, appearance: appearance)
    return .init(
      column: panel.rectangle.minColumn + (CommandLine.hasMargins(in: outerGrid.size) ? 2 : 0),
      row: panel.rectangle.maxRow,
    )
  }
}

/// Wraps text into rows of cells, noting the cell the cursor is on.
private struct CommandLineText {
  let columnsCount: Int
  private(set) var rows: [[Cell]] = [[]]
  private(set) var cursor: IntegerPoint? = nil

  private var hasLines = false

  init(columnsCount: Int) {
    self.columnsCount = max(2, columnsCount)
  }

  private static func isWide(_ character: Character) -> Bool {
    let scalars = character.unicodeScalars
    guard let first = scalars.first, first.value >= 0x1100 else {
      return false
    }
    if first.properties.isEmojiPresentation || scalars.contains("\u{FE0F}") {
      return true
    }
    switch first.value {
    case 0x1100 ... 0x115F,
         0x2E80 ... 0x303E,
         0x3041 ... 0xA4CF,
         0xA960 ... 0xA97F,
         0xAC00 ... 0xD7A3,
         0xF900 ... 0xFAFF,
         0xFE30 ... 0xFE6F,
         0xFF00 ... 0xFF60,
         0xFFE0 ... 0xFFE6,
         0x20000 ... 0x3FFFD:
      return true
    default:
      return false
    }
  }

  private static func cells(for character: Character, highlightID: Highlight.ID) -> [Cell] {
    func narrow(_ text: String) -> [Cell] {
      text.map { .init(character: $0, isDoubleWidth: false, highlightID: highlightID) }
    }
    if character.unicodeScalars.allSatisfy({ $0.properties.generalCategory == .control }) {
      return character.unicodeScalars.flatMap { scalar -> [Cell] in
        switch scalar.value {
        case 0x0A:
          // How Neovim holds a NUL.
          narrow("^@")
        case ..<0x80:
          narrow("^" + String(Unicode.Scalar(UInt8(scalar.value) ^ 0x40)))
        default:
          narrow("<" + String(scalar.value, radix: 16) + ">")
        }
      }
    }
    guard isWide(character) else {
      return [.init(character: character, isDoubleWidth: false, highlightID: highlightID)]
    }
    return [
      .init(character: character, isDoubleWidth: true, highlightID: highlightID),
      .init(character: nil, isDoubleWidth: false, highlightID: highlightID),
    ]
  }

  mutating func startLine() {
    if hasLines {
      rows.append([])
    }
    hasLines = true
  }

  mutating func append(_ text: String, highlightID: Highlight.ID) {
    for character in text {
      append(character, highlightID: highlightID)
    }
  }

  mutating func append(_ level: CommandLine.Level, highlightID: Highlight.ID, appearance: Appearance) {
    append(level.firstCharacter, highlightID: highlightID)
    for character in level.prompt {
      if character.isNewline {
        rows.append([])
      } else {
        append(character, highlightID: highlightID)
      }
    }
    append(String(repeating: " ", count: level.indent), highlightID: highlightID)

    var offset = 0
    var isPastCursor = false
    for chunk in level.chunks {
      let chunkHighlightID = chunk.highlightID(over: highlightID, appearance: appearance)
      for character in chunk.text {
        offset += character.utf8.count
        guard !isPastCursor, offset > level.cursorOffset else {
          append(character, highlightID: chunkHighlightID)
          continue
        }
        isPastCursor = true
        if let pending = level.pendingCharacter {
          appendAtCursor(pending.text, highlightID: highlightID)
          if pending.shiftsText {
            append(character, highlightID: chunkHighlightID)
          }
        } else {
          append(character, highlightID: chunkHighlightID, isAtCursor: true)
        }
      }
    }
    if !isPastCursor {
      appendAtCursor(level.pendingCharacter?.text ?? " ", highlightID: highlightID)
    }
  }

  private mutating func appendAtCursor(_ text: String, highlightID: Highlight.ID) {
    for (index, character) in text.enumerated() {
      append(character, highlightID: highlightID, isAtCursor: index == 0)
    }
  }

  private mutating func append(_ character: Character, highlightID: Highlight.ID, isAtCursor: Bool = false) {
    let cells = Self.cells(for: character, highlightID: highlightID)
    if rows[rows.count - 1].count + cells.count > columnsCount {
      rows.append([])
    }
    if isAtCursor {
      cursor = .init(column: rows[rows.count - 1].count, row: rows.count - 1)
    }
    rows[rows.count - 1] += cells.prefix(columnsCount)
  }
}
