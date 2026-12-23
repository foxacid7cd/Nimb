// SPDX-License-Identifier: MIT

import AppKit
import Carbon.HIToolbox
import NimbNeovim

/// How keys on the current keyboard layout map to the user's ASCII layout
/// (ABC, U.S., Dvorak…), for a layout that types other characters.
@MainActor
enum KeyboardLayout {
  /// Posted when the layout changes or mapping it is turned on or off.
  static let didChange = Notification.Name("KeyboardLayout.didChange")

  private static var cachedTable: KeyboardLayoutTable? = nil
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

  private static var table: KeyboardLayoutTable {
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
    table.asciiCharacter(keyCode: keyCode, isShifted: isShifted)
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

  private static func makeTable() -> KeyboardLayoutTable {
    guard
      let current = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
      !isASCIICapable(current),
      let ascii = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue()
    else {
      return .init()
    }
    return .init(current: current, ascii: ascii)
  }

  private static func isASCIICapable(_ source: TISInputSource) -> Bool {
    guard let raw = TISGetInputSourceProperty(source, kTISPropertyInputSourceIsASCIICapable) else {
      return false
    }
    return CFBooleanGetValue(Unmanaged<CFBoolean>.fromOpaque(raw).takeUnretainedValue())
  }
}
