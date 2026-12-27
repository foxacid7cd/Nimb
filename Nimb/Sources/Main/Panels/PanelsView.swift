// SPDX-License-Identifier: MIT

import AppKit
import NimbNeovim
import NimbState

/// The command line and messages, over the outer grid and as large as it.
final class PanelsView: NSView, Rendering {
  override var isFlipped: Bool {
    true
  }

  var renderContext: RenderContext! = nil
  var onDismissMessages: (() -> Void)? = nil

  let commandLineView: CommandLinePanelView

  private let store: Store
  private var cardViews = [MessageCard.ID: MessageCardView]()

  init(store: Store) {
    self.store = store
    commandLineView = .init(store: store)
    super.init(frame: .zero)
    addSubview(commandLineView)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    let view = super.hitTest(point)
    return view === self ? nil : view
  }

  func render() {
    renderChildren(commandLineView)
    if
      updates.isMessageCardsUpdated || updates.updatedLayoutGridIDs.contains(Grid.OuterID)
      || updates.isFontUpdated || updates.isAppearanceUpdated || updates.isHighlightsUpdated
    {
      renderCards()
    }
  }

  private func renderCards() {
    let cards = state.messageCards?.cards ?? []
    let ids = Set(cards.map(\.id))
    for (id, view) in cardViews where !ids.contains(id) {
      view.removeFromSuperview()
      cardViews[id] = nil
    }
    guard let messageCards = state.messageCards, let metrics = state.panelMetrics else {
      return
    }

    let scale = window?.backingScaleFactor ?? 1
    var maxY = CGFloat(messageCards.bottomRow) * metrics.cellSize.height - 2 * PanelMetrics.spacing
    for card in cards.reversed() {
      let isNew = cardViews[card.id] == nil
      let view = cardViews[card.id] ?? makeCardView(id: card.id)
      let size = view.show(card, metrics: metrics, state: state)
      let minX = messageCards.corner == .left ? PanelMetrics.padding : metrics.width - PanelMetrics.padding - size.width
      view.frame = .init(
        x: (minX * scale).rounded() / scale,
        y: ((maxY - size.height) * scale).rounded() / scale,
        width: size.width,
        height: size.height,
      )
      if isNew {
        view.fadeIn()
      }
      maxY -= size.height + PanelMetrics.spacing
    }
  }

  private func makeCardView(id: MessageCard.ID) -> MessageCardView {
    let view = MessageCardView()
    view.onDismiss = { [weak self] in
      self?.onDismissMessages?()
    }
    view.onShowAll = { [weak self] in
      self?.store.api.fastCall(APIFunctions.NvimCommand(cmd: "normal! g<"))
      self?.onDismissMessages?()
    }
    addSubview(view, positioned: .below, relativeTo: commandLineView)
    cardViews[id] = view
    return view
  }
}
