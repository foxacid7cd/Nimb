// SPDX-License-Identifier: MIT

import Carbon.HIToolbox
import NimbNeovim
import Testing

@MainActor
struct KeyboardLayoutTableTests {
  @Test func `keys of a Cyrillic layout map to the Latin letters on them`() throws {
    let table = try KeyboardLayoutTable(current: layout("Russian"), ascii: layout("US"))
    #expect(table.asciiCharacter(keyCode: UInt16(kVK_ANSI_A), isShifted: false) == "a")
    #expect(table.asciiCharacter(keyCode: UInt16(kVK_ANSI_A), isShifted: true) == "A")
    #expect(table.asciiCharacter(keyCode: UInt16(kVK_ANSI_Semicolon), isShifted: false) == ";")
    #expect(table.asciiCharacter(keyCode: UInt16(kVK_Space), isShifted: false) == nil)
    #expect(table.asciiCharacter(keyCode: UInt16(kVK_ANSI_1), isShifted: false) == nil)
  }

  @Test func `langmap is pairs of characters, its own syntax escaped`() throws {
    let langmap = try KeyboardLayoutTable(current: layout("Russian"), ascii: layout("US")).langmap
    var pairs = [""]
    var isEscaped = false
    for character in langmap {
      if !isEscaped, character == "\\" {
        isEscaped = true
      } else if !isEscaped, character == "," {
        pairs.append("")
      } else {
        pairs[pairs.count - 1].append(character)
        isEscaped = false
      }
    }
    #expect(pairs.allSatisfy { $0.count == 2 }, "\(langmap)")
    #expect(pairs.contains("фa") && pairs.contains("ФA") && pairs.contains("ж;"))
    #expect(langmap.contains("ж\\;"))
    #expect(Set(pairs.map(\.first)).count == pairs.count)
  }

  @Test func `a layout maps to itself with nothing to do`() throws {
    let table = try KeyboardLayoutTable(current: layout("US"), ascii: layout("US"))
    #expect(table.langmap.isEmpty)
    #expect(table.asciiCharacter(keyCode: UInt16(kVK_ANSI_A), isShifted: false) == nil)
  }

  /// A layout macOS comes with, whether or not it is turned on.
  private func layout(_ name: String) throws -> TISInputSource {
    let filter = [kTISPropertyInputSourceID as String: "com.apple.keylayout.\(name)"] as CFDictionary
    let sources = TISCreateInputSourceList(filter, true)?.takeRetainedValue() as? [TISInputSource]
    return try #require(sources?.first)
  }
}
