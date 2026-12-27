// SPDX-License-Identifier: MIT

import CoreGraphics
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

  var levels = [Int: Level]()
  /// Lines already entered of a command that takes several, such as `:if`.
  var blockLines = [[TextChunk]]()
  /// What a prompt such as `:confirm`'s is about. Kept once that closes, since
  /// Neovim asks again after a wrong key without repeating the question.
  private(set) var question = [TextChunk]()
  /// Rows of the question that no longer fit the screen, and those that do.
  var hiddenRowsCount = 0
  var shownRowsCount = 0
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

  func text(metrics: PanelMetrics, appearance: Appearance) -> PanelRows {
    let highlightID = appearance.panelHighlightID(for: Highlight.defaultID)
    let showsQuestion = isPrompt && !question.isEmpty

    var text = PanelText(columnsCount: metrics.commandLineColumnsCount)
    if showsQuestion {
      text.appendLines(question, appearance: appearance)
    }
    for line in blockLines {
      text.startLine()
      text.append(":", highlightID: appearance.panelHighlightID(for: .special))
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
    let maxShownCount = showsQuestion
      ? metrics.rowsCount(in: metrics.height - PanelMetrics.commandLineInsets)
      : max(1, metrics.gridSize.rowsCount / 2)
    return shownRows(of: text, maxShownCount: maxShownCount, isScrollable: showsQuestion, appearance: appearance)
  }

  /// A question with its answers as buttons, for a prompt that lists them.
  func question(metrics: PanelMetrics, appearance: Appearance) -> (content: CommandLinePanel.Question, rows: PanelRows)? {
    guard
      isPrompt, !question.isEmpty, blockLines.isEmpty, levels.count == 1,
      let level = levels.values.first, level.chunks.allSatisfy(\.text.isEmpty),
      let options = CommandLinePanel.Question.Option.options(inPrompt: level.prompt)
    else {
      return nil
    }
    var text = PanelText(columnsCount: metrics.questionColumnsCount)
    text.appendLines(question, appearance: appearance)
    let isSingleLine = text.lineRows.count == 1
    // As if the options were stacked, which only the app can tell.
    let optionsHeight = CGFloat(options.count) * (PanelMetrics.optionHeight + PanelMetrics.spacing)
    let rows = shownRows(
      of: text,
      maxShownCount: metrics.rowsCount(in: metrics.height - PanelMetrics.questionInsets - optionsHeight),
      isScrollable: true,
      appearance: appearance,
    )
    let content = CommandLinePanel.Question(
      rows: rows.rows.map(PanelRun.runs(of:)),
      title: isSingleLine && rows.hiddenRowsCount == 0 ? question.map(\.text).joined() : nil,
      options: options,
    )
    return (content, rows)
  }

  func shownCompletions(belowRowsCount rowsCount: Int, metrics: PanelMetrics) -> CommandLinePanel.Completions? {
    let count = min(completions.count, metrics.completionsCount(belowRowsCount: rowsCount))
    guard count > 0 else {
      return nil
    }
    let firstIndex = max(0, min(selectedCompletion - count / 2, completions.count - count))
    return .init(
      items: Array(completions[firstIndex ..< firstIndex + count]),
      firstIndex: firstIndex,
      selectedIndex: completions.indices.contains(selectedCompletion) ? selectedCompletion : nil,
      count: completions.count,
    )
  }

  private func shownRows(of text: PanelText, maxShownCount: Int, isScrollable: Bool, appearance: Appearance) -> PanelRows {
    let shownCount = max(1, min(text.rows.count, maxShownCount))
    let lastRow = text.cursor?.row ?? text.rows.count - 1
    let hiddenRowsCount = max(0, min(lastRow - shownCount + 1, text.rows.count - shownCount))
    let firstRow = max(0, hiddenRowsCount - (isScrollable ? questionScroll : 0))

    var rows = Array(text.rows[firstRow ..< firstRow + shownCount])
    if isScrollable, firstRow > 0, shownCount > 1 {
      var more = PanelText(columnsCount: text.columnsCount)
      more.append("[+\(firstRow + 1)] Page Up", highlightID: appearance.panelHighlightID(for: .moreMsg))
      rows[0] = more.rows[0]
    }
    return .init(
      rows: rows,
      cursor: text.cursor.flatMap { cursor in
        (firstRow ..< firstRow + shownCount).contains(cursor.row)
          ? .init(column: cursor.column, row: cursor.row - firstRow)
          : nil
      },
      hiddenRowsCount: hiddenRowsCount,
    )
  }

  private mutating func clearQuestion() {
    question = []
    questionPrompt = nil
    questionScroll = 0
  }
}

public extension State {
  /// nil without a grid to show panels over.
  var panelMetrics: PanelMetrics? {
    outerGrid.map { .init(gridSize: $0.size, cellSize: font.cellSize) }
  }

  /// Where plugins should take the command line to be, as `vim.g.ui_cmdline_pos`
  /// has it: the panel's last row, counted from 1, and the column of its `:`.
  var commandLinePosition: IntegerPoint? {
    guard let metrics = panelMetrics else {
      return nil
    }
    let rowsCount = commandLine.text(metrics: metrics, appearance: appearance).rows.count
    let height = metrics.commandLineHeight(rowsCount: rowsCount)
    let textX = (metrics.width - metrics.commandLineWidth) / 2 + PanelMetrics.padding
    return .init(
      column: Int((textX / metrics.cellSize.width).rounded()),
      row: Int(((metrics.commandLineTop(height: height) + height) / metrics.cellSize.height).rounded(.up)),
    )
  }
}
