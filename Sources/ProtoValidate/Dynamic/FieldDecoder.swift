internal import CEL
internal import ProtoWire

/// Decodes fields' values, as CEL values, from their occurrences on the wire.
struct FieldDecoder {
  let pool: DescriptorPool

  /// A field's value from its occurrences in `bytes`: a list for a repeated field, a map for a map
  /// field, the last occurrence of a scalar, the merge of a message's, and the field's default
  /// when it has none.
  func value(
    _ field: FieldDescriptor, _ occurrences: ArraySlice<RawField>, in bytes: ArraySlice<UInt8>
  )
    throws(WireError) -> Value
  {
    switch field.kind {
    case .map(let key, let value):
      var map = OrderedMap()
      for entry in occurrences {
        let payload = try entry.payload(in: bytes)
        let entryIndex = try FieldIndex(payload)
        let k = try self.value(key, entryIndex.occurrences(of: 1), in: payload)
        let v = try self.value(value, entryIndex.occurrences(of: 2), in: payload)
        guard let mapKey = MapKey(k) else {
          throw WireError("invalid map key")
        }
        // A key that appears again replaces the value it had.
        map[mapKey] = v
      }
      return .map(map)
    case .message(let type):
      guard let ref = field.messageRef else {
        throw WireError("unknown message type: \(type)")
      }
      if field.isRepeated {
        var values: [Value] = []
        values.reserveCapacity(occurrences.count)
        for occurrence in occurrences {
          values.append(try messageValue(ref, try occurrence.payload(in: bytes)))
        }
        return .list(ArrayList(values))
      }
      switch occurrences.count {
      case 0:
        return unsetMessage(ref)
      case 1:
        return try messageValue(ref, try occurrences.first!.payload(in: bytes))
      default:
        // A message that appears more than once is their merge, which is their concatenation.
        var merged: [UInt8] = []
        for occurrence in occurrences {
          merged.append(contentsOf: try occurrence.payload(in: bytes))
        }
        return try messageValue(ref, merged[...])
      }
    case .scalar(let type):
      return try scalarField(field, type, occurrences, in: bytes)
    case .enumeration:
      return try scalarField(field, .enum, occurrences, in: bytes)
    }
  }

  private func scalarField(
    _ field: FieldDescriptor, _ type: FieldType, _ occurrences: ArraySlice<RawField>,
    in bytes: ArraySlice<UInt8>
  ) throws(WireError) -> Value {
    let utf8Field = field.validatesUTF8 ? field.qualifiedName : nil
    if field.isRepeated {
      var values: [Value] = []
      for occurrence in occurrences {
        if occurrence.wireType == .lengthDelimited && type.isPackable {
          try packed(type, try occurrence.payload(in: bytes), into: &values)
        } else {
          values.append(try scalar(type, occurrence, in: bytes, utf8Field: utf8Field))
        }
      }
      return .list(ArrayList(values))
    }
    guard let last = occurrences.last else {
      return field.defaultValue
    }
    return try scalar(type, last, in: bytes, utf8Field: utf8Field)
  }

  /// The values of a packed repeated field's payload.
  private func packed(_ type: FieldType, _ payload: ArraySlice<UInt8>, into values: inout [Value])
    throws(WireError)
  {
    var reader = WireReader(payload)
    let wireType: WireType
    switch type {
    case .double, .fixed64, .sfixed64: wireType = .fixed64
    case .float, .fixed32, .sfixed32: wireType = .fixed32
    default: wireType = .varint
    }
    while !reader.isAtEnd {
      let start = reader.position
      switch wireType {
      case .fixed64:
        _ = try reader.take(8)
      case .fixed32:
        _ = try reader.take(4)
      default:
        _ = try reader.readVarint()
      }
      let raw = RawField(number: 0, wireType: wireType, range: start..<reader.position)
      values.append(try scalar(type, raw, in: payload))
    }
  }

