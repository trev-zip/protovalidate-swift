// The protobuf wire format, written: just enough to encode violations, the conformance harness's
// responses and the messages CEL expressions build.

/// A writer of the protobuf wire format.
public struct WireWriter: Sendable {
  /// The bytes written so far.
  public private(set) var bytes: [UInt8] = []

  /// Creates an empty writer.
  public init() {}

  /// Writes a varint.
  public mutating func writeVarint(_ value: UInt64) {
    var value = value
    while value >= 0x80 {
      bytes.append(UInt8(truncatingIfNeeded: value) | 0x80)
      value >>= 7
    }
    bytes.append(UInt8(value))
  }

  /// Writes a field's tag.
  public mutating func writeTag(_ number: Int32, _ wireType: WireType) {
    writeVarint(UInt64(UInt32(bitPattern: number)) << 3 | UInt64(wireType.rawValue))
  }

  /// Writes a varint field.
  public mutating func writeVarintField(_ number: Int32, _ value: UInt64) {
    writeTag(number, .varint)
    writeVarint(value)
  }

  /// Writes an int32, int64 or enum field: negative values take ten bytes, as they do in every
  /// protobuf library.
  public mutating func writeIntField(_ number: Int32, _ value: Int64) {
    writeVarintField(number, UInt64(bitPattern: value))
  }

  /// Writes a bool field.
  public mutating func writeBoolField(_ number: Int32, _ value: Bool) {
    writeVarintField(number, value ? 1 : 0)
  }

  /// Writes a fixed64 or double field's bits.
  public mutating func writeFixed64Field(_ number: Int32, _ value: UInt64) {
    writeTag(number, .fixed64)
    for i in 0..<8 {
      bytes.append(UInt8(truncatingIfNeeded: value >> (8 * UInt64(i))))
    }
  }

  /// Writes a fixed32 or float field's bits.
  public mutating func writeFixed32Field(_ number: Int32, _ value: UInt32) {
    writeTag(number, .fixed32)
    for i in 0..<4 {
      bytes.append(UInt8(truncatingIfNeeded: value >> (8 * UInt32(i))))
    }
  }

  /// Writes a bytes field, or an embedded message's encoding.
  public mutating func writeBytesField<C: Collection>(_ number: Int32, _ value: C)
  where C.Element == UInt8 {
    writeTag(number, .lengthDelimited)
    writeVarint(UInt64(value.count))
    bytes.append(contentsOf: value)
  }

  /// Writes a string field.
  public mutating func writeStringField(_ number: Int32, _ value: String) {
    writeBytesField(number, value.utf8)
  }

  /// Writes a group: its start tag, the encoding of its fields and its end tag.
  public mutating func writeGroupField<C: Collection>(_ number: Int32, _ contents: C)
  where C.Element == UInt8 {
    writeTag(number, .startGroup)
    bytes.append(contentsOf: contents)
    writeTag(number, .endGroup)
  }

  /// Writes an embedded message field whose encoding `body` writes.
  public mutating func writeMessageField(_ number: Int32, _ body: (inout WireWriter) -> Void) {
    var nested = WireWriter()
    body(&nested)
    writeBytesField(number, nested.bytes)
  }
}

/// ZigZag encoding, for sint32 and sint64.
@inlinable
public func zigZagEncode(_ value: Int64) -> UInt64 {
  UInt64(bitPattern: (value << 1) ^ (value >> 63))
}
