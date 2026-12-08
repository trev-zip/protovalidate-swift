internal import CEL
internal import ProtoWire

/// Builds the messages of CEL message literals, such as `google.protobuf.Duration{seconds: 5}`.
///
/// A literal's fields are encoded, and the encoding is read back as a field of its type reads, so
/// that a built message compares with read ones and a well-known type is its CEL value.
struct MessageBuilder {
  let pool: DescriptorPool

  /// The message of the type `type` with `fields` set, or an error value.
  func build(_ type: String, _ fields: [String: Value]) -> Value {
    guard let descriptor = pool.message(type), !descriptor.isMapEntry else {
      return .error(EvalError("unknown type '\(type)'"))
    }
    let bytes: [UInt8]
    do {
      bytes = try encode(descriptor, fields)
    } catch {
      return .error(EvalError(error.message))
    }
    do {
      return try FieldDecoder(pool: pool).messageValue(type, bytes[...])
    } catch {
      return .error(EvalError(error.message))
    }
  }

  /// The encoding of a message with `fields` set, in field number order.
  private func encode(_ descriptor: MessageDescriptor, _ fields: [String: Value])
    throws(BuildError) -> [UInt8]
  {
    var set: [(field: FieldDescriptor, value: Value)] = []
    for (name, value) in fields {
      guard let field = pool.fieldOrExtension(descriptor, name) else {
        throw BuildError("no such field '\(name)'")
      }
      // null leaves a singular message field unset, except a Value, which holds it.
      if case .null = value, !field.isRepeated, let type = field.messageType,
        type != WellKnown.value
      {
        continue
      }
      set.append((field, value))
    }
    set.sort { $0.field.number < $1.field.number }
    // The fields of a literal are unordered, so which of a oneof's fields would replace the
    // others is unknown.
    var oneofs: [Int: String] = [:]
    for (field, _) in set {
      guard let index = field.oneofIndex, field.fullName == nil else { continue }
      if let other = oneofs[index] {
        throw BuildError(
          "fields '\(other)' and '\(field.name)' of oneof '\(descriptor.oneofs[index].name)' are both set"
        )
      }
      oneofs[index] = field.name
    }
    var writer = WireWriter()
    for (field, value) in set {
      try write(field, value, into: &writer)
    }
    return writer.bytes
  }

  /// Writes a field's value: a list for a repeated field, a map for a map field.
  private func write(_ field: FieldDescriptor, _ value: Value, into writer: inout WireWriter)
    throws(BuildError)
  {
    switch field.kind {
    case .map(let keyField, let valueField):
      guard case .map(let map) = value else { throw mismatch(field.qualifiedName, value) }
      for key in map.keys {
        var entry = WireWriter()
        try writeElement(keyField, key.value, of: field, into: &entry)
        try writeElement(valueField, map.value(forKey: key) ?? .null, of: field, into: &entry)
        writer.writeBytesField(field.number, entry.bytes)
      }
    default:
      if field.isRepeated {
        guard case .list(let list) = value else { throw mismatch(field.qualifiedName, value) }
        for element in list.elements {
          try writeElement(field, element, of: field, into: &writer)
        }
      } else {
        try writeElement(field, value, of: field, into: &writer)
      }
    }
  }

  /// Writes one value of `field`, a repeated field's element or a map entry's key or value, or a
  /// singular field's value; `container` is the field it is in, for errors.
  private func writeElement(
    _ field: FieldDescriptor, _ value: Value, of container: FieldDescriptor,
    into writer: inout WireWriter
  ) throws(BuildError) {
    let name = container.qualifiedName
    switch field.kind {
    case .message(let type):
      guard let bytes = try messageBytes(type, value, field: name) else {
        throw BuildError("field \(name) cannot hold null")
      }
      if field.type == .group {
        writer.writeGroupField(field.number, bytes)
      } else {
        writer.writeBytesField(field.number, bytes)
      }
    case .scalar(let type):
      try writeScalar(type, value, number: field.number, field: name, into: &writer)
    case .enumeration:
      try writeScalar(.enum, value, number: field.number, field: name, into: &writer)
    case .map:
      throw mismatch(name, value)
    }
  }

