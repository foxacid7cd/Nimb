// SPDX-License-Identifier: MIT

import CoreGraphics
import NimbCore

/// Text in one highlight, whose colours `Appearance.overPanel` has.
public struct PanelRun: Equatable, Sendable {
  public var text: String
  public var highlightID: Highlight.ID

  static func runs(of cells: [Cell]) -> [Self] {
    var runs = [Self]()
    for cell in cells {
      guard let character = cell.character else {
        continue
      }
      if runs.last?.highlightID == cell.highlightID {
        runs[runs.count - 1].text.append(character)
      } else {
        runs.append(.init(text: String(character), highlightID: cell.highlightID))
      }
    }
    return runs
  }
}

/// What shows with the command line, whose own text is in `Grid.CommandLineID`.
public struct CommandLinePanel: Equatable, Sendable {
  public struct Completions: Equatable, Sendable {
    /// Those there is room for.
    public var items: [String]
    public var firstIndex: Int
    /// Of all of them.
    public var selectedIndex: Int? = nil
    public var count: Int
  }

  /// A question with an answer for each button, in place of the text.
  public struct Question: Equatable, Sendable {
    public struct Option: Equatable, Sendable {
      public var label: String
      /// Answers with this option.
      public var key: String
      /// Taken by Return.
      public var isDefault: Bool

      public init(label: String, key: String, isDefault: Bool) {
        self.label = label
        self.key = key
        self.isDefault = isDefault
      }
    }

    public var rows: [[PanelRun]]
    /// The whole question, when it is a single line.
    public var title: String? = nil
    public var options: [Option]
  }

  public var completions: Completions? = nil
  public var question: Question? = nil

  public init(completions: Completions? = nil, question: Question? = nil) {
    self.completions = completions
    self.question = question
  }
}

/// A message, or the output of a command, on a card of its own.
public struct MessageCard: Equatable, Sendable, Identifiable {
  public enum Kind: Sendable {
    case info
    case warning
    case error
    case output
  }

  public var id: Int
  public var kind: Kind
  public var rows: [[PanelRun]]
  public var repeatsCount: Int
  /// Lines there is no room for, before the rows if they show the end.
  public var hiddenLinesCount: Int
  public var showsEnd: Bool
}

/// The cards from top to bottom, in a corner over the windows that end at `bottomRow`.
public struct MessageCards: Equatable, Sendable {
  public var cards: [MessageCard]
  public var bottomRow: Int
  public var corner: MessagesCorner
}

/// Sizes of panels in points, over a grid of text.
public struct PanelMetrics: Equatable, Sendable {
  /// Beside the text.
  public static let padding: CGFloat = 16
  /// Above and below the command line together.
  public static let commandLineInsets: CGFloat = 27
  public static let completionHeight: CGFloat = 26
  /// The line above completions and the space around them.
  public static let completionsInsets: CGFloat = 13
  public static let questionInsets: CGFloat = 66
  public static let optionHeight: CGFloat = 30
  public static let spacing: CGFloat = 8
  /// Above and below a card's text together.
  public static let cardInsets: CGFloat = 23
  public static let cardHeaderHeight: CGFloat = 37
  /// The icon and the space around it.
  public static let cardIconWidth: CGFloat = 38
  public static let cardRepeatsWidth: CGFloat = 46
  public static let minimumCardWidth: CGFloat = 360

  private static let maxCompletionsCount = 10
  private static let counterWidth: CGFloat = 72

  public let gridSize: IntegerSize
  public let cellSize: CGSize

  public var width: CGFloat {
    CGFloat(gridSize.columnsCount) * cellSize.width
  }

  public var height: CGFloat {
    CGFloat(gridSize.rowsCount) * cellSize.height
  }

  public var commandLineWidth: CGFloat {
    min(width, max(620, 64 * cellSize.width + 2 * Self.padding + Self.counterWidth))
  }

  var commandLineColumnsCount: Int {
    columnsCount(in: commandLineWidth - 2 * Self.padding - Self.counterWidth)
  }

  var questionColumnsCount: Int {
    columnsCount(in: commandLineWidth - 2 * Self.padding)
  }

  var messageColumnsCount: Int {
    columnsCount(in: commandLineWidth - Self.cardIconWidth - Self.cardRepeatsWidth)
  }

  var outputColumnsCount: Int {
    columnsCount(in: width - 4 * Self.padding)
  }

  public init(gridSize: IntegerSize, cellSize: CGSize) {
    self.gridSize = gridSize
    self.cellSize = cellSize
  }

  public func commandLineHeight(rowsCount: Int) -> CGFloat {
    CGFloat(rowsCount) * cellSize.height + Self.commandLineInsets
  }

  /// From the top of the grid, for a panel of that height.
  public func commandLineTop(height: CGFloat) -> CGFloat {
    max(0, min(CGFloat(gridSize.rowsCount / 5) * cellSize.height, self.height - height))
  }

  public func height(of card: MessageCard) -> CGFloat {
    CGFloat(card.rows.count) * cellSize.height + Self.cardInsets
      + (card.hiddenLinesCount > 0 ? Self.cardHeaderHeight : 0)
  }

  func completionsCount(belowRowsCount rowsCount: Int) -> Int {
    let commandLineHeight = commandLineHeight(rowsCount: rowsCount)
    let left = height - commandLineTop(height: commandLineHeight) - commandLineHeight - Self.completionsInsets
    return max(0, min(Self.maxCompletionsCount, Int(left / Self.completionHeight)))
  }

  func rowsCount(in height: CGFloat) -> Int {
    max(1, Int(height / cellSize.height))
  }

  private func columnsCount(in width: CGFloat) -> Int {
    max(2, Int(width / cellSize.width))
  }
}

public extension Appearance {
  var panelBackgroundColor: Color {
    backgroundColor(for: .normalFloat).with(alpha: 1)
  }

  /// For text on a panel, which draws the background of NormalFloat itself.
  var overPanel: Self {
    var appearance = self
    appearance.defaultBackgroundColor = panelBackgroundColor.with(alpha: 0)
    if let id = observedHighlights[.normalFloat], var highlight = highlights[id] {
      highlight.backgroundColor = nil
      highlight.blend = 100
      appearance.highlights[id] = highlight
    }
    return appearance
  }
}

extension CommandLinePanel.Question.Option {
  /// The answers in a prompt of `confirm()`, such as "[Y]es, (N)o, (C)ancel: ".
  /// nil for a prompt of another form.
  static func options(inPrompt prompt: String) -> [Self]? {
    let prompt = prompt.trimmingCharacters(in: .whitespacesAndNewlines)
    guard prompt.hasSuffix(":") else {
      return nil
    }
    let options = prompt.dropLast().components(separatedBy: ", ").map(Self.init(prompt:))
    return options.contains(nil) ? nil : options.compactMap(\.self)
  }

  private init?(prompt: String) {
    let characters = Array(prompt)
    let bracket = characters.indices.dropLast(2).first { index in
      ["[]", "()"].contains(String([characters[index], characters[index + 2]]))
    }
    guard let bracket else {
      return nil
    }
    label = String(characters[..<bracket] + [characters[bracket + 1]] + characters[(bracket + 3)...])
    key = characters[bracket + 1].lowercased()
    isDefault = characters[bracket] == "["
  }
}
