// SPDX-License-Identifier: MIT

import AppKit
import NimbState

/// The glass every panel is made of, as the system has it set.
class PanelMaterialView: NSView {
  private enum Material {
    case glass
    case blur
    case solid
  }

  static let cornerRadius: CGFloat = 12

  private static var material: Material {
    guard
      UserDefaults.standard.isFloatingWindowEffectsEnabled,
      !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
    else {
      return .solid
    }
    if #available(macOS 26, *) {
      return .glass
    }
    return .blur
  }

  override var isFlipped: Bool {
    true
  }

  override var mouseDownCanMoveWindow: Bool {
    false
  }

  override var wantsUpdateLayer: Bool {
    true
  }

  /// Where panels put what they show.
  let contentView = PanelContentView()

  var borderColor: NSColor? = nil {
    didSet { needsDisplay = true }
  }

  private let borderView = PanelContentView()
  private var material: Material? = nil
  private var materialView: NSView? = nil

  init() {
    super.init(frame: .zero)
    wantsLayer = true
    clipsToBounds = false
    borderView.wantsLayer = true
    borderView.layer!.cornerRadius = Self.cornerRadius
    borderView.layer!.cornerCurve = .continuous
    borderView.layer!.borderWidth = 0.5
    addSubview(borderView)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func hitTest(_ point: NSPoint) -> NSView? {
    let view = super.hitTest(point)
    return view is NSButton || view == nil ? view : self
  }

  override func acceptsFirstMouse(for _: NSEvent?) -> Bool {
    true
  }

  override func mouseDown(with _: NSEvent) { }

  override func rightMouseDown(with _: NSEvent) { }

  override func scrollWheel(with _: NSEvent) { }

  override func setFrameSize(_ newSize: NSSize) {
    super.setFrameSize(newSize)
    materialView?.frame = bounds
    contentView.frame = bounds
    borderView.frame = bounds
  }

  override func updateLayer() {
    borderView.layer!.borderColor = (borderColor ?? .separatorColor).cgColor
  }

  func follow(_ appearance: Appearance) {
    let material = Self.material
    if material != self.material {
      self.material = material
      replaceMaterialView(for: material)
    }
    let color = appearance.panelBackgroundColor.appKit
    if #available(macOS 26, *), let glassView = materialView as? NSGlassEffectView {
      glassView.tintColor = color.withAlphaComponent(0.45)
    } else {
      contentView.layer!.backgroundColor = color.withAlphaComponent(material == .solid ? 1 : 0.45).cgColor
    }
  }

  func fadeIn() {
    guard
      UserDefaults.standard.isFloatingWindowEffectsEnabled,
      !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    else {
      return
    }
    let animation = CABasicAnimation(keyPath: "opacity")
    animation.fromValue = 0
    animation.duration = 0.12
    layer!.add(animation, forKey: "fadeIn")
  }

  private func replaceMaterialView(for material: Material) {
    contentView.removeFromSuperview()
    materialView?.removeFromSuperview()
    contentView.wantsLayer = true
    contentView.layer!.backgroundColor = nil

    let materialView: NSView
    if #available(macOS 26, *), material == .glass {
      let glassView = NSGlassEffectView()
      glassView.cornerRadius = Self.cornerRadius
      glassView.contentView = contentView
      materialView = glassView
    } else if material == .blur {
      let effectView = NSVisualEffectView()
      effectView.material = .menu
      effectView.blendingMode = .withinWindow
      effectView.state = .active
      effectView.addSubview(contentView)
      materialView = effectView
    } else {
      materialView = NSView()
      materialView.addSubview(contentView)
    }
    if material != .glass {
      materialView.wantsLayer = true
      materialView.layer!.cornerRadius = Self.cornerRadius
      materialView.layer!.cornerCurve = .continuous
      materialView.layer!.masksToBounds = true
      let shadow = NSShadow()
      shadow.shadowColor = .black.withAlphaComponent(0.2)
      shadow.shadowBlurRadius = 12
      shadow.shadowOffset = .init(width: 0, height: 3)
      self.shadow = shadow
    } else {
      shadow = nil
    }
    materialView.frame = bounds
    contentView.frame = bounds
    addSubview(materialView, positioned: .below, relativeTo: borderView)
    self.materialView = materialView
  }
}

final class PanelContentView: NSView {
  override var isFlipped: Bool {
    true
  }
}

extension NSTextField {
  /// A line of a panel's own, as opposed to Neovim's text.
  static func panelLabel(size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor = .secondaryLabelColor) -> NSTextField {
    let label = NSTextField(labelWithString: "")
    label.font = .systemFont(ofSize: size, weight: weight)
    label.textColor = color
    label.lineBreakMode = .byTruncatingTail
    return label
  }
}