  /// Writes a scalar, which must be of the CEL type of the field's type and in its range.
  private func writeScalar(
    _ type: FieldType, _ value: Value, number: Int32, field: String, into writer: inout WireWriter
  ) throws(BuildError) {
    switch (type, value) {
    case (.double, .double(let v)):
      writer.writeFixed64Field(number, v.bitPattern)
    case (.float, .double(let v)):
      writer.writeFixed32Field(number, Float(v).bitPattern)
    case (.int64, .int(let v)):
      writer.writeIntField(number, v)
    case (.sint64, .int(let v)):
      writer.writeVarintField(number, zigZagEncode(v))
    case (.sfixed64, .int(let v)):
      writer.writeFixed64Field(number, UInt64(bitPattern: v))
    case (.int32, .int(let v)), (.enum, .int(let v)):
      writer.writeIntField(number, Int64(try int32(v, field)))
    case (.sint32, .int(let v)):
      writer.writeVarintField(number, zigZagEncode(Int64(try int32(v, field))))
    case (.sfixed32, .int(let v)):
      writer.writeFixed32Field(number, UInt32(bitPattern: try int32(v, field)))
    case (.uint64, .uint(let v)):
      writer.writeVarintField(number, v)
    case (.fixed64, .uint(let v)):
      writer.writeFixed64Field(number, v)
    case (.uint32, .uint(let v)):
      writer.writeVarintField(number, UInt64(try uint32(v, field)))
    case (.fixed32, .uint(let v)):
      writer.writeFixed32Field(number, try uint32(v, field))
    case (.bool, .bool(let v)):
      writer.writeBoolField(number, v)
    case (.string, .string(let v)):
      writer.writeStringField(number, v)
    case (.bytes, .bytes(let v)):
      writer.writeBytesField(number, v)
    default:
      throw mismatch(field, value)
    }
  }

  private func int32(_ value: Int64, _ field: String) throws(BuildError) -> Int32 {
    guard let v = Int32(exactly: value) else {
      throw BuildError("value \(value) is out of range for field \(field)")
    }
    return v
  }

  private func uint32(_ value: UInt64, _ field: String) throws(BuildError) -> UInt32 {
    guard let v = UInt32(exactly: value) else {
      throw BuildError("value \(value) is out of range for field \(field)")
    }
    return v
  }

  // MARK: Messages

  /// The encoding of a value of a message field of the type `type`, or `nil` for `null`, which
  /// leaves a singular field unset. A well-known type is given as its CEL value, as it reads.
  private func messageBytes(_ type: String, _ value: Value, field: String) throws(BuildError)
    -> [UInt8]?
  {
    switch (type, value) {
    case (WellKnown.value, _):
      return try jsonValue(value, field: field)
    case (_, .null):
      return nil
    case (WellKnown.duration, .duration(let d)):
      let nanosPerSecond: Int64 = 1_000_000_000
      return secondsAndNanos(d.nanoseconds / nanosPerSecond, d.nanoseconds % nanosPerSecond)
    case (WellKnown.timestamp, .timestamp(let t)):
      return secondsAndNanos(t.secondsSinceEpoch, Int64(t.nanoseconds))
    case (WellKnown.any, _):
      let (packedType, bytes) = try pack(value, field: field)
      var writer = WireWriter()
      writer.writeStringField(1, "type.googleapis.com/\(packedType)")
      writer.writeBytesField(2, bytes)
      return writer.bytes
    case (WellKnown.struct, .map(let map)):
      return try structValue(map, field: field)
    case (WellKnown.listValue, .list(let list)):
      return try listValue(list, field: field)
    default:
      if let wrapped = WellKnown.wrapperType(type) {
        var writer = WireWriter()
        try writeScalar(wrapped, value, number: 1, field: field, into: &writer)
        return writer.bytes
      }
      guard case .object(let object) = value, let message = object as? MessageValue,
        message.descriptor.fullName == type
      else {
        throw mismatch(field, value)
      }
      return Array(message.bytes)
    }
  }

