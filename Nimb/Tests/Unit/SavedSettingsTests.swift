// SPDX-License-Identifier: MIT

import Foundation
import NimbCore
import NimbNeovim
import Testing

struct SavedSettingsTests {
  @Test func `the window geometry reads back, and goes`() throws {
    try withDefaults { defaults in
      #expect(defaults.savedWindowGeometry == nil)
      defaults.savedWindowGeometry = .init(
        contentSize: .init(width: 800, height: 600),
        outerGridSize: .init(columnsCount: 100, rowsCount: 40),
      )
      #expect(defaults.savedWindowGeometry?.contentSize == .init(width: 800, height: 600))
      #expect(defaults.savedWindowGeometry?.outerGridSize == .init(columnsCount: 100, rowsCount: 40))
      defaults.savedWindowGeometry = nil
      #expect(defaults.savedWindowGeometry == nil)
    }
  }

  @Test func `a geometry saved by an older Nimb is read, then replaced`() throws {
    try withDefaults { defaults in
      defaults.set(800.0, forKey: "windowWidth")
      defaults.set(600.0, forKey: "windowHeight")
      defaults.set(100, forKey: "columnsCount")
      #expect(defaults.savedWindowGeometry == nil)
      defaults.set(40, forKey: "rowsCount")
      let geometry = try #require(defaults.savedWindowGeometry)
      #expect(geometry.outerGridSize == .init(columnsCount: 100, rowsCount: 40))

      defaults.savedWindowGeometry = geometry
      #expect(defaults.object(forKey: "windowWidth") == nil)
      #expect(defaults.savedWindowGeometry?.contentSize == .init(width: 800, height: 600))
    }
  }

  @Test func `the colorscheme's background is kept for dark and light apart`() throws {
    try withDefaults { defaults in
      #expect(defaults.lastColorschemeBackground(for: .dark) == nil)
      defaults.setLastColorschemeBackground(0x222436, for: .dark)
      #expect(defaults.lastColorschemeBackground(for: .light) == nil)
      defaults.setLastColorschemeBackground(0xE1E2E7, for: .light)
      #expect(defaults.lastColorschemeBackground(for: .dark) == 0x222436)
      #expect(defaults.lastColorschemeBackground(for: .light) == 0xE1E2E7)
    }
  }

  @Test func `the environment reads back`() throws {
    try withDefaults { defaults in
      #expect(defaults.environmentOverlay.isEmpty)
      defaults.environmentOverlay = ["EDITOR": "nimb -w", "EMPTY": ""]
      #expect(defaults.environmentOverlay == ["EDITOR": "nimb -w", "EMPTY": ""])
    }
  }

  @Test func `the configuration to start with reads back`() throws {
    try withDefaults { defaults in
      func isKept(_ vimrc: Vimrc) -> Bool {
        defaults.vimrc = vimrc
        return switch (vimrc, defaults.vimrc) {
        case (.default, .default),
             (.none, .none),
             (.norc, .norc):
          true
        case let (.custom(url), .custom(read)):
          url.path(percentEncoded: false) == read.path(percentEncoded: false)
        default:
          false
        }
      }
      #expect(isKept(.norc))
      #expect(isKept(.none))
      #expect(isKept(.custom(URL(filePath: "/tmp/my vimrc.lua"))))
      #expect(isKept(.default))
      #expect(defaults.object(forKey: "vimrc") == nil)
    }
  }

  private func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
    let directory = FileManager.default.temporaryDirectory.appending(path: "NimbTests-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    // A path, since a name leaves an empty file in ~/Library/Preferences.
    let suiteName = directory.appending(path: "defaults").path(percentEncoded: false)
    try body(#require(UserDefaults(suiteName: suiteName)))
  }
}
