// SPDX-License-Identifier: MIT

import AppKit
import NimbState

/// The progress of Neovim's tasks, a thin line below the title bar.
final class ProgressBarView: NSView {
  private static let slidingKey = "sliding"

  override var wantsUpdateLayer: Bool {
    true
  }

  var progress: State.Progress? = nil {
    didSet {
      guard progress != oldValue else {
        return
      }
      updateFill(isAnimated: oldValue != nil)
      NSAnimationContext.runAnimationGroup { context in
        context.duration = progress == nil ? 0.4 : 0.15
        animator().alphaValue = progress == nil ? 0 : 1
      }
      setAccessibilityElement(progress != nil)
      setAccessibilityValue(progress.flatMap { progress in
        if case let .fraction(fraction) = progress {
          fraction as NSNumber
        } else {
          nil
        }
      })
    }
  }

  private let fill = CALayer()

  init() {
    super.init(frame: .zero)
    wantsLayer = true
    layer!.masksToBounds = true
    fill.anchorPoint = .zero
    layer!.addSublayer(fill)
    alphaValue = 0
    setAccessibilityRole(.progressIndicator)
    setAccessibilityLabel("Neovim progress")
    setAccessibilityElement(false)
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("init(coder:) has not been implemented")
  }

  override func hitTest(_: NSPoint) -> NSView? {
    nil
  }

  override func updateLayer() {
    fill.backgroundColor = NSColor.controlAccentColor.cgColor
  }

  override func layout() {
    super.layout()
    updateFill(isAnimated: false)
  }

  private func updateFill(isAnimated: Bool) {
    let isSliding = progress == .indeterminate && !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    let fraction: CGFloat =
      switch progress {
      case let .fraction(fraction):
        fraction
      case .indeterminate:
        isSliding ? 0.3 : 1
      case nil:
        // Finished, it fills up while fading out.
        1
      }

    CATransaction.begin()
    CATransaction.setDisableActions(!isAnimated || isSliding)
    fill.frame = .init(x: 0, y: 0, width: bounds.width * fraction, height: bounds.height)
    CATransaction.commit()

    fill.removeAnimation(forKey: Self.slidingKey)
    if isSliding {
      let animation = CABasicAnimation(keyPath: "position.x")
      animation.fromValue = -fill.frame.width
      animation.toValue = bounds.width
      animation.duration = 1.2
      animation.repeatCount = .infinity
      animation.timingFunction = .init(name: .easeInEaseOut)
      animation.isRemovedOnCompletion = false
      fill.add(animation, forKey: Self.slidingKey)
    }
  }
}
