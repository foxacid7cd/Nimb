// SPDX-License-Identifier: MIT

import Foundation

public enum Value: Sendable, Hashable, ExpressibleByStringLiteral,
                   ExpressibleByBooleanLiteral,
                   ExpressibleByNilLiteral,
                   ExpressibleByDictionaryLiteral
{
  case integer(Int)
  case float(Double)
  case boolean(Bool)
  case string(String)
  case array([Value])
  case dictionary([Value: Value])
  case binary(Data)
  case ext(type: Int8, data: Data)
  /// A grid_line cell payload, decoded straight off the wire rather than into a
  /// tree of Values, since it is the bulk of what Neovim sends. Inbound only.
  case cellRuns([RawCellRun])
  case `nil`

  public init(stringLiteral: String) {
    self = .string(stringLiteral)
  }

  public init(booleanLiteral value: Bool) {
    self = .boolean(value)
  }

  public init(nilLiteral: ()) {
    self = .nil
  }

  public init(dictionaryLiteral elements: (Value, Value)...) {
    var dictionary = [Value: Value](minimumCapacity: elements.count)
    for (key, value) in elements {
      dictionary[key] = value
    }
    self = .dictionary(dictionary)
  }
}

/// One run of identical cells as Neovim sends it: text, the highlight it
/// switches to, and how many columns it covers.
public struct RawCellRun: Sendable, Hashable {
  public enum Text: Sendable, Hashable {
    /// The value of the text's only scalar, or 0 for empty text.
    case scalar(UInt32)
    case cluster(String)

    public var string: String {
      switch self {
      case let .scalar(value):
        value == 0 ? "" : Unicode.Scalar(value).map(String.init) ?? ""
      case let .cluster(string):
        string
      }
    }

    public init(_ string: String) {
      var scalars = string.unicodeScalars.makeIterator()
      guard let first = scalars.next() else {
        self = .scalar(0)
        return
      }
      self = scalars.next() == nil ? .scalar(first.value) : .cluster(string)
    }
  }

  public var text: Text
  public var highlightID: Int? = nil
  public var repeatCount: Int? = nil

  public init(text: Text, highlightID: Int? = nil, repeatCount: Int? = nil) {
    self.text = text
    self.highlightID = highlightID
    self.repeatCount = repeatCount
  }

  public init(text: String, highlightID: Int? = nil, repeatCount: Int? = nil) {
    self.init(text: Text(text), highlightID: highlightID, repeatCount: repeatCount)
  }
}

/// The `data` parameter of a grid_line event. Accepts both the fast-path and
/// the generic representation, so the generated decoder keeps working.
public struct RawCellRuns: Sendable, Hashable {
  public var runs: [RawCellRun]

  public init(
    runs: [RawCellRun],
  ) {
    self.runs = runs
  }

  public init?(_ value: Value) {
    switch value {
    case let .cellRuns(runs):
      self.runs = runs

    case let .array(values):
      var runs = [RawCellRun]()
      runs.reserveCapacity(values.count)
      for value in values {
        guard
          case let .array(fields) = value,
          (1 ... 3).contains(fields.count),
          case let .string(text) = fields[0]
        else {
          return nil
        }
        var highlightID: Int?
        var repeatCount: Int?
        if fields.count > 1 {
          guard case let .integer(value) = fields[1] else {
            return nil
          }
          highlightID = value
        }
        if fields.count > 2 {
          guard case let .integer(value) = fields[2] else {
            return nil
          }
          repeatCount = value
        }
        runs.append(.init(text: text, highlightID: highlightID, repeatCount: repeatCount))
      }
      self.runs = runs

    default:
      return nil
    }
  }
}

public extension Value {
  /// Decodes a homogeneous array, failing as a whole if any element does, for
  /// the `ArrayOf(...)` parameters the API metadata describes.
  static func decodeArray<Element>(
    _ value: Value,
    _ decodeElement: (Value) -> Element?,
  )
    -> [Element]?
  {
    guard case let .array(values) = value else {
      return nil
    }
    var result = [Element]()
    result.reserveCapacity(values.count)
    for value in values {
      guard let element = decodeElement(value) else {
        return nil
      }
      result.append(element)
    }
    return result
  }
}

/// Optional accessors for the payload of each case, replacing @CasePathable.
/// The `.string` subscript form is gone.
public extension Value {
  var integer: Int? {
    if case let .integer(value) = self {
      value
    } else {
      nil
    }
  }

  var float: Double? {
    if case let .float(value) = self {
      value
    } else {
      nil
    }
  }

  var boolean: Bool? {
    if case let .boolean(value) = self {
      value
    } else {
      nil
    }
  }

  var string: String? {
    if case let .string(value) = self {
      value
    } else {
      nil
    }
  }

  var array: [Value]? {
    if case let .array(value) = self {
      value
    } else {
      nil
    }
  }

  var dictionary: [Value: Value]? {
    if case let .dictionary(value) = self {
      value
    } else {
      nil
    }
  }

  var binary: Data? {
    if case let .binary(value) = self {
      value
    } else {
      nil
    }
  }

  var ext: (type: Int8, data: Data)? {
    if case let .ext(type, data) = self {
      (type: type, data: data)
    } else {
      nil
    }
  }

  /// Not named `nil`, which is not a valid property name.
  var isNil: Bool {
    if case .nil = self {
      true
    } else {
      false
    }
  }
}
