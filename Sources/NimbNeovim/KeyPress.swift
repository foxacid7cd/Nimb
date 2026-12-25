// SPDX-License-Identifier: MIT

import AppKit
import Carbon
import NimbCore

public struct KeyPress: Sendable {
  public var keyCode: Int
  public var characters: String
  public var modifierFlags: NSEvent.ModifierFlags

  public var isEscape: Bool {
    keyCode == kVK_Escape
  }

  public init(
    keyCode: Int,
    characters: String,
    modifierFlags: NSEvent.ModifierFlags,
  ) {
    self.keyCode = keyCode
    self.characters = characters
    self.modifierFlags = modifierFlags
  }

  public init(
    event: NSEvent,
  ) {
    self.init(
      keyCode: Int(event.keyCode),
      characters: event.charactersIgnoringModifiers?.lowercased() ?? "",
      modifierFlags: event.modifierFlags,
    )
  }

  /// A chord for Neovim to map, nil for a key that types text. `asciiCharacter`
  /// looks a key up on the ASCII layout, so <C-w> is the same key on any layout.
  public init?(
    chord event: NSEvent,
    isMeta: Bool,
    asciiCharacter: (_ keyCode: UInt16, _ isShifted: Bool) -> String?,
  ) {
    self.init(event: event)
    let isCommand = modifierFlags.contains(.command)
    if !isCommand, modifierFlags.contains(.control) {
      characters = asciiCharacter(event.keyCode, false) ?? characters
      return
    }
    guard isCommand || (isMeta && modifierFlags.contains(.option)) else {
      return nil
    }
    let typed = asciiCharacter(event.keyCode, modifierFlags.contains(.shift)) ?? event.charactersIgnoringModifiers ?? ""
    guard let scalar = typed.unicodeScalars.first else {
      return nil
    }
    // A character has Shift in it already, unlike Space, an arrow or a function key.
    if scalar.value > 0x20, scalar.value != 0x7F, !(0xF700 ... 0xF8FF).contains(scalar.value) {
      characters = typed
      modifierFlags.remove(.shift)
    }
  }

  public func makeNvimKeyCode() -> String {
    guard let character = characters.first, let unicodeScalar = character.unicodeScalars.first else {
      return characters
    }
    let specialKey: String? =
      if keyCode == kVK_Escape {
        "Esc"
      } else {
        specialKeys[Int(unicodeScalar.value)]
      }
    let modifiers = modifierFlags.makeModifiers(isSpecialKey: specialKey != nil)
    let name = specialKey ?? escapedCharacters[character]
    if name != nil || !modifiers.isEmpty {
      return "<\((modifiers + [name ?? String(character)]).joined(separator: "-"))>"
    }
    return modifierFlags.contains(.shift) ? character.uppercased() : String(character)
  }
}

public extension NSEvent.ModifierFlags {
  func makeModifiers(isSpecialKey: Bool) -> [String] {
    var accumulator = [String]()
    if contains(.shift), isSpecialKey {
      accumulator.append("S")
    }
    if contains(.control) {
      accumulator.append("C")
    }
    if contains(.option) {
      accumulator.append("M")
    }
    if contains(.command) {
      accumulator.append("D")
    }
    return accumulator
  }
}

private let escapedCharacters: [Character: String] = ["<": "lt", "|": "Bar"]

private let specialKeys = [
  NSEnterCharacter: "CR", NSDeleteCharacter: "BS", NSBackspaceCharacter: "BS",
  NSDeleteFunctionKey: "Del", NSDeleteCharFunctionKey: "Del", NSTabCharacter: "Tab",
  NSBackTabCharacter: "Tab",
  NSCarriageReturnCharacter: "CR",
  NSUpArrowFunctionKey: "Up", NSDownArrowFunctionKey: "Down",
  NSLeftArrowFunctionKey: "Left",
  NSRightArrowFunctionKey: "Right", NSInsertFunctionKey: "Insert",
  NSHomeFunctionKey: "Home",
  NSBeginFunctionKey: "Begin", NSEndFunctionKey: "End",
  NSPageUpFunctionKey: "PageUp",
  NSPageDownFunctionKey: "PageDown", NSHelpFunctionKey: "Help",
  NSF1FunctionKey: "F1",
  NSF2FunctionKey: "F2", NSF3FunctionKey: "F3", NSF4FunctionKey: "F4",
  NSF5FunctionKey: "F5",
  NSF6FunctionKey: "F6", NSF7FunctionKey: "F7", NSF8FunctionKey: "F8",
  NSF9FunctionKey: "F9",
  NSF10FunctionKey: "F10", NSF11FunctionKey: "F11", NSF12FunctionKey: "F12",
  NSF13FunctionKey: "F13", NSF14FunctionKey: "F14", NSF15FunctionKey: "F15",
  NSF16FunctionKey: "F16", NSF17FunctionKey: "F17", NSF18FunctionKey: "F18",
  NSF19FunctionKey: "F19", NSF20FunctionKey: "F20", NSF21FunctionKey: "F21",
  NSF22FunctionKey: "F22", NSF23FunctionKey: "F23", NSF24FunctionKey: "F24",
  NSF25FunctionKey: "F25", NSF26FunctionKey: "F26", NSF27FunctionKey: "F27",
  NSF28FunctionKey: "F28", NSF29FunctionKey: "F29", NSF30FunctionKey: "F30",
  NSF31FunctionKey: "F31", NSF32FunctionKey: "F32", NSF33FunctionKey: "F33",
  NSF34FunctionKey: "F34", NSF35FunctionKey: "F35",
  Int(Character(" ").utf16.first!): "Space",
  Int(Character("\\").utf16.first!): "Bslash",
]
