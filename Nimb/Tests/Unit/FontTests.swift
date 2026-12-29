// SPDX-License-Identifier: MIT

import AppKit
import NimbState
import Testing

@MainActor
struct FontTests {
  @Test(arguments: [
    ("Menlo:h13", ["Menlo"], [13]),
    ("Menlo", ["Menlo"], [nil]),
    ("Menlo:h12.5:b, Monaco:w8:h11", ["Menlo", "Monaco"], [12.5, 11]),
    ("Fira\\ Code:h14", ["Fira Code"], [14]),
    ("Odd\\, Name:h9", ["Odd, Name"], [9]),
    ("Menlo:hx", ["Menlo"], [nil]),
    (",:h12,", [], []),
    ("", [], []),
  ] as [(String, [String], [Double?])])
  func `'guifont' lists names with sizes`(value: String, names: [String], sizes: [Double?]) {
    let entries = Font.parseGuifont(value)
    #expect(entries.map(\.name) == names)
    #expect(entries.map(\.size) == sizes)
  }

  @Test(arguments: [(13, "Menlo:h13"), (12.5, "Menlo:h12.5")])
  func `a font reads back from the entry it makes`(size: Double, entry: String) throws {
    let font = try font("Menlo-Regular", size)
    #expect(font.guifontEntry == entry)
    let parsed = try #require(Font.parseGuifont(font.guifontEntry).first)
    #expect(parsed.name == "Menlo")
    #expect(parsed.size == size)
  }

  @Test func `the regular face stays regular when a bold one is chosen`() throws {
    let font = try font("Menlo-Bold", 13)
    #expect(!font.appKit().fontDescriptor.symbolicTraits.contains(.bold))
    #expect(font.appKit(isBold: true).fontDescriptor.symbolicTraits.contains(.bold))
    #expect(font.appKit(isBold: true, isItalic: true).fontDescriptor.symbolicTraits.isSuperset(of: [.bold, .italic]))
  }

  @Test func `'linespace' changes the height only, down to a point`() throws {
    let font = try font("Menlo-Regular", 13)
    let spaced = font.withLineSpace(4)
    #expect(spaced.cellHeight == font.cellHeight + 4)
    #expect(spaced.cellWidth == font.cellWidth)
    #expect(font.withLineSpace(-1000).cellHeight == 1)
  }

  @Test(arguments: [("Menlo-Regular", 13), ("Menlo-Regular", 11), ("Monaco", 12), ("Courier", 14)] as [(String, Double)], [1, 2] as [Double])
  func `a cell is a whole number of the display's pixels wide`(font: (name: String, size: Double), scale: Double) throws {
    let font = try self.font(font.name, font.size).withDisplayScale(scale)
    #expect((font.cellWidth * scale).rounded() == font.cellWidth * scale)
    #expect(abs(font.letterSpacing) <= 0.5 / scale)
  }

  @Test func `fonts differ by display only when it changes the cell`() throws {
    let same = try font("Menlo-Regular", 13)
    #expect(same.withDisplayScale(1) == same.withDisplayScale(2))
    let different = try font("Menlo-Regular", 14)
    #expect(different.withDisplayScale(1) != different.withDisplayScale(2))
  }

  @Test func `fonts differ by line space, ligatures and stroke weight`() throws {
    let font = try font("Menlo-Regular", 13)
    let others = [font.withLineSpace(1), font.withLigaturesEnabled(false), font.withThinStrokes(.always)]
    #expect(Set([font, font.withLineSpace(0), font.withThinStrokes(.never)] + others).count == 4)
  }

  @Test func `'guifontwide' draws double-width characters only`() throws {
    let font = try font("Menlo-Regular", 13)
    let wide = try #require(NSFont(name: "HiraginoSans-W3", size: 15))
    let both = font.withWide(wide)
    #expect(both.cellSize == font.cellSize)
    #expect(both.appKit().familyName == "Menlo")
    #expect(both.appKit(isDoubleWidth: true).familyName == wide.familyName)
    #expect(both.appKit(isDoubleWidth: true).pointSize == 15)
    #expect(font.appKit(isDoubleWidth: true).familyName == "Menlo")
    #expect(both != font)
    #expect(both.withWide(nil) == font)

    func fonts(_ text: String, isDoubleWidth: Bool, font: Font) -> [String?] {
      let content = RowPartContent.text(text, cellsCount: isDoubleWidth ? 2 : text.count, isDoubleWidth: isDoubleWidth)
      let run = DrawRun(
        rowPartContent: content,
        originColumn: 0,
        highlightID: 0,
        font: font,
        isBold: false,
        isItalic: false,
      )
      return run.glyphRuns?.map(\.appKitFont.familyName) ?? []
    }
    #expect(fonts("字 ", isDoubleWidth: true, font: both) == [wide.familyName])
    #expect(fonts("字 ", isDoubleWidth: true, font: font) != [wide.familyName])
    #expect(fonts("ab", isDoubleWidth: false, font: both) == ["Menlo"])
  }

  private func font(_ name: String, _ size: Double) throws -> Font {
    try Font(#require(NSFont(name: name, size: size)))
  }
}
