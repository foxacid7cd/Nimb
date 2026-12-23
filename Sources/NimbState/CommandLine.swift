// SPDX-License-Identifier: MIT

import NimbCore
import NimbNeovim

/// The command line and its completions as ext_cmdline and ext_wildmenu report
/// them, laid out for the grids Nimb shows them in.
public struct CommandLine: Sendable {
  /// One command line. Another nests in it while `<C-r>=` asks for an expression.
  struct Level: Sendable {
    var chunks: [TextChunk]
    /// In bytes, as Neovim counts it.
    var cursorOffset: Int
    var firstCharacter: String
    var prompt: String
    var indent: Int
    /// What `<C-v>` and the like show at the cursor while they wait for a key.
    var pendingCharacter: (text: String, shiftsText: Bool)? = nil

    var isPrompt: Bool {
      firstCharacter.isEmpty && !prompt.isEmpty
    }

    init(_ event: UIEvent.CmdlineShow) throws {
      chunks = try event.content.map(TextChunk.init(raw:))
      cursorOffset = event.pos
      firstCharacter = event.firstc
      prompt = event.prompt
      indent = event.indent
    }
  }

  private static let maxCompletionRowsCount = 10

  var levels = [Int: Level]()
  /// Lines already entered of a command that takes several, such as `:if`.
  var blockLines = [[TextChunk]]()
  /// What a prompt such as `:confirm`'s is about. Kept once that closes, since
  /// Neovim asks again after a wrong key without repeating the question.
  private(set) var question = [TextChunk]()
  /// Rows of the question that no longer fit the screen.
  var hiddenRowsCount = 0
  var completions = [String]()
  var selectedCompletion = -1

  private var questionPrompt: String? = nil
  private var questionScroll = 0

  var isPrompt: Bool {
    levels.max { $0.key < $1.key }?.value.isPrompt ?? false
  }

  var isQuestionScrollable: Bool {
    isPrompt && !question.isEmpty && hiddenRowsCount > 0
  }

  var isVisible: Bool {
    !levels.isEmpty || !blockLines.isEmpty
  }

  init() { }

  mutating func show(_ event: UIEvent.CmdlineShow) throws {
    let level = try Level(event)
    if level.isPrompt, questionPrompt == nil || questionPrompt == level.prompt {
      questionPrompt = level.prompt
    } else if level.isPrompt || levels.isEmpty {
      clearQuestion()
    }
    levels[event.level] = level
  }

  /// Takes a message of the kind "confirm", which comes before its prompt.
  mutating func ask(_ event: UIEvent.MsgShow) throws {
    clearQuestion()
    question = try event.content.map(TextChunk.init(raw:)).trimmingNewlines()
  }

  /// Moves a question too long to show whole, by `rowsCount` towards its start.
  mutating func scrollQuestion(by rowsCount: Int) {
    questionScroll = max(0, min(questionScroll + rowsCount, hiddenRowsCount))
  }

  func panel(outerSize: IntegerSize, appearance: Appearance) -> Panel {
    let margin = Panel.margin(in: outerSize)
    let columnsCount = min(outerSize.columnsCount, max(60, min(100, outerSize.columnsCount / 2)))
    let highlightID = appearance.panelHighlightID(for: Highlight.defaultID)
    let showsQuestion = isPrompt && !question.isEmpty

    var text = PanelText(columnsCount: columnsCount - margin * 4)
    if showsQuestion {
      text.appendLines(question, appearance: appearance)
    }
    for line in blockLines {
      text.startLine()
      text.append(":", highlightID: highlightID)
      for chunk in line {
        text.append(chunk.text, highlightID: appearance.panelHighlightID(for: chunk.highlightID))
      }
    }
    for (_, level) in levels.sorted(by: { $0.key < $1.key }) {
      text.startLine()
      text.append(level, highlightID: highlightID, appearance: appearance)
    }

    // Past half the screen, or all of it for a question, only the rows around
    // the cursor show.
    let maxShownCount = showsQuestion ? outerSize.rowsCount - margin * 2 : outerSize.rowsCount / 2
    let shownCount = max(1, min(text.rows.count, maxShownCount))
    let lastRow = text.cursor?.row ?? text.rows.count - 1
    let hiddenRowsCount = max(0, min(lastRow - shownCount + 1, text.rows.count - shownCount))
    let firstRow = max(0, hiddenRowsCount - (showsQuestion ? questionScroll : 0))

    var rows = Array(text.rows[firstRow ..< firstRow + shownCount])
    if showsQuestion, firstRow > 0, shownCount > 1 {
      var more = PanelText(columnsCount: text.columnsCount)
      more.append("[+\(firstRow + 1)] Page Up", highlightID: appearance.panelHighlightID(for: .moreMsg))
      rows[0] = more.rows[0]
    }
    return .init(
      rectangle: .init(
        origin: .init(
          column: (outerSize.columnsCount - columnsCount) / 2,
          row: max(0, min(outerSize.rowsCount / 5, outerSize.rowsCount - margin * 2 - shownCount)),
        ),
        size: .init(columnsCount: columnsCount, rowsCount: shownCount + margin * 2),
      ),
      rows: Panel.padded(rows, columnsCount: columnsCount, margin: margin, highlightID: highlightID),
      cursor: text.cursor.flatMap { cursor in
        (firstRow ..< firstRow + shownCount).contains(cursor.row)
          ? .init(column: cursor.column + margin * 2, row: cursor.row - firstRow + margin)
          : nil
      },
      hiddenRowsCount: hiddenRowsCount,
    )
  }

  func completionsPanel(below panel: Panel, outerSize: IntegerSize, appearance: Appearance) -> Panel? {
    let origin = IntegerPoint(
      column: panel.rectangle.minColumn + Panel.margin(in: outerSize) * 2,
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
      var text = PanelText(columnsCount: maxColumnsCount)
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

  private mutating func clearQuestion() {
    question = []
    questionPrompt = nil
    questionScroll = 0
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
      column: panel.rectangle.minColumn + Panel.margin(in: outerGrid.size) * 2,
      row: panel.rectangle.maxRow,
    )
  }
}
