// SPDX-License-Identifier: MIT

public func dumped(_ value: some Any, maxDepth: Int = .max) -> String {
  var string = ""
  dump(value, to: &string, maxDepth: maxDepth)
  return string
}