  /// A scalar's value. A string is decoded strictly, failing on invalid UTF-8, when `utf8Field`
  /// names the field that must hold it, and with each invalid sequence replaced by U+FFFD otherwise,
  /// as protobuf reads proto2 strings.
  func scalar(
    _ type: FieldType, _ raw: RawField, in bytes: ArraySlice<UInt8>, utf8Field: String? = nil
  ) throws(WireError) -> Value {
    switch type {
    case .double:
      return .double(Double(bitPattern: try raw.fixed64(in: bytes)))
    case .float:
      return .double(Double(Float(bitPattern: try raw.fixed32(in: bytes))))
    case .int64:
      return .int(Int64(bitPattern: try varint(raw, bytes)))
    case .uint64:
      return .uint(try varint(raw, bytes))
    case .int32, .enum:
      return .int(Int64(Int32(truncatingIfNeeded: try varint(raw, bytes))))
    case .uint32:
      return .uint(UInt64(UInt32(truncatingIfNeeded: try varint(raw, bytes))))
    case .sint32:
      let v = UInt32(truncatingIfNeeded: try varint(raw, bytes))
      return .int(Int64(Int32(bitPattern: (v >> 1) ^ (0 &- (v & 1)))))
    case .sint64:
      return .int(zigZagDecode(try varint(raw, bytes)))
    case .fixed64:
      return .uint(try raw.fixed64(in: bytes))
    case .fixed32:
      return .uint(UInt64(try raw.fixed32(in: bytes)))
    case .sfixed64:
      return .int(Int64(bitPattern: try raw.fixed64(in: bytes)))
    case .sfixed32:
      return .int(Int64(Int32(bitPattern: try raw.fixed32(in: bytes))))
    case .bool:
      return .bool(try varint(raw, bytes) != 0)
    case .string:
      return .string(try decodeString(try raw.payload(in: bytes), utf8Field: utf8Field))
    case .bytes:
      return .bytes(Array(try raw.payload(in: bytes)))
    case .group, .message:
      throw WireError("a message where a scalar was expected")
    }
  }

  private func varint(_ raw: RawField, _ bytes: ArraySlice<UInt8>) throws(WireError) -> UInt64 {
    guard raw.wireType == .varint else {
      throw WireError("wire type \(raw.wireType.rawValue) where a varint was expected")
    }
    return try raw.varint(in: bytes)
  }

  // MARK: Messages

  /// A message's encoding as a value: its well-known value, or the message.
  func messageValue(_ type: String, _ bytes: ArraySlice<UInt8>) throws(WireError) -> Value {
    if let kind = WellKnown.Kind(type) {
      return try wellKnownValue(kind, bytes)
    }
    guard let descriptor = pool.message(type) else {
      throw WireError("unknown message type: \(type)")
    }
    return .object(try MessageValue(pool: pool, descriptor: descriptor, bytes: bytes))
  }

  /// A message's encoding as a value, of a type resolved by its field.
  func messageValue(_ ref: MessageRef, _ bytes: ArraySlice<UInt8>) throws(WireError) -> Value {
    switch ref {
    case .wellKnown(let kind):
      return try wellKnownValue(kind, bytes)
    case .message(let index):
      return .object(
        try MessageValue(pool: pool, descriptor: pool.messageList[index], bytes: bytes))
    }
  }

  /// The value of an unset message field.
  func unsetMessage(_ type: String) -> Value {
    if let kind = WellKnown.Kind(type) {
      return unsetMessage(.wellKnown(kind))
    }
    guard let descriptor = pool.message(type) else { return .null }
    return .object(MessageValue(empty: descriptor, pool: pool))
  }

  /// The value of an unset message field, of a type resolved by the field.
  func unsetMessage(_ ref: MessageRef) -> Value {
    switch ref {
    case .wellKnown(.timestamp): .timestamp(CELTimestamp(secondsSinceEpoch: 0))
    case .wellKnown(.duration): .duration(CELDuration(nanoseconds: 0))
    case .wellKnown(.value), .wellKnown(.any), .wellKnown(.wrapper): .null
    case .wellKnown(.struct): .map(OrderedMap())
    case .wellKnown(.listValue): .list(ArrayList())
    case .message(let index): .object(MessageValue(empty: pool.messageList[index], pool: pool))
    }
  }
}

/// The text of a string's bytes: decoded strictly, failing on invalid UTF-8, when `utf8Field` names
/// the field that must hold valid UTF-8, and with each invalid sequence replaced by U+FFFD otherwise.
func decodeString(_ bytes: ArraySlice<UInt8>, utf8Field: String?) throws(WireError) -> String {
  // Decoded from the contiguous bytes, which String specializes, and valid if no sequence was
  // replaced, which would change the bytes.
  let (text, valid) = bytes.withUnsafeBufferPointer { buffer in
    var text = String(decoding: buffer, as: UTF8.self)
    return (text, utf8Field == nil || text.withUTF8 { $0.elementsEqual(buffer) })
  }
  guard valid else {
    throw invalidUTF8(utf8Field ?? "")
  }
  return text
}
