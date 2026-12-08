// The protobuf wire format, read: the fields of an encoded message in one pass, as ranges of its
// bytes, and the scalars they hold, decoded when they are read.

/// The wire type of a field, the low three bits of its tag.
public enum WireType: UInt8, Sendable {
  case varint = 0
  case fixed64 = 1
  case lengthDelimited = 2
  case startGroup = 3
  case endGroup = 4
  case fixed32 = 5
}

/// A malformed encoding.
public struct WireError: Error, Sendable, Equatable, CustomStringConvertible {
  /// What is wrong with it.
  public var message: String

  /// Creates an error.
  public init(_ message: String) {
    self.message = message
  }

  public var description: String { message }

  static let truncated = WireError("truncated message")
  static let varintTooLong = WireError("varint too long")
}

/// A field as it is on the wire: its number and wire type, and the range of the bytes of its
/// value. For a varint or fixed-width field, that is the value's bytes; for a length-delimited
/// field, its payload without the length; for a group, the fields between its start and end tags.
public struct RawField: Sendable, Equatable {
  /// The field number.
  public var number: Int32
  /// The wire type.
  public var wireType: WireType
  /// The range of the value's bytes, in the indices of the buffer the field was read from.
  public var range: Range<Int>

  /// Creates a field.
  public init(number: Int32, wireType: WireType, range: Range<Int>) {
    self.number = number
    self.wireType = wireType
    self.range = range
  }
}

/// A reader of the protobuf wire format over a slice of bytes, which it never copies.
public struct WireReader: Sendable {
  /// The bytes being read.
  public let bytes: ArraySlice<UInt8>
  /// The index of the next byte to read.
  public private(set) var position: Int

  /// Creates a reader of `bytes`, from its start.
  public init(_ bytes: ArraySlice<UInt8>) {
    self.bytes = bytes
    position = bytes.startIndex
  }

  /// Whether every byte has been read.
  public var isAtEnd: Bool { position >= bytes.endIndex }

  /// Reads a varint.
  public mutating func readVarint() throws(WireError) -> UInt64 {
    var result: UInt64 = 0
    var shift: UInt64 = 0
    while true {
      guard position < bytes.endIndex else { throw .truncated }
      let byte = bytes[position]
      position += 1
      if shift == 63 && byte > 1 {
        throw .varintTooLong
      }
      result |= UInt64(byte & 0x7f) << shift
      if byte < 0x80 {
        return result
      }
      shift += 7
    }
  }

  /// Reads `count` bytes' range, and moves past them.
  public mutating func take(_ count: Int) throws(WireError) -> Range<Int> {
    guard count >= 0, bytes.endIndex - position >= count else { throw .truncated }
    let start = position
    position += count
    return start..<position
  }

  /// Reads the next field, or returns `nil` at the end of the bytes. An end-group tag, which
  /// only a group's contents may hold, is an error here: ``skipGroup(number:)`` consumes it.
  public mutating func readField() throws(WireError) -> RawField? {
    guard !isAtEnd else { return nil }
    let tag = try readVarint()
    let number = tag >> 3
    guard number >= 1, number <= 536_870_911 else {
      throw WireError("invalid field number \(number)")
    }
    guard let wireType = WireType(rawValue: UInt8(tag & 7)) else {
      throw WireError("invalid wire type \(tag & 7)")
    }
    let range: Range<Int>
    switch wireType {
    case .varint:
      let start = position
      _ = try readVarint()
      range = start..<position
    case .fixed64:
      range = try take(8)
    case .fixed32:
      range = try take(4)
    case .lengthDelimited:
      let length = try readVarint()
      guard length <= UInt64(Int.max) else { throw .truncated }
      range = try take(Int(length))
    case .startGroup:
      range = try skipGroup(number: Int32(number))
    case .endGroup:
      throw WireError("unexpected end group tag")
    }
    return RawField(number: Int32(number), wireType: wireType, range: range)
  }

