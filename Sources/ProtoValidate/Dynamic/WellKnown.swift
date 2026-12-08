internal import CEL
internal import ProtoWire

/// The well-known types that CEL has values of its own for.
enum WellKnown {
  static let any = "google.protobuf.Any"
  static let timestamp = "google.protobuf.Timestamp"
  static let duration = "google.protobuf.Duration"
  static let value = "google.protobuf.Value"
  static let `struct` = "google.protobuf.Struct"
  static let listValue = "google.protobuf.ListValue"
  static let nullValue = "google.protobuf.NullValue"

  static let boolValue = "google.protobuf.BoolValue"
  static let bytesValue = "google.protobuf.BytesValue"
  static let doubleValue = "google.protobuf.DoubleValue"
  static let floatValue = "google.protobuf.FloatValue"
  static let int32Value = "google.protobuf.Int32Value"
  static let int64Value = "google.protobuf.Int64Value"
  static let stringValue = "google.protobuf.StringValue"
  static let uint32Value = "google.protobuf.UInt32Value"
  static let uint64Value = "google.protobuf.UInt64Value"

  /// The wrappers, by full name, and the types they wrap.
  static let wrappers: [String: FieldType] = [
    boolValue: .bool, bytesValue: .bytes, doubleValue: .double, floatValue: .float,
    int32Value: .int32, int64Value: .int64, stringValue: .string, uint32Value: .uint32,
    uint64Value: .uint64,
  ]

  /// The type a wrapper wraps, by its full name.
  static func wrapperType(_ name: String) -> FieldType? {
    wrappers[name]
  }

  /// Whether a type is one that CEL has a value of its own for.
  static func isWellKnown(_ name: String) -> Bool {
    Kind(name) != nil
  }

  /// A type that CEL has a value of its own for.
  enum Kind: Sendable {
    case any, timestamp, duration, value, `struct`, listValue
    /// A wrapper of a scalar of this type.
    case wrapper(FieldType)

    /// The kind of the type named `name`, or `nil` if CEL has no value of its own for it.
    init?(_ name: String) {
      switch name {
      case WellKnown.any: self = .any
      case WellKnown.timestamp: self = .timestamp
      case WellKnown.duration: self = .duration
      case WellKnown.value: self = .value
      case WellKnown.struct: self = .struct
      case WellKnown.listValue: self = .listValue
      default:
        guard let wrapped = WellKnown.wrapperType(name) else { return nil }
        self = .wrapper(wrapped)
      }
    }
  }
}

extension WellKnown {
  /// The well-known types CEL has values of its own for, as google/protobuf's protos declare them,
  /// for a descriptor set that lacks their files: a message literal may build them all the same.
  static func builtInTypes() -> (messages: [MessageDescriptor], enums: [EnumDescriptor]) {
    func field(
      _ message: String, _ name: String, _ number: Int32, _ kind: FieldKind,
      repeated: Bool = false, oneof: Int? = nil
    ) -> FieldDescriptor {
      let type: FieldType
      let defaultValue: Value
      switch kind {
      case .scalar(let scalar):
        type = scalar
        defaultValue = zeroValue(scalar)
      case .enumeration:
        type = .enum
        defaultValue = .int(0)
      case .message, .map:
        type = .message
        defaultValue = .null
      }
      // The files are proto3: only message fields and oneof members track presence.
      return FieldDescriptor(
        name: name, fullName: nil, qualifiedName: "\(message).\(name)", number: number,
        type: type, kind: kind, isRepeated: repeated,
        hasPresence: !repeated && (type == .message || oneof != nil),
        validatesUTF8: type == .string, oneofIndex: oneof, options: [],
        defaultValue: defaultValue)
    }
    func message(
      _ name: String, _ fields: [FieldDescriptor], oneofs: [OneofDescriptor] = [],
      isMapEntry: Bool = false
    ) -> MessageDescriptor {
      MessageDescriptor(
        fullName: name, fields: fields, oneofs: oneofs, isMapEntry: isMapEntry, options: [])
    }

    var messages = [
      message(
        any, [field(any, "type_url", 1, .scalar(.string)), field(any, "value", 2, .scalar(.bytes))])
    ]
    for name in [timestamp, duration] {
      messages.append(
        message(
          name,
          [field(name, "seconds", 1, .scalar(.int64)), field(name, "nanos", 2, .scalar(.int32))]))
    }
    for (name, wrapped) in wrappers.sorted(by: { $0.key < $1.key }) {
      messages.append(message(name, [field(name, "value", 1, .scalar(wrapped))]))
    }

    let structType = `struct`
    let entry = "\(structType).FieldsEntry"
    let list = listValue
    let key = field(entry, "key", 1, .scalar(.string))
    let entryValue = field(entry, "value", 2, .message(value))
    messages.append(message(entry, [key, entryValue], isMapEntry: true))
    messages.append(
      message(
        structType,
        [field(structType, "fields", 1, .map(key: key, value: entryValue), repeated: true)]))
    let kinds = [
      field(value, "null_value", 1, .enumeration(nullValue), oneof: 0),
      field(value, "number_value", 2, .scalar(.double), oneof: 0),
      field(value, "string_value", 3, .scalar(.string), oneof: 0),
      field(value, "bool_value", 4, .scalar(.bool), oneof: 0),
      field(value, "struct_value", 5, .message(structType), oneof: 0),
      field(value, "list_value", 6, .message(list), oneof: 0),
    ]
    messages.append(
      message(
        value, kinds,
        oneofs: [
          OneofDescriptor(
            name: "kind", options: [], fieldNames: kinds.map(\.name), isSynthetic: false)
        ]))
    messages.append(message(list, [field(list, "values", 1, .message(value), repeated: true)]))

    let enums = [
      EnumDescriptor(fullName: nullValue, values: [("NULL_VALUE", 0)], isClosed: false)
    ]
    return (messages, enums)
  }
}

extension FieldDecoder {
  /// A well-known type's value.
  func wellKnownValue(_ kind: WellKnown.Kind, _ bytes: ArraySlice<UInt8>) throws(WireError)
    -> Value
  {
    switch kind {
    case .timestamp:
      // Nanos outside a second carry into the seconds, as Go's time.Unix carries them.
      let (seconds, nanos) = try secondsAndNanos(bytes)
      let nanosPerSecond: Int32 = 1_000_000_000
      var carry = Int64(nanos / nanosPerSecond)
      var nanosOfSecond = nanos % nanosPerSecond
      if nanosOfSecond < 0 {
        carry -= 1
        nanosOfSecond += nanosPerSecond
      }
      let (secondsSinceEpoch, overflow) = seconds.addingReportingOverflow(carry)
      if overflow {
        throw WireError("timestamp out of range")
      }
      return .timestamp(
        CELTimestamp(secondsSinceEpoch: secondsSinceEpoch, nanoseconds: nanosOfSecond))
    case .duration:
      let (seconds, nanos) = try secondsAndNanos(bytes)
      guard let duration = CELDuration(seconds: seconds, nanoseconds: Int64(nanos)) else {
        throw WireError("duration out of range")
      }
      return .duration(duration)
    case .value:
      return try jsonValue(bytes)
    case .struct:
      return try structValue(bytes)
    case .listValue:
      return try listValue(bytes)
    case .any:
      return try unpack(bytes)
    case .wrapper(let wrapped):
      let index = try FieldIndex(bytes)
      guard let last = index.occurrences(of: 1).last else { return zeroValue(wrapped) }
      // The wrappers are proto3, so StringValue's value must be valid UTF-8.
      let utf8Field = wrapped == .string ? "\(WellKnown.stringValue).value" : nil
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
