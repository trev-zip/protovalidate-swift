internal import CEL
internal import ProtoWire

/// The well-known types that CEL has values of its own for.
enum WellKnown {
  static let any = "google.protobuf.Any"
  static let timestamp = "google.protobuf.Timestamp"
  static let duration = "google.protobuf.Duration"

  /// The type a wrapper wraps, by its full name.
  static func wrapperType(_ name: String) -> FieldType? {
    switch name {
    case "google.protobuf.BoolValue": .bool
    case "google.protobuf.BytesValue": .bytes
    case "google.protobuf.DoubleValue": .double
    case "google.protobuf.FloatValue": .float
    case "google.protobuf.Int32Value": .int32
    case "google.protobuf.Int64Value": .int64
    case "google.protobuf.StringValue": .string
    case "google.protobuf.UInt32Value": .uint32
    case "google.protobuf.UInt64Value": .uint64
    default: nil
    }
  }

  /// Whether a type is one that CEL has a value of its own for.
  static func isWellKnown(_ name: String) -> Bool {
    switch name {
    case any, timestamp, duration, "google.protobuf.Value", "google.protobuf.Struct",
      "google.protobuf.ListValue":
      true
    default:
      wrapperType(name) != nil
    }
  }
}

extension FieldDecoder {
  /// A well-known type's value, or `nil` for other types.
  func wellKnownValue(_ type: String, _ bytes: ArraySlice<UInt8>) throws(WireError) -> Value? {
    switch type {
    case WellKnown.timestamp:
      let (seconds, nanos) = try secondsAndNanos(bytes)
      return .timestamp(CELTimestamp(secondsSinceEpoch: seconds, nanoseconds: nanos))
    case WellKnown.duration:
      let (seconds, nanos) = try secondsAndNanos(bytes)
      guard let duration = CELDuration(seconds: seconds, nanoseconds: Int64(nanos)) else {
        throw WireError("duration out of range")
      }
      return .duration(duration)
    case "google.protobuf.Value":
      return try jsonValue(bytes)
    case "google.protobuf.Struct":
      return try structValue(bytes)
    case "google.protobuf.ListValue":
      return try listValue(bytes)
    case WellKnown.any:
      return try unpack(bytes)
    default:
      guard let wrapped = WellKnown.wrapperType(type) else { return nil }
      let index = try FieldIndex(bytes)
      guard let last = index.occurrences(of: 1).last else { return zeroValue(wrapped) }
      // The wrappers are proto3, so StringValue's value must be valid UTF-8.
      let utf8Field = wrapped == .string ? "google.protobuf.StringValue.value" : nil
      return try scalar(wrapped, last, in: bytes, utf8Field: utf8Field)
    }
  }

  /// Timestamp and Duration: seconds 1, nanos 2.
  private func secondsAndNanos(_ bytes: ArraySlice<UInt8>) throws(WireError) -> (Int64, Int32) {
    let index = try FieldIndex(bytes)
    var seconds: Int64 = 0
    var nanos: Int32 = 0
    if let raw = index.occurrences(of: 1).last,
      case .int(let s) = try scalar(.int64, raw, in: bytes)
    {
      seconds = s
    }
    if let raw = index.occurrences(of: 2).last,
      case .int(let n) = try scalar(.int32, raw, in: bytes)
    {
      nanos = Int32(n)
    }
    return (seconds, nanos)
  }

  /// google.protobuf.Value: null_value 1, number_value 2, string_value 3, bool_value 4,
  /// struct_value 5, list_value 6. The kind is a oneof, so the last one set wins. struct.proto is
  /// proto3, so its strings must be valid UTF-8.
  private func jsonValue(_ bytes: ArraySlice<UInt8>) throws(WireError) -> Value {
    guard let last = try WireReader.fields(bytes).last else { return .null }
    switch last.number {
    case 1: return .null
    case 2: return try scalar(.double, last, in: bytes)
    case 3:
      return try scalar(.string, last, in: bytes, utf8Field: "google.protobuf.Value.string_value")
    case 4: return try scalar(.bool, last, in: bytes)
    case 5: return try structValue(try last.payload(in: bytes))
    case 6: return try listValue(try last.payload(in: bytes))
    default: return .null
    }
  }

  /// google.protobuf.Struct: fields 1 (map<string, Value>).
  private func structValue(_ bytes: ArraySlice<UInt8>) throws(WireError) -> Value {
    var map = OrderedMap()
    for entry in try FieldIndex(bytes).occurrences(of: 1) {
      let payload = try entry.payload(in: bytes)
      let fields = try FieldIndex(payload)
      var key = ""
      if let raw = fields.occurrences(of: 1).last,
        case .string(let k) = try scalar(
          .string, raw, in: payload, utf8Field: "google.protobuf.Struct.FieldsEntry.key")
      {
        key = k
      }
      var value: [UInt8] = []
      for raw in fields.occurrences(of: 2) {
        value.append(contentsOf: try raw.payload(in: payload))
      }
      map[.string(key)] = try jsonValue(value[...])
    }
    return .map(map)
  }

  /// google.protobuf.ListValue: values 1.
  private func listValue(_ bytes: ArraySlice<UInt8>) throws(WireError) -> Value {
    var values: [Value] = []
    for raw in try FieldIndex(bytes).occurrences(of: 1) {
      values.append(try jsonValue(try raw.payload(in: bytes)))
    }
    return .list(ArrayList(values))
  }

  /// google.protobuf.Any: type_url 1, value 2, unpacked to the message it holds.
  private func unpack(_ bytes: ArraySlice<UInt8>) throws(WireError) -> Value {
    let (url, value) = try AnyFields.read(bytes)
    let type =
      url.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? ""
    if pool.message(type) != nil || WellKnown.isWellKnown(type) {
      return try messageValue(type, value)
    }
    throw WireError("unknown type in google.protobuf.Any: \(url)")
  }
}

/// The fields of an encoded `google.protobuf.Any`.
enum AnyFields {
  /// Its type URL and value. any.proto is proto3, so the type URL must be valid UTF-8.
  static func read(_ bytes: ArraySlice<UInt8>) throws(WireError) -> (
    url: String, value: ArraySlice<UInt8>
  ) {
    let index = try FieldIndex(bytes)
    var url = ""
    if let raw = index.occurrences(of: 1).last {
      url = try decodeString(
        try raw.payload(in: bytes), utf8Field: "google.protobuf.Any.type_url")
    }
    let values = index.occurrences(of: 2)
    switch values.count {
    case 0:
      return (url, [])
    case 1:
      return (url, try values.first!.payload(in: bytes))
    default:
      var value: [UInt8] = []
      for raw in values {
        value.append(contentsOf: try raw.payload(in: bytes))
      }
      return (url, value[...])
    }
  }
}
