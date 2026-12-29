// SPDX-License-Identifier: MIT

import AppKit
import NimbCore
import NimbRendering
import NimbState

/// Which Option keys type Meta chords instead of the layout's characters, so
/// one can stay free for characters like brackets on some layouts.
enum OptionAsMeta: String, CaseIterable {
  case none
  case left
  case right
  case both

  var title: String {
    switch self {
    case .none:
      "Off"
    case .left:
      "Left Option"
    case .right:
      "Right Option"
    case .both:
      "Both Option keys"
    }
  }

  func isMeta(_ flags: NSEvent.ModifierFlags) -> Bool {
    let isLeft = flags.rawValue & UInt(NX_DEVICELALTKEYMASK) != 0
    let isRight = flags.rawValue & UInt(NX_DEVICERALTKEYMASK) != 0
    return switch self {
    case .none:
      false
    case .left:
      isLeft
    case .right:
      isRight
    case .both:
      isLeft || isRight
    }
  }
}

/// What the app looks like, and so the 'background' its Neovims are given.
enum AppAppearance: String, CaseIterable {
  case system
  case light
  case dark

  var title: String {
    switch self {
    case .system:
      "System"
    case .light:
      "Light"
    case .dark:
      "Dark"
    }
  }

  var appKit: NSAppearance? {
    switch self {
    case .system:
      nil
    case .light:
      NSAppearance(named: .aqua)
    case .dark:
      NSAppearance(named: .darkAqua)
    }
  }
}

extension ThinStrokes {
  var title: String {
    switch self {
    case .never:
      "Never"
    case .retina:
      "On Retina displays"
    case .darkBackgrounds:
      "On dark backgrounds"
    case .retinaDarkBackgrounds:
      "On dark backgrounds, Retina only"
    case .always:
      "Always"
    }
  }
}

extension MessagesCorner {
  var title: String {
    switch self {
    case .left:
      "Bottom left"
    case .right:
      "Bottom right"
    }
  }
}

struct RestorableWindow: Codable {
  /// Outside full screen, so leaving it later goes back here.
  var frame: CGRect
  var isFullScreen: Bool
  var workingDirectory: String?
}

/// Where the user left an external window of some kind.
struct ExternalWindowPlacement: Codable {
  var topLeft: CGPoint
  /// nil unless the user has resized it.
  var columnsCount: Int?
  var rowsCount: Int?

  var size: IntegerSize? {
    guard let columnsCount, let rowsCount else {
      return nil
    }
    return .init(columnsCount: columnsCount, rowsCount: rowsCount)
  }
}

extension UserDefaults {
  var optionAsMeta: OptionAsMeta {
    get {
      string(forKey: "optionAsMeta").flatMap(OptionAsMeta.init(rawValue:)) ?? .none
    }
    set {
      set(newValue.rawValue, forKey: "optionAsMeta")
    }
  }

  var appAppearance: AppAppearance {
    get {
      string(forKey: "appearance").flatMap(AppAppearance.init(rawValue:)) ?? .system
    }
    set {
      set(newValue.rawValue, forKey: "appearance")
    }
  }

  /// For measurements: keeps building and presenting frames while the window is
  /// minimized or covered, and keeps App Nap away.
  var rendersWhileHidden: Bool {
    bool(forKey: "rendersWhileHidden")
  }

  /// The system's "Close windows when quitting an application", inverted.
  var reopensWindowsAfterQuit: Bool {
    bool(forKey: "NSQuitAlwaysKeepsWindows")
  }

  /// By what Neovim says the window is for.
  var externalWindowPlacements: [String: ExternalWindowPlacement] {
    get {
      data(forKey: "externalWindowPlacements")
        .flatMap { try? JSONDecoder().decode([String: ExternalWindowPlacement].self, from: $0) } ?? [:]
    }
    set {
      set(try? JSONEncoder().encode(newValue), forKey: "externalWindowPlacements")
    }
  }

  /// The windows open at the last quit, back to front.
  var restorableWindows: [RestorableWindow] {
    get {
      guard
        let data = data(forKey: "restorableWindows"),
        let windows = try? JSONDecoder().decode([RestorableWindow].self, from: data)
      else {
        return []
      }
      return windows
    }
    set {
      set(try? JSONEncoder().encode(newValue), forKey: "restorableWindows")
    }
  }

  /// Lines or columns scrolled per cell of trackpad travel.
  var scrollSpeed: Double {
    get {
      let value = double(forKey: "scrollSpeed")
      return value > 0 ? value : 1
    }
    set {
      set(newValue, forKey: "scrollSpeed")
    }
  }

  var isCursorAnimationEnabled: Bool {
    get {
      object(forKey: "cursorAnimation") as? Bool ?? true
    }
    set {
      set(newValue, forKey: "cursorAnimation")
    }
  }

  var isLigaturesEnabled: Bool {
    get {
      object(forKey: "ligatures") as? Bool ?? true
    }
    set {
      set(newValue, forKey: "ligatures")
    }
  }

  var thinStrokes: ThinStrokes {
    get {
      string(forKey: "thinStrokes").flatMap(ThinStrokes.init(rawValue:)) ?? .retinaDarkBackgrounds
    }
    set {
      set(newValue.rawValue, forKey: "thinStrokes")
    }
  }

  var cursorShader: CursorShader {
    get {
      string(forKey: "cursorShader").flatMap(CursorShader.init(rawValue:)) ?? .glide
    }
    set {
      set(newValue.rawValue, forKey: "cursorShader")
    }
  }

  var isSmoothScrollingEnabled: Bool {
    get {
      object(forKey: "smoothScrolling") as? Bool ?? true
    }
    set {
      set(newValue, forKey: "smoothScrolling")
    }
  }

  var isFloatingWindowEffectsEnabled: Bool {
    get {
      object(forKey: "floatingWindowEffects") as? Bool ?? true
    }
    set {
      set(newValue, forKey: "floatingWindowEffects")
    }
  }

  var isCommandLineFloating: Bool {
    get {
      object(forKey: "floatingCommandLine") as? Bool ?? true
    }
    set {
      set(newValue, forKey: "floatingCommandLine")
    }
  }

  var messagesCorner: MessagesCorner {
    get {
      string(forKey: "messagesCorner").flatMap(MessagesCorner.init(rawValue:)) ?? .right
    }
    set {
      set(newValue.rawValue, forKey: "messagesCorner")
    }
  }

  var keepsNeovimRunningWhenWindowCloses: Bool {
    get {
      object(forKey: "keepsNeovimRunningWhenWindowCloses") as? Bool ?? true
    }
    set {
      set(newValue, forKey: "keepsNeovimRunningWhenWindowCloses")
    }
  }
}

public extension UserDefaults {
  var debug: State.Debug {
    get {
      guard
        let data = value(forKey: "debug") as? Data,
        let debug = try? JSONDecoder().decode(State.Debug.self, from: data)
      else {
        return .init()
      }
      return debug
    }
    set(value) {
      let data = try! JSONEncoder().encode(value)
      set(data, forKey: "debug")
    }
  }
}
