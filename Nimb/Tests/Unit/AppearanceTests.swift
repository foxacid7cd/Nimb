// SPDX-License-Identifier: MIT

import NimbState
import Testing

struct AppearanceTests {
  private let foreground = Color(rgb: 0xEEEEEE)
  private let background = Color(rgb: 0x111111)
  private let special = Color(rgb: 0xFF0000)

  @Test(arguments: [0, 42])
  func `default and unknown highlights take the default colours`(id: Int) {
    let appearance = appearance(Highlight(id: 0, foregroundColor: .init(rgb: 1), isBold: true))
    #expect(appearance.foregroundColor(for: id) == foreground)
    #expect(appearance.backgroundColor(for: id) == background)
    #expect(appearance.specialColor(for: id) == special)
    #expect(!appearance.isBold(for: id))
  }

  @Test func `reverse swaps the colours, defaults included`() {
    let appearance = appearance(
      Highlight(id: 1, foregroundColor: .init(rgb: 0x123456), isReverse: true),
    )
    #expect(appearance.foregroundColor(for: 1) == background)
    #expect(appearance.backgroundColor(for: 1) == Color(rgb: 0x123456))
  }

  @Test(arguments: [false, true])
  func `lines without a colour of their own take the colour of the text`(isReverse: Bool) {
    var highlight = Highlight(id: 1, foregroundColor: .init(rgb: 0x123456), backgroundColor: .init(rgb: 0x654321), isReverse: isReverse)
    #expect(appearance(highlight).specialColor(for: 1) == Color(rgb: isReverse ? 0x654321 : 0x123456))
    highlight.specialColor = .init(rgb: 0x00FF00)
    #expect(appearance(highlight).specialColor(for: 1) == Color(rgb: 0x00FF00))
  }

  @Test(arguments: [(0, 1.0), (30, 0.7), (100, 0.0), (150, 0.0), (-10, 1.0)])
  func `blend makes the background translucent`(blend: Int, alpha: Double) {
    let appearance = appearance(Highlight(id: 1, backgroundColor: .init(rgb: 0x222222), blend: blend))
    #expect(abs(appearance.backgroundColor(for: 1).alpha - alpha) < 1e-9)
  }

  @Test func `observed highlights resolve by name`() {
    var appearance = appearance(Highlight(id: 4, foregroundColor: .init(rgb: 0xABCDEF), isItalic: true))
    appearance.observedHighlights[.pmenu] = 4

    #expect(appearance.observedHighlight(.pmenu)?.id == 4)
    #expect(appearance.foregroundColor(for: .pmenu) == Color(rgb: 0xABCDEF))
    #expect(appearance.isItalic(for: .pmenu))
    #expect(appearance.foregroundColor(for: .tabLine) == foreground)
  }

  @Test func `every colour and trait resolves by name, or falls back`() {
    var appearance = appearance(
      Highlight(
        id: 4,
        backgroundColor: .init(rgb: 0x101010),
        specialColor: .init(rgb: 0x202020),
        isReverse: true,
        isBold: true,
        blend: 50,
      ),
    )
    appearance.observedHighlights[.pmenu] = 4

    #expect(appearance.backgroundColor(for: .pmenu) == Color(rgb: 0x101010).with(alpha: 0.5))
    #expect(appearance.specialColor(for: .pmenu) == Color(rgb: 0x202020))
    #expect(appearance.isBold(for: .pmenu))
    #expect(appearance.isReverse(for: 4))

    #expect(appearance.observedHighlight(.tabLine) == nil)
    #expect(appearance.backgroundColor(for: .tabLine) == background)
    #expect(appearance.specialColor(for: .tabLine) == special)
    #expect(!appearance.isBold(for: .tabLine))
    #expect(!appearance.isItalic(for: .tabLine))
    #expect(!appearance.isReverse(for: 5))
  }