  /// Moves past a group's contents and its end tag, and returns the contents' range.
  ///
  /// The groups nested in it are tracked on a stack rather than skipped by recursion, so that
  /// however deeply groups nest, reading them does not overflow the call stack.
  mutating func skipGroup(number: Int32) throws(WireError) -> Range<Int> {
    let start = position
    var open: [UInt64] = [UInt64(number)]
    while true {
      guard !isAtEnd else { throw .truncated }
      let tagStart = position
      let tag = try readVarint()
      switch tag & 7 {
      case UInt64(WireType.endGroup.rawValue):
        guard tag >> 3 == open.removeLast() else {
          throw WireError("mismatched end group tag")
        }
        if open.isEmpty {
          return start..<tagStart
        }
      case UInt64(WireType.startGroup.rawValue):
        let nested = tag >> 3
        guard nested >= 1, nested <= 536_870_911 else {
          throw WireError("invalid field number \(nested)")
        }
        open.append(nested)
      default:
        // Not a group, so reading it does not come back here.
        position = tagStart
        _ = try readField()
      }
    }
  }

  /// Calls `body` with each field of `bytes`, in wire order.
  public static func forEachField(
    _ bytes: ArraySlice<UInt8>, _ body: (RawField) throws(WireError) -> Void
  ) throws(WireError) {
    var reader = WireReader(bytes)
    while let field = try reader.readField() {
      try body(field)
    }
  }

  /// The fields of `bytes`, in wire order.
  public static func fields(_ bytes: ArraySlice<UInt8>) throws(WireError) -> [RawField] {
    var fields: [RawField] = []
    try forEachField(bytes) { fields.append($0) }
    return fields
  }
}

// MARK: - Scalars

/// The scalar values of fields read from a buffer.
extension RawField {
  /// The field's varint, from `bytes`, the buffer it was read from.
  public func varint(in bytes: ArraySlice<UInt8>) throws(WireError) -> UInt64 {
    switch wireType {
    case .varint:
      var reader = WireReader(bytes[range])
      return try reader.readVarint()
    case .fixed64:
      return littleEndian64(bytes, range.lowerBound)
    case .fixed32:
      return UInt64(littleEndian32(bytes, range.lowerBound))
    default:
      throw WireError("wire type \(wireType.rawValue) where a number was expected")
    }
  }

  /// The field's 64 bits, for a fixed64 field.
  public func fixed64(in bytes: ArraySlice<UInt8>) throws(WireError) -> UInt64 {
    guard wireType == .fixed64 else {
      throw WireError("wire type \(wireType.rawValue) where fixed64 was expected")
    }
    return littleEndian64(bytes, range.lowerBound)
  }

  /// The field's 32 bits, for a fixed32 field.
  public func fixed32(in bytes: ArraySlice<UInt8>) throws(WireError) -> UInt32 {
    guard wireType == .fixed32 else {
      throw WireError("wire type \(wireType.rawValue) where fixed32 was expected")
    }
    return littleEndian32(bytes, range.lowerBound)
  }

  /// The field's payload, for a length-delimited field or a group.
  public func payload(in bytes: ArraySlice<UInt8>) throws(WireError) -> ArraySlice<UInt8> {
    guard wireType == .lengthDelimited || wireType == .startGroup else {
      throw WireError("wire type \(wireType.rawValue) where a length-delimited field was expected")
    }
    return bytes[range]
  }
}

func littleEndian64(_ bytes: ArraySlice<UInt8>, _ start: Int) -> UInt64 {
  var value: UInt64 = 0
  for i in 0..<8 {
    value |= UInt64(bytes[start + i]) << (8 * UInt64(i))
  }
  return value
}

func littleEndian32(_ bytes: ArraySlice<UInt8>, _ start: Int) -> UInt32 {
  var value: UInt32 = 0
  for i in 0..<4 {
    value |= UInt32(bytes[start + i]) << (8 * UInt32(i))
  }
  return value
}

/// ZigZag decoding, for sint32 and sint64.
@inlinable
public func zigZagDecode(_ value: UInt64) -> Int64 {
  Int64(bitPattern: (value >> 1) ^ (0 &- (value & 1)))
}