  /// Timestamp and Duration: seconds 1, nanos 2.
  private func secondsAndNanos(_ seconds: Int64, _ nanos: Int64) -> [UInt8] {
    var writer = WireWriter()
    if seconds != 0 {
      writer.writeIntField(1, seconds)
    }
    if nanos != 0 {
      writer.writeIntField(2, nanos)
    }
    return writer.bytes
  }

  /// A value as a `google.protobuf.Any` holds it: the type it is packed as, and its encoding.
  private func pack(_ value: Value, field: String) throws(BuildError) -> (String, [UInt8]) {
    let type: String
    switch value {
    case .object(let object):
      guard let message = object as? MessageValue else { throw mismatch(field, value) }
      return (message.descriptor.fullName, Array(message.bytes))
    case .bool: type = WellKnown.boolValue
    case .int: type = WellKnown.int64Value
    case .uint: type = WellKnown.uint64Value
    case .double: type = WellKnown.doubleValue
    case .string: type = WellKnown.stringValue
    case .bytes: type = WellKnown.bytesValue
    case .duration: type = WellKnown.duration
    case .timestamp: type = WellKnown.timestamp
    case .null: type = WellKnown.value
    case .list: type = WellKnown.listValue
    case .map: type = WellKnown.struct
    default: throw mismatch(field, value)
    }
    return (type, try messageBytes(type, value, field: field) ?? [])
  }

  /// google.protobuf.Value: null_value 1, number_value 2, string_value 3, bool_value 4,
  /// struct_value 5, list_value 6. An integer beyond the doubles' exact range is a string, as
  /// cel-go converts it.
  private func jsonValue(_ value: Value, field: String) throws(BuildError) -> [UInt8] {
    let maxExact: Int64 = 1 << 53 - 1
    var writer = WireWriter()
    switch value {
    case .null:
      writer.writeVarintField(1, 0)
    case .double(let v):
      writer.writeFixed64Field(2, v.bitPattern)
    case .int(let v):
      if (-maxExact...maxExact).contains(v) {
        writer.writeFixed64Field(2, Double(v).bitPattern)
      } else {
        writer.writeStringField(3, String(v))
      }
    case .uint(let v):
      if v <= UInt64(maxExact) {
        writer.writeFixed64Field(2, Double(v).bitPattern)
      } else {
        writer.writeStringField(3, String(v))
      }
    case .string(let v):
      writer.writeStringField(3, v)
    case .bool(let v):
      writer.writeBoolField(4, v)
    case .map(let map):
      writer.writeBytesField(5, try structValue(map, field: field))
    case .list(let list):
      writer.writeBytesField(6, try listValue(list, field: field))
    default:
      throw mismatch(field, value)
    }
    return writer.bytes
  }

  /// google.protobuf.Struct: fields 1 (map<string, Value>).
  private func structValue(_ map: any MapValue, field: String) throws(BuildError) -> [UInt8] {
    var writer = WireWriter()
    for key in map.keys {
      guard case .string(let name) = key else {
        throw BuildError("field \(field) cannot hold a map with a key of type \(key.value.celType)")
      }
      let value = try jsonValue(map.value(forKey: key) ?? .null, field: field)
      writer.writeMessageField(1) { entry in
        entry.writeStringField(1, name)
        entry.writeBytesField(2, value)
      }
    }
    return writer.bytes
  }

  /// google.protobuf.ListValue: values 1.
  private func listValue(_ list: any ListValue, field: String) throws(BuildError) -> [UInt8] {
    var writer = WireWriter()
    for element in list.elements {
      writer.writeBytesField(1, try jsonValue(element, field: field))
    }
    return writer.bytes
  }

  private func mismatch(_ field: String, _ value: Value) -> BuildError {
    BuildError("field \(field) cannot hold a value of type \(value.celType)")
  }
}

/// A message literal that cannot be built.
struct BuildError: Error {
  let message: String

  init(_ message: String) {
    self.message = message
  }
}
