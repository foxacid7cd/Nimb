// SPDX-License-Identifier: MIT

@testable import NimbState
import NimbCore
import Testing

struct HighlightTests {
  @Test(arguments: [
    "reverse", "italic", "bold", "dim", "blink", "conceal",
    "strikethrough", "underline", "undercurl", "underdouble", "underdotted", "underdashed", "overline",
  ])
  func `a style attribute turns on its own style and no other`(attribute: String) {
    #expect(styles(of: highlight([.string(attribute): true])) == [attribute])
    #expect(styles(of: highlight([.string(attribute): false])).isEmpty)
  }

  @Test func `each colour goes to its own place`() {
    let highlight = highlight(["foreground": 0x112233, "background": 0x445566, "special": 0x778899])

    #expect(highlight.foregroundColor == Color(rgb: 0x112233))
    #expect(highlight.backgroundColor == Color(rgb: 0x445566))
    #expect(highlight.specialColor == Color(rgb: 0x778899))
  }

  @Test func `a value of the wrong type is ignored`() {
    let highlight = highlight(["foreground": "red", "bold": 1, "blend": true, "url": 5, "italic": true])

    #expect(highlight.foregroundColor == nil)
    #expect(highlight.blend == 0)
    #expect(highlight.url == nil)
    #expect(styles(of: highlight) == ["italic"])
  }

  private func highlight(_ attributes: [Value: Value]) -> Highlight {
    Highlight(id: 1, rgbAttributes: attributes) { Issue.record($0) }
  }

  private func styles(of highlight: Highlight) -> [String] {
    let decorations = highlight.decorations
    return [
      ("reverse", highlight.isReverse),
      ("italic", highlight.isItalic),
      ("bold", highlight.isBold),
      ("dim", highlight.isDim),
      ("blink", highlight.isBlinking),
      ("conceal", highlight.isConcealed),
      ("strikethrough", decorations.isStrikethrough),
      ("underline", decorations.isUnderline),
      ("undercurl", decorations.isUndercurl),
      ("underdouble", decorations.isUnderdouble),
      ("underdotted", decorations.isUnderdotted),
      ("underdashed", decorations.isUnderdashed),
      ("overline", decorations.isOverline),
    ].filter(\.1).map(\.0)
  }
}
