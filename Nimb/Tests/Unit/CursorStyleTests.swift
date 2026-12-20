// SPDX-License-Identifier: MIT

import CoreGraphics
import NimbCore
import NimbState
import Testing

@MainActor
struct CursorStyleTests {
  @Test func `parses a mode_info_set cursor style`() throws {
    let style = try CursorStyle(raw: [
      "name": "insert",
      "short_name": "i",
      "mouse_shape": 0,
      "blinkon": 400,
      "blinkoff": 250,
      "blinkwait": 700,
      "cell_percentage": 25,
      "cursor_shape": "vertical",
      "attr_id": 7,
      "attr_id_lm": 8,
      "id_lm": 9,
    ])

    #expect(style.name == "insert")
    #expect(style.shortName == "i")
    #expect(style.blinkOn == 400)
    #expect(style.blinkOff == 250)
    #expect(style.blinkWait == 700)
    #expect(style.cellPercentage == 25)
    #expect(style.cursorShape == .vertical)
    #expect(style.attrID == 7)
    #expect(style.attrIDLm == 8)
    #expect(style.idLm == 9)
  }

  @Test func `unknown shape leaves the shape unset`() throws {
    let style = try CursorStyle(raw: ["cursor_shape": "triangle"])
    #expect(style.cursorShape == nil)
  }

  @Test func `style that is not a dictionary is an error`() {
    #expect(throws: (any Error).self) {
      try CursorStyle(raw: "block")
    }
  }

  @Test(arguments: [
    (CursorShape?.some(.block), Int?.none, true),
    (.horizontal, 20, false),
    (.horizontal, 30, true),
    (.vertical, 25, false),
    (.vertical, nil, false),
    (nil, 100, false),
  ])
  func `draws the text under a cursor that covers enough of the cell`(
    shape: CursorShape?,
    cellPercentage: Int?,
    expected: Bool,
  ) {
    let style = CursorStyle(cellPercentage: cellPercentage, cursorShape: shape)
    #expect(style.shouldDrawParentText == expected)
  }

  @Test func `cell frame follows the shape`() throws {
    let font = Font()
    let cell = CGSize(width: font.cellWidth, height: font.cellHeight)

    let block = try #require(CursorStyle(cursorShape: .block).cellFrame(columnsCount: 2, font: font))
    #expect(block == CGRect(x: 0, y: 0, width: cell.width * 2, height: cell.height))

    let horizontal = try #require(
      CursorStyle(cellPercentage: 20, cursorShape: .horizontal).cellFrame(columnsCount: 1, font: font),
    )
    #expect(horizontal.height == cell.height * 0.2)
    #expect(horizontal.maxY == cell.height)

    let vertical = try #require(CursorStyle(cursorShape: .vertical).cellFrame(columnsCount: 1, font: font))
    #expect(vertical.width == cell.width * 0.25)
    #expect(vertical.height == cell.height)

    #expect(CursorStyle().cellFrame(columnsCount: 1, font: font) == nil)
  }
}
