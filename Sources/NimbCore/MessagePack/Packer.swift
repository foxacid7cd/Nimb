// SPDX-License-Identifier: MIT

import Foundation

public final class Packer {
  private var bytes = [UInt8]()

  public init() { }

  public func pack(_ value: Value) -> Data {
    bytes.removeAll(keepingCapacity: true)
    write(value)
    return Data(bytes)
  }

  private func write(_ value: Value) {
    switch value {
    case let .cellRuns(runs):
      // Inbound only -- Neovim sends grid_line, nothing here ever replies with
      // one. Packed back to its wire shape anyway so the type stays honest.
      writeArrayHeader(runs.count)
      for run in runs {
        writeArrayHeader(run.repeatCount != nil ? 3 : run.highlightID != nil ? 2 : 1)
        writeString(run.text.string)
        if let highlightID = run.highlightID {
          writeInteger(highlightID)
        }
        if let repeatCount = run.repeatCount {
          writeInteger(repeatCount)
        }
      }

    case let .boolean(boolean):
      bytes.append(boolean ? 0xC3 : 0xC2)

    case let .integer(integer):
      writeInteger(integer)

    case let .string(string):
      writeString(string)

    case let .float(double):
      bytes.append(0xCB)
      writeBigEndian(double.bitPattern)

    case let .dictionary(dictionary):
      if dictionary.count < 16 {
        bytes.append(0x80 | UInt8(dictionary.count))
      } else if dictionary.count <= UInt16.max {
        bytes.append(0xDE)
        writeBigEndian(UInt16(dictionary.count))
      } else {
        bytes.append(0xDF)
        writeBigEndian(UInt32(dictionary.count))
      }
      for (key, value) in dictionary {
        write(key)
        write(value)
      }

    case let .array(array):
      writeArrayHeader(array.count)
      for element in array {
        write(element)
      }

    case let .ext(type, data):
      switch data.count {
      case 1: bytes.append(0xD4)

      case 2: bytes.append(0xD5)

      case 4: bytes.append(0xD6)

      case 8: bytes.append(0xD7)

      case 16: bytes.append(0xD8)

      case ...Int(UInt8.max):
        bytes.append(0xC7)
        bytes.append(UInt8(data.count))

      case ...Int(UInt16.max):
        bytes.append(0xC8)
        writeBigEndian(UInt16(data.count))

      default:
        bytes.append(0xC9)
        writeBigEndian(UInt32(data.count))
      }
      bytes.append(UInt8(bitPattern: type))
      bytes.append(contentsOf: data)

    case let .binary(data):
      if data.count <= UInt8.max {
        bytes.append(0xC4)
        bytes.append(UInt8(data.count))
      } else if data.count <= UInt16.max {
        bytes.append(0xC5)
        writeBigEndian(UInt16(data.count))
      } else {
        bytes.append(0xC6)
        writeBigEndian(UInt32(data.count))
      }
      bytes.append(contentsOf: data)

    case .nil:
      bytes.append(0xC0)
    }
  }

  /// The smallest encoding that holds the value, as msgpack-c chose.
  private func writeInteger(_ integer: Int) {
    if integer >= 0 {
      if integer < 0x80 {
        bytes.append(UInt8(integer))
      } else if integer <= UInt8.max {
        bytes.append(0xCC)
        bytes.append(UInt8(integer))
      } else if integer <= UInt16.max {
        bytes.append(0xCD)
        writeBigEndian(UInt16(integer))
      } else if integer <= UInt32.max {
        bytes.append(0xCE)
        writeBigEndian(UInt32(integer))
      } else {
        bytes.append(0xCF)
        writeBigEndian(UInt64(integer))
      }
    } else if integer >= -32 {
      bytes.append(UInt8(bitPattern: Int8(integer)))
    } else if integer >= Int8.min {
      bytes.append(0xD0)
      bytes.append(UInt8(bitPattern: Int8(integer)))
    } else if integer >= Int16.min {
      bytes.append(0xD1)
      writeBigEndian(Int16(integer))
    } else if integer >= Int32.min {
      bytes.append(0xD2)
      writeBigEndian(Int32(integer))
    } else {
      bytes.append(0xD3)
      writeBigEndian(Int64(integer))
    }
  }

  private func writeString(_ string: String) {
    let count = string.utf8.count
    if count < 32 {
      bytes.append(0xA0 | UInt8(count))
    } else if count <= UInt8.max {
      bytes.append(0xD9)
      bytes.append(UInt8(count))
    } else if count <= UInt16.max {
      bytes.append(0xDA)
      writeBigEndian(UInt16(count))
    } else {
      bytes.append(0xDB)
      writeBigEndian(UInt32(count))
    }
    bytes.append(contentsOf: string.utf8)
  }

  private func writeArrayHeader(_ count: Int) {
    if count < 16 {
      bytes.append(0x90 | UInt8(count))
    } else if count <= UInt16.max {
      bytes.append(0xDC)
      writeBigEndian(UInt16(count))
    } else {
      bytes.append(0xDD)
      writeBigEndian(UInt32(count))
    }
  }

  private func writeBigEndian(_ value: some FixedWidthInteger) {
    withUnsafeBytes(of: value.bigEndian) { bytes.append(contentsOf: $0) }
  }
}
