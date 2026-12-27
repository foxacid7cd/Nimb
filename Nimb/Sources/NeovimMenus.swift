// SPDX-License-Identifier: MIT

import AppKit
import NimbNeovim

/// The menus of :menu, in the menu bar next to Nimb's own.
final class NeovimMenus: NSObject, NSMenuItemValidation {
  private struct Item {
    let path: [String]
    let modes: Set<String>
  }

  /// The current ones, as menu_get() names them.
  var modes = Set<String>()

  private let run: ([String]) -> Void
  private var menus = [NimbMenu]()
  private var barItems = [NSMenuItem]()

  init(run: @escaping ([String]) -> Void) {
    self.run = run
  }

  func show(_ menus: [NimbMenu], in bar: NSMenu, before next: NSMenu?) {
    guard menus != self.menus else {
      return
    }
    self.menus = menus
    barItems.forEach(bar.removeItem)
    barItems = menus.map { makeItem($0, parentPath: []) }
    let index = bar.items.firstIndex { $0.submenu === next } ?? bar.items.count
    for (offset, item) in barItems.enumerated() {
      bar.insertItem(item, at: index + offset)
    }
  }

  func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
    guard let item = menuItem.representedObject as? Item else {
      return false
    }
    return !item.modes.isDisjoint(with: modes)
  }

  private func makeItem(_ menu: NimbMenu, parentPath: [String]) -> NSMenuItem {
    if menu.isSeparator {
      return .separator()
    }
    let path = parentPath + [menu.name]
    let item: NSMenuItem
    switch menu.content {
    case let .submenu(menus):
      item = NSMenuItem(title: menu.name, action: nil, keyEquivalent: "")
      let submenu = NSMenu(title: menu.name)
      submenu.items = menus.map { makeItem($0, parentPath: path) }
      item.submenu = submenu

    case let .item(modes):
      item = NSMenuItem(title: menu.name, action: #selector(handleItem), keyEquivalent: "")
      item.target = self
      item.representedObject = Item(path: path, modes: modes)
    }
    item.toolTip = menu.tip
    item.badge = menu.keys.map { .init(string: $0) }
    return item
  }

  @objc private func handleItem(_ sender: NSMenuItem) {
    if let item = sender.representedObject as? Item {
      run(item.path)
    }
  }
}
