// SPDX-License-Identifier: MIT

import AppKit
import NimbNeovim
import Synchronization

/// Adds Neovim's help to what the search field of the Help menu finds.
final nonisolated class HelpSearch: NSObject, NSUserInterfaceItemSearching {
  private struct Search {
    var api: API? = nil
    var task: Task<Void, Never>? = nil
  }

  private let search = Mutex(Search())
  private let opened: @MainActor @Sendable (_ tag: String) -> Void

  init(opened: @escaping @MainActor @Sendable (_ tag: String) -> Void) {
    self.opened = opened
  }

  func setAPI(_ api: API) {
    search.withLock { $0.api = api }
  }

  func searchForItems(
    withSearch searchString: String,
    resultLimit: Int,
    matchedItemHandler handleMatchedItems: @escaping ([Any]) -> Void,
  ) {
    nonisolated(unsafe) let handleMatchedItems = handleMatchedItems
    search.withLock { search in
      search.task?.cancel()
      search.task = Task { [api = search.api] in
        let tags = await (try? api?.helpTags(matching: searchString, limit: resultLimit)) ?? []
        if !Task.isCancelled {
          handleMatchedItems(tags)
        }
      }
    }
  }

  func localizedTitles(forItem item: Any) -> [String] {
    [item as? String ?? ""]
  }

  func performAction(forItem item: Any) {
    guard let tag = item as? String else {
      return
    }
    Task { [opened] in
      await opened(tag)
    }
  }
}