  @Test func `a negative highlight takes what it leaves unset from NormalFloat`() {
    var appearance = appearance(
      Highlight(id: 1, foregroundColor: .init(rgb: 0x111111), backgroundColor: .init(rgb: 0x222222), blend: 50),
      Highlight(id: 2, foregroundColor: .init(rgb: 0x333333), isBold: true),
      Highlight(id: 3, backgroundColor: .init(rgb: 0x444444)),
    )
    #expect(appearance.backgroundColor(for: -2) == background)

    appearance.observedHighlights[.normalFloat] = 1
    #expect(appearance.foregroundColor(for: -2) == Color(rgb: 0x333333))
    #expect(appearance.backgroundColor(for: -2) == Color(rgb: 0x222222).with(alpha: 0.5))
    #expect(appearance.isBold(for: -2))
    #expect(appearance.foregroundColor(for: -3) == Color(rgb: 0x111111))
    #expect(appearance.backgroundColor(for: -3) == Color(rgb: 0x444444))
    #expect(appearance.backgroundColor(for: -9) == appearance.backgroundColor(for: 1))
  }

  @Test(arguments: [false, true])
  func `dim text is halfway to what is behind it, and so is its underline`(isReverse: Bool) {
    let appearance = appearance(Highlight(id: 1, isReverse: isReverse, isDim: true))
    #expect(appearance.foregroundColor(for: 1) == Color(rgb: 0x808080))
    #expect(appearance.specialColor(for: 1) == Color(rgb: 0x808080))
    #expect(appearance.backgroundColor(for: 1) == (isReverse ? foreground : background))
  }

  @Test func `concealed text is hidden with its decorations, blinking text only half the time`() {
    var appearance = appearance(
      Highlight(id: 1, isConcealed: true, decorations: .init(isUnderline: true)),
      Highlight(id: 2, isBlinking: true, decorations: .init(isUnderline: true)),
    )
    #expect(appearance.isTextHidden(for: 1))
    #expect(appearance.decorations(for: 1) == .init())
    #expect(!appearance.isTextHidden(for: 2))
    #expect(appearance.decorations(for: 2).isUnderline)

    appearance.isBlinkingTextShown = false
    #expect(appearance.isTextHidden(for: 2))
    #expect(appearance.decorations(for: 2) == .init())
    #expect(!appearance.isTextHidden(for: 0))
  }

  @Test func `highlight table knows which highlights blink`() {
    var table = HighlightTable()
    table[1] = Highlight(id: 1, isBlinking: true)
    table[2] = Highlight(id: 2)
    #expect(table.blinkingIDs == [1])

    table[1] = Highlight(id: 1)
    #expect(table.blinkingIDs.isEmpty)
  }

  @Test func `highlight table grows only for definitions`() {
    var table = HighlightTable()

    table[5] = Highlight(id: 5)
    table[9] = nil
    table[-1] = Highlight(id: -1)

    #expect(table[5]?.id == 5)
    #expect(table[4] == nil)
    #expect(table[9] == nil)
    #expect(table[-1] == nil)
  }

  @Test func `text over a panel has only the backgrounds of its own`() {
    var appearance = appearance(
      Highlight(id: 1, foregroundColor: .init(rgb: 0x123456), backgroundColor: .init(rgb: 0x222222)),
      Highlight(id: 2, backgroundColor: .init(rgb: 0x333333)),
    )
    appearance.observedHighlights[.normalFloat] = 1
    #expect(appearance.panelBackgroundColor == Color(rgb: 0x222222))
    let overPanel = appearance.overPanel
    #expect(overPanel.backgroundColor(for: 0).alpha == 0)
    #expect(overPanel.backgroundColor(for: 1).alpha == 0)
    #expect(overPanel.backgroundColor(for: -2) == Color(rgb: 0x333333))
    #expect(overPanel.foregroundColor(for: -2) == Color(rgb: 0x123456))
  }

  @Test func `colour components come from the rgb value`() {
    let color = Color(rgb: 0x336699)
    #expect(color.red == 0x33 / 255.0)
    #expect(color.green == 0x66 / 255.0)
    #expect(color.blue == 0x99 / 255.0)
    #expect(color.with(alpha: 0.5).alpha == 0.5)
  }

  private func appearance(_ highlights: Highlight...) -> Appearance {
    var appearance = Appearance()
    appearance.defaultForegroundColor = foreground
    appearance.defaultBackgroundColor = background
    appearance.defaultSpecialColor = special
    for highlight in highlights {
      appearance.highlights[highlight.id] = highlight
    }
    return appearance
  }
}
