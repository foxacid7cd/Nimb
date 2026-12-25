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
    Case(characters: "<", modifiers: .control, expected: "<C-lt>"),
    Case(characters: "|", modifiers: .control, expected: "<C-Bar>"),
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
    let keyPress = try KeyPress(event: event("A", modifiers: [.control, .shift], keyCode: kVK_ANSI_A))
    #expect(keyPress.keyCode == kVK_ANSI_A)
    #expect(keyPress.characters == "a")
    #expect(keyPress.makeNvimKeyCode() == "<C-a>")
  }

  @Test(arguments: [
    Case(characters: "s", modifiers: .command, expected: "<D-s>"),
    Case(characters: "S", modifiers: [.command, .shift], expected: "<D-S>"),
    Case(characters: "s", modifiers: [.control, .option, .command], expected: "<C-M-D-s>"),
    Case(characters: "|", modifiers: [.command, .shift], expected: "<D-Bar>"),
    Case(characters: key(NSLeftArrowFunctionKey), modifiers: [.command, .shift], expected: "<S-D-Left>"),
    Case(characters: " ", modifiers: [.command, .shift], expected: "<S-D-Space>"),
    Case(characters: " ", modifiers: [.option, .shift], expected: "<S-M-Space>"),
    Case(characters: "S", modifiers: [.control, .shift], expected: "<C-s>"),
    Case(characters: "S", modifiers: [.option, .shift], expected: "<M-S>"),
  ])
  func `a chord keeps the case Shift gives, except with Control`(testCase: Case) throws {
    let chord = try KeyPress(
      chord: event(testCase.characters, modifiers: testCase.modifiers),
      isMeta: true,
      asciiCharacter: { _, _ in nil },
    )
    #expect(chord?.makeNvimKeyCode() == testCase.expected)
  }

  @Test(arguments: [
    Case(characters: "ц", modifiers: .control, expected: "<C-w>"),
    Case(characters: "Ц", modifiers: [.control, .shift], expected: "<C-w>"),
    Case(characters: "ц", modifiers: .command, expected: "<D-w>"),
    Case(characters: "Ц", modifiers: [.option, .shift], expected: "<M-W>"),
  ])
  func `a chord is the same key on any layout`(testCase: Case) throws {
    let chord = try KeyPress(
      chord: event(testCase.characters, modifiers: testCase.modifiers, keyCode: kVK_ANSI_W),
      isMeta: true,
      asciiCharacter: { keyCode, isShifted in keyCode == kVK_ANSI_W ? (isShifted ? "W" : "w") : nil },
    )
    #expect(chord?.makeNvimKeyCode() == testCase.expected)
  }

  @Test func `a key that types text is no chord`() throws {
    let typing: [(String, NSEvent.ModifierFlags, Bool)] = [
      ("a", [], true), ("A", .shift, true), ("a", .option, false), ("", .option, true),
    ]
    for (characters, modifiers, isMeta) in typing {
      let event = try event(characters, modifiers: modifiers)
      #expect(KeyPress(chord: event, isMeta: isMeta, asciiCharacter: { _, _ in nil }) == nil)
    }
  }

  @Test func `escape is recognised by its key code`() {
    #expect(KeyPress(keyCode: kVK_Escape, characters: "\u{1B}", modifierFlags: []).isEscape)
    #expect(!KeyPress(keyCode: kVK_ANSI_A, characters: "a", modifierFlags: []).isEscape)
  }

  private func event(_ characters: String, modifiers: NSEvent.ModifierFlags, keyCode: Int = 0) throws -> NSEvent {
    try #require(NSEvent.keyEvent(
      with: .keyDown,
      location: .zero,
      modifierFlags: modifiers,
      timestamp: 0,
      windowNumber: 0,
      context: nil,
      characters: characters,
      charactersIgnoringModifiers: characters,
      isARepeat: false,
      keyCode: UInt16(keyCode),
    ))
  }
}
