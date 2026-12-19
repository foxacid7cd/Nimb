// SPDX-License-Identifier: MIT

import AppKit
import Carbon.HIToolbox

/// How keys on the current keyboard layout map to the user's ASCII layout
/// (ABC, U.S., Dvorak…), for a layout that types other characters.
@MainActor
enum KeyboardLayout {
  private struct Table {
    /// Keyed by key code and Shift; only keys whose characters differ.
    var asciiCharacters: [Int: String] = [:]
    var langmap = ""
  }

  /// Posted when the layout changes or mapping it is turned on or off.
  static let didChange = Notification.Name("KeyboardLayout.didChange")

  private static var cachedTable: Table? = nil
  private static var observer: NSObjectProtocol? = nil

  static var isMappingEnabled: Bool {
    get {
      UserDefaults.standard.object(forKey: "mapsLayoutToASCII") as? Bool ?? true
    }
    set {
      UserDefaults.standard.set(newValue, forKey: "mapsLayoutToASCII")
      NotificationCenter.default.post(name: didChange, object: nil)
    }
  }

  /// What 'langmap' should be: each character of the current layout as the
  /// character the same key types on the ASCII layout. Empty when the current
  /// layout is the ASCII one or mapping is off.
  static var langmap: String {
    isMappingEnabled ? table.langmap : ""
  }

  private static var table: Table {
    if let cachedTable {
      return cachedTable
    }
    observeLayoutChanges()
    let table = makeTable()
    cachedTable = table
    return table
  }

  /// The ASCII layout's character for a key, when the current layout types
  /// something else there; for chords, which mean the same key on any layout.
  static func asciiCharacter(keyCode: UInt16, isShifted: Bool) -> String? {
    table.asciiCharacters[Int(keyCode) << 1 | (isShifted ? 1 : 0)]
  }

  private static func observeLayoutChanges() {
    guard observer == nil else {
      return
    }
    observer = DistributedNotificationCenter.default().addObserver(
      forName: .init(kTISNotifySelectedKeyboardInputSourceChanged as String),
      object: nil,
      queue: .main,
    ) { _ in
      MainActor.assumeIsolated {
        cachedTable = nil
        NotificationCenter.default.post(name: didChange, object: nil)
      }
    }
  }

  private static func makeTable() -> Table {
    guard
      let current = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
      !isASCIICapable(current),
      let ascii = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue()
    else {
      return .init()
    }
    var table = Table()
    var pairs = [String]()
    var mapped = Set<String>()
    withLayout(current) { currentLayout in
      withLayout(ascii) { asciiLayout in
        for keyCode in UInt16(0) ..< 128 {
          for isShifted in [false, true] {
            guard
              let from = translate(keyCode, isShifted: isShifted, in: currentLayout),
              let to = translate(keyCode, isShifted: isShifted, in: asciiLayout),
              from != to,
              to.unicodeScalars.allSatisfy({ (0x21 ... 0x7E).contains($0.value) })
            else {
              continue
            }
            table.asciiCharacters[Int(keyCode) << 1 | (isShifted ? 1 : 0)] = to
            if mapped.insert(from).inserted {
              pairs.append(escaped(from) + escaped(to))
            }
          }
        }
      }
    }
    table.langmap = pairs.joined(separator: ",")
    return table
  }

  private static func isASCIICapable(_ source: TISInputSource) -> Bool {
    guard let raw = TISGetInputSourceProperty(source, kTISPropertyInputSourceIsASCIICapable) else {
      return false
    }
    return CFBooleanGetValue(Unmanaged<CFBoolean>.fromOpaque(raw).takeUnretainedValue())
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
}
