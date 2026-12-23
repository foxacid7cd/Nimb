// SPDX-License-Identifier: MIT

import AppKit
import Carbon
import NimbNeovim
import Testing

struct KeyPressTests {
  struct Case: Sendable, CustomTestStringConvertible {
    var characters: String
    var modifiers: NSEvent.ModifierFlags = []
    var keyCode = 0
    var expected: String

    var testDescription: String {
      "\(expected)"
    }
  }

  private static func key(_ functionKey: Int) -> String {
    String(UnicodeScalar(UInt32(functionKey))!)
  }

  @Test(arguments: [
    Case(characters: "a", expected: "a"),
    Case(characters: "a", modifiers: .shift, expected: "A"),
    Case(characters: "é", modifiers: .shift, expected: "É"),
    Case(characters: "a", modifiers: .control, expected: "<C-a>"),
    Case(characters: "a", modifiers: .command, expected: "<D-a>"),
    Case(characters: "a", modifiers: .option, expected: "<M-a>"),
    Case(characters: "a", modifiers: [.control, .option, .command], expected: "<C-M-D-a>"),
    Case(characters: "a", modifiers: [.control, .shift], expected: "<C-a>"),
    Case(characters: "<", expected: "<lt>"),
    Case(characters: "<", modifiers: .shift, expected: "<lt>"),
    Case(characters: "<", modifiers: .control, expected: "<C-<>"),
    Case(characters: " ", expected: "<Space>"),
    Case(characters: " ", modifiers: .control, expected: "<C-Space>"),
    Case(characters: "\\", expected: "<Bslash>"),
    Case(characters: "\r", expected: "<CR>"),
    Case(characters: "\r", modifiers: .shift, expected: "<S-CR>"),
    Case(characters: "\t", expected: "<Tab>"),
    Case(characters: key(NSBackTabCharacter), modifiers: .shift, expected: "<S-Tab>"),
    Case(characters: key(NSDeleteCharacter), expected: "<BS>"),
    Case(characters: key(NSDeleteFunctionKey), expected: "<Del>"),
    Case(characters: key(NSUpArrowFunctionKey), modifiers: [.numericPad, .function], expected: "<Up>"),
    Case(characters: key(NSLeftArrowFunctionKey), modifiers: .shift, expected: "<S-Left>"),
    Case(characters: key(NSDownArrowFunctionKey), modifiers: .command, expected: "<D-Down>"),
    Case(characters: key(NSF5FunctionKey), modifiers: .function, expected: "<F5>"),
    Case(characters: "\u{1B}", keyCode: kVK_Escape, expected: "<Esc>"),
    Case(characters: "\u{1B}", modifiers: .shift, keyCode: kVK_Escape, expected: "<S-Esc>"),
    Case(characters: "", expected: ""),
  ])
  func `translates to Neovim key notation`(testCase: Case) {
    let keyPress = KeyPress(keyCode: testCase.keyCode, characters: testCase.characters, modifierFlags: testCase.modifiers)
    #expect(keyPress.makeNvimKeyCode() == testCase.expected)
  }

  @Test func `an event gives the key without its modifiers applied`() throws {
    let event = try #require(NSEvent.keyEvent(
      with: .keyDown,
      location: .zero,
      modifierFlags: [.control, .shift],
      timestamp: 0,
      windowNumber: 0,
      context: nil,
      characters: "\u{1}",
      charactersIgnoringModifiers: "A",
      isARepeat: false,
      keyCode: UInt16(kVK_ANSI_A),
    ))
    let keyPress = KeyPress(event: event)
    #expect(keyPress.keyCode == kVK_ANSI_A)
    #expect(keyPress.characters == "a")
    #expect(keyPress.makeNvimKeyCode() == "<C-a>")
  }

  @Test func `escape is recognised by its key code`() {
    #expect(KeyPress(keyCode: kVK_Escape, characters: "\u{1B}", modifierFlags: []).isEscape)
    #expect(!KeyPress(keyCode: kVK_ANSI_A, characters: "a", modifierFlags: []).isEscape)
  }
}
