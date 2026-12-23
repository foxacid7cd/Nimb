// SPDX-License-Identifier: MIT

import NimbCore
import NimbNeovim

/// Text in one highlight, as Neovim sends the command line and messages.
struct TextChunk: Equatable, Sendable {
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
      throw Failure("invalid text chunk", raw)
    }
    self.highlightID = highlightID
    self.text = text
  }
}

extension [TextChunk] {
  /// Drops newlines at either end, which some messages have for a terminal.
  func trimmingNewlines() -> Self {
    var chunks = self
    while let first = chunks.first {
      chunks[0].text = String(first.text.drop(while: \.isNewline))
      guard chunks[0].text.isEmpty else {
        break
      }
      chunks.removeFirst()
    }
    while let last = chunks.last {
      chunks[chunks.count - 1].text = String(last.text.reversed().drop(while: \.isNewline).reversed())
      guard chunks[chunks.count - 1].text.isEmpty else {
        break
      }
      chunks.removeLast()
    }
    return chunks
  }
}

/// What a grid of Nimb's own shows over Neovim's.
struct Panel {
  var rectangle: IntegerRectangle
  var rows: [[Cell]]
  var cursor: IntegerPoint? = nil
  /// Rows of text there was no room for.
  var hiddenRowsCount = 0

  /// Blank rows above and below the text, and half the blank columns beside it.
  static func margin(in outerSize: IntegerSize) -> Int {
    outerSize.columnsCount >= 20 && outerSize.rowsCount >= 10 ? 1 : 0
  }

  static func padded(_ rows: [[Cell]], columnsCount: Int, margin: Int, highlightID: Highlight.ID) -> [[Cell]] {
    let blank = Cell(character: " ", isDoubleWidth: false, highlightID: highlightID)
    let blankRows = [[Cell]](repeating: .init(repeating: blank, count: columnsCount), count: margin)
    let side = [Cell](repeating: blank, count: margin * 2)
    let rows = rows.map { row in
      side + row + [Cell](repeating: blank, count: columnsCount - side.count - row.count)
    }
    return blankRows + rows + blankRows
  }
}

/// Wraps text into rows of cells, noting the cell the cursor is on.
struct PanelText {
  let columnsCount: Int
  private(set) var rows: [[Cell]] = [[]]
  private(set) var cursor: IntegerPoint? = nil
  /// The rows that start a line of the text, which may wrap into more.
  private(set) var lineRows = [Int]()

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
    if !lineRows.isEmpty {
      rows.append([])
    }
    lineRows.append(rows.count - 1)
  }

  /// Adds text with lines of its own, until they take more than `maxRowsCount`.
  mutating func appendLines(_ chunks: [TextChunk], appearance: Appearance, maxRowsCount: Int = .max) {
    startLine()
    var isReturning = false
    for chunk in chunks {
      let highlightID = appearance.panelHighlightID(for: chunk.highlightID)
      for character in chunk.text {
        guard rows.count <= maxRowsCount else {
          return
        }
        if isReturning, !character.isNewline {
          rows.removeSubrange((lineRows.last! + 1)...)
          rows[lineRows.last!] = []
        }
        isReturning = character == "\r"
        switch character {
        case "\r":
          break

        case "\n",
             "\r\n":
          startLine()

        case "\t":
          let count = 8 - rows[rows.count - 1].count % 8
          append(String(repeating: " ", count: count), highlightID: highlightID)

        default:
          append(character, highlightID: highlightID)
        }
      }
    }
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
      let chunkHighlightID = appearance.panelHighlightID(for: chunk.highlightID)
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
