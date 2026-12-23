// SPDX-License-Identifier: MIT

import NimbCore
import OrderedCollections

public struct GridsHierarchy: Sendable {
  public struct Node: Sendable {
    public var id: Grid.ID
    public var parent: Grid.ID
    public var children: OrderedSet<Grid.ID>

    public init(
      id: Grid.ID,
      parent: Grid.ID,
      children: OrderedSet<Grid.ID>,
    ) {
      self.id = id
      self.parent = parent
      self.children = children
    }
  }

  public var allNodes: [Grid.ID: Node] = [:]

  public init(
    allNodes: [Grid.ID: Node] = [:],
  ) {
    self.allNodes = allNodes
  }

  public mutating func removeNode(id: Grid.ID) {
    guard let node = allNodes.removeValue(forKey: id) else {
      return
    }
    allNodes[node.parent]?.children.remove(id)
  }

  public mutating func addNode(id: Grid.ID, parent: Grid.ID) {
    if var existing = allNodes[id] {
      if id != Grid.OuterID {
        allNodes[existing.parent]?.children.remove(id)
        existing.parent = parent
        allNodes[id] = existing
      }
    } else {
      allNodes[id] = .init(id: id, parent: parent, children: .init())
    }

    if id != Grid.OuterID {
      allNodes[parent]?.children.remove(id)
      allNodes[parent]?.children.append(id)
    }
  }
}
