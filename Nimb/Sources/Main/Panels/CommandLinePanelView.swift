// SPDX-License-Identifier: MIT

import AppKit
import NimbCore
import NimbState

/// The command line with its completions, or a question with its answers.
final class CommandLinePanelView: PanelMaterialView, Rendering {
  private static let questionPadding: CGFloat = 18
  private static let minimumButtonWidth: CGFloat = 112
  private static let askingAgainTimeout = Duration.milliseconds(50)

  var renderContext: RenderContext! = nil

  /// Draws `Grid.CommandLineID`, with the cursor.
  let gridsView: GridsView

  private let store: Store
  private let counterLabel = NSTextField.panelLabel(size: 11)
  private let separatorView = NSBox()
  private let completionsView = CompletionsView()
  private let titleLabel = NSTextField.panelLabel(size: 14, weight: .semibold, color: .labelColor)
  private let questionView = PanelTextView()
  private var buttons = [PanelButton]()
  private var options = [CommandLinePanel.Question.Option]()
  private var hideTask: Task<Void, Never>? = nil

  init(store: Store) {
    self.store = store
    gridsView = .init(store: store, rootGridID: Grid.CommandLineID)
    super.init()
    separatorView.boxType = .separator
    titleLabel.maximumNumberOfLines = 0
    titleLabel.lineBreakMode = .byWordWrapping
    for view in [gridsView, counterLabel, separatorView, completionsView, titleLabel, questionView] {
      contentView.addSubview(view)
    }
    isHidden = true
  }

  func render() {
    let isUpdated = updates.isCommandLinePanelUpdated || updates.updatedLayoutGridIDs.contains(Grid.CommandLineID)
      || updates.updatedLayoutGridIDs.contains(Grid.OuterID)
      || updates.isFontUpdated || updates.isAppearanceUpdated || updates.isHighlightsUpdated
    if isUpdated {
      renderPanel()
    }
    renderChildren(gridsView)
  }

  private func renderPanel() {
    guard let panel = state.commandLinePanel, let metrics = state.panelMetrics else {
      hide()
      return
    }
    hideTask?.cancel()
    hideTask = nil
    follow(state.appearance)

    let question = panel.question
    gridsView.isHidden = question != nil
    titleLabel.isHidden = question?.title == nil
    questionView.isHidden = question == nil || question?.title != nil
    let completions = panel.completions
    for view in [counterLabel, separatorView, completionsView] {
      view.isHidden = completions == nil
    }
    show(question?.options ?? [])

    let size: CGSize
    let top: CGFloat
    if let question {
      size = layout(question, metrics: metrics)
      top = metrics.commandLineTop(height: size.height)
    } else {
      let rowsCount = state.grids[Grid.CommandLineID]?.rowsCount ?? 1
      size = layout(completions, rowsCount: rowsCount, metrics: metrics)
      top = metrics.commandLineTop(height: metrics.commandLineHeight(rowsCount: rowsCount))
    }
    let scale = window?.backingScaleFactor ?? 1
    let minX = ((metrics.width - size.width) / 2 * scale).rounded() / scale
    let minY = (top * scale).rounded() / scale
    frame = .init(origin: .init(x: minX, y: minY), size: size)

    if isHidden {
      isHidden = false
      fadeIn()
    }
  }

  /// A question stays for a moment: after a key that is no answer, or the wheel,
  /// Neovim closes it and asks again at once.
  private func hide() {
    guard !isHidden, !options.isEmpty else {
      isHidden = true
      return
    }
    guard hideTask == nil else {
      return
    }
    hideTask = Task { [weak self] in
      guard await (try? Task.sleep(for: Self.askingAgainTimeout)) != nil, !Task.isCancelled, let self else {
        return
      }
      hideTask = nil
      isHidden = true
    }
  }

  private func layout(_ completions: CommandLinePanel.Completions?, rowsCount: Int, metrics: PanelMetrics) -> CGSize {
    let width = metrics.commandLineWidth
    let height = metrics.commandLineHeight(rowsCount: rowsCount)
    gridsView.frame = .init(origin: .init(x: PanelMetrics.padding, y: 14), size: gridsView.intrinsicSize(in: state))
    guard let completions else {
      return .init(width: width, height: height)
    }

    counterLabel.stringValue = completions.selectedIndex.map { "\($0 + 1) of \(completions.count)" } ?? "\(completions.count)"
    let counterSize = counterLabel.fittingSize
    counterLabel.frame = .init(
      x: width - PanelMetrics.padding - counterSize.width,
      y: 14 + (metrics.cellSize.height - counterSize.height) / 2,
      width: counterSize.width,
      height: counterSize.height,
    )
    separatorView.frame = .init(x: 0, y: height, width: width, height: 1)
    let listHeight = CGFloat(completions.items.count) * PanelMetrics.completionHeight
    completionsView.frame = .init(x: 6, y: height + 7, width: width - 12, height: listHeight)
    completionsView.show(completions, state: state)
    return .init(width: width, height: height + listHeight + PanelMetrics.completionsInsets)
  }

  private func layout(_ question: CommandLinePanel.Question, metrics: PanelMetrics) -> CGSize {
    let padding = Self.questionPadding
    let maxWidth = metrics.commandLineWidth - 2 * padding
    let textView: NSView
    var textSize: CGSize
    if let title = question.title {
      titleLabel.stringValue = title
      textView = titleLabel
      textSize = titleLabel.sizeThatFits(.init(width: maxWidth, height: .greatestFiniteMagnitude))
    } else {
      questionView.show(question.rows, state: state)
      textView = questionView
      textSize = questionView.fittingTextSize
    }
    textSize.width = min(textSize.width.rounded(.up), maxWidth)

    let spacing = PanelMetrics.spacing
    let buttonWidths = buttons.map { max(Self.minimumButtonWidth, $0.fittingWidth) }
    let rowWidth = buttonWidths.reduce(-spacing) { $0 + $1 + spacing }
    let isStacked = rowWidth > maxWidth
    let buttonsWidth = isStacked ? min(maxWidth, buttonWidths.max() ?? 0) : rowWidth
    let width = max(textSize.width, buttonsWidth, min(maxWidth, 352))

    // A label draws its text 2 points in.
    textView.frame = .init(origin: .init(x: textView === titleLabel ? padding - 2 : padding, y: 17), size: textSize)
    var x = padding
    var y = 17 + textSize.height + 16
    for (button, buttonWidth) in zip(buttons, buttonWidths) {
      button.frame = .init(x: x, y: y, width: isStacked ? width : buttonWidth, height: PanelMetrics.optionHeight)
      if isStacked {
        y += PanelMetrics.optionHeight + spacing
      } else {
        x += buttonWidth + spacing
      }
    }
    return .init(width: width + 2 * padding, height: (buttons.last?.frame.maxY ?? y) + padding)
  }

  private func show(_ options: [CommandLinePanel.Question.Option]) {
    guard options != self.options else {
      return
    }
    self.options = options
    for button in buttons {
      button.removeFromSuperview()
    }
    buttons = options.map { option in
      let button = PanelButton(label: option.label, key: option.key.uppercased(), isProminent: option.isDefault)
      button.onClick = { [store] in
        store.api.input(text: option.key)
      }
      contentView.addSubview(button)
      return button
    }
  }
}

private extension GridsView {
  /// Known before the view first renders.
  func intrinsicSize(in state: State) -> CGSize {
    state.grids[rootGridID].map { $0.size * state.font.cellSize } ?? .zero
  }
}
