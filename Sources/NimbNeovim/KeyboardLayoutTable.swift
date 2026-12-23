// SPDX-License-Identifier: MIT

import Carbon.HIToolbox
import Foundation

/// What the keys of one keyboard layout type on another, ASCII one.
public struct KeyboardLayoutTable {
  /// What 'langmap' should be for the layout.
  public private(set) var langmap = ""

  /// Keyed by key code and Shift; only keys whose characters differ.
  private var asciiCharacters: [Int: String] = [:]

  public init() { }

  public init(current: TISInputSource, ascii: TISInputSource) {
    var pairs = [String]()
    var mapped = Set<String>()
    Self.withLayout(current) { currentLayout in
      Self.withLayout(ascii) { asciiLayout in
        for keyCode in UInt16(0) ..< 128 {
          for isShifted in [false, true] {
            guard
              let from = Self.translate(keyCode, isShifted: isShifted, in: currentLayout),
              let to = Self.translate(keyCode, isShifted: isShifted, in: asciiLayout),
              from != to,
              to.unicodeScalars.allSatisfy({ (0x21 ... 0x7E).contains($0.value) })
            else {
              continue
            }
            asciiCharacters[Self.key(keyCode, isShifted: isShifted)] = to
            if mapped.insert(from).inserted {
              pairs.append(Self.escaped(from) + Self.escaped(to))
            }
          }
        }
      }
    }
    langmap = pairs.joined(separator: ",")
  }

  private static func key(_ keyCode: UInt16, isShifted: Bool) -> Int {
    Int(keyCode) << 1 | (isShifted ? 1 : 0)
  }

  private static func withLayout(_ source: TISInputSource, _ body: (UnsafePointer<UCKeyboardLayout>) -> Void) {
    guard let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else {
      return
    }
    let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
    data.withUnsafeBytes { bytes in
      if let base = bytes.baseAddress {
        body(base.assumingMemoryBound(to: UCKeyboardLayout.self))
      }
    }
  }

  /// One printable character, or nil for a key that types none.
  private static func translate(
    _ keyCode: UInt16,
    isShifted: Bool,
    in layout: UnsafePointer<UCKeyboardLayout>,
  )
  -> String? {
    var deadKeyState: UInt32 = 0
    var length = 0
    var characters = [UniChar](repeating: 0, count: 4)
    let status = UCKeyTranslate(
      layout,
      keyCode,
      UInt16(kUCKeyActionDown),
      isShifted ? UInt32(shiftKey >> 8) & 0xFF : 0,
      UInt32(LMGetKbdType()),
      OptionBits(kUCKeyTranslateNoDeadKeysBit),
      &deadKeyState,
      characters.count,
      &length,
      &characters,
    )
    guard status == noErr, length > 0 else {
      return nil
    }
    let string = String(utf16CodeUnits: characters, count: length)
    // One code point: 'langmap' pairs single characters, so a letter with a
    // combining mark would shift every pair after it.
    guard
      string.unicodeScalars.count == 1,
      let scalar = string.unicodeScalars.first,
      scalar.value > 0x20, scalar.value != 0x7F,
      !(0xF700 ... 0xF8FF).contains(scalar.value)
    else {
      return nil
    }
    return string
  }

  /// Backslash before what 'langmap' would read as syntax.
  private static func escaped(_ character: String) -> String {
    [",", ";", "\\", "\"", "|"].contains(character) ? "\\" + character : character
  }

  /// The ASCII layout's character for a key, when the layout types something
  /// else there.
  public func asciiCharacter(keyCode: UInt16, isShifted: Bool) -> String? {
    asciiCharacters[Self.key(keyCode, isShifted: isShifted)]
  }
}
