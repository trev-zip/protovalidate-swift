internal import CEL
internal import ProtoWire

/// A protobuf message read from its encoding, as a CEL object.
///
/// Its fields are indexed in one pass when it is made, and a field's value is decoded only when it
/// is read. Fields read as CEL reads them: enums are ints, unset fields are their defaults, and the
/// well-known types are their CEL values (an unset wrapper is `null`).
struct MessageValue: ObjectValue {
  let pool: DescriptorPool
  let descriptor: MessageDescriptor
  let bytes: ArraySlice<UInt8>
  let index: FieldIndex

  init(pool: DescriptorPool, descriptor: MessageDescriptor, bytes: ArraySlice<UInt8>)
    throws(WireError)
  {
    self.pool = pool
    self.descriptor = descriptor
    self.bytes = bytes
    index = try FieldIndex(bytes)
  }

  /// An empty message of a type.
  init(empty descriptor: MessageDescriptor, pool: DescriptorPool) {
    self.pool = pool
    self.descriptor = descriptor
    bytes = []
    index = .empty
  }

  var celType: CELType { .object(descriptor.fullName) }

  func field(_ name: String) -> Value {
    guard let field = pool.fieldOrExtension(descriptor, name) else {
      return .error(EvalError("no such field '\(name)'"))
    }
    return value(of: field)
  }

  func isFieldSet(_ name: String) -> Value {
    guard let field = pool.fieldOrExtension(descriptor, name) else {
      return .error(EvalError("no such field '\(name)'"))
    }
    return .bool(has(field))
  }

  var isZeroValue: Bool {
    descriptor.fields.allSatisfy { !has($0) } && unknownFields.isEmpty
  }

  /// A field's value, or an error value if its encoding is malformed.
  func value(of field: FieldDescriptor) -> Value {
    do {
      return try read(field)
    } catch {
      return .error(EvalError(error.message))
    }
  }

  /// A field's value.
  func read(_ field: FieldDescriptor) throws(WireError) -> Value {
    try FieldDecoder(pool: pool).value(field, index.occurrences(of: field.number), in: bytes)
  }

  /// Whether a message has a field, as `has()` tests it: a repeated field with elements, a field
  /// that tracks presence on the wire, or one that does not with a value other than its zero. A
  /// field whose encoding is malformed is set.
  func has(_ field: FieldDescriptor) -> Bool {
    let occurrences = index.occurrences(of: field.number)
    if occurrences.isEmpty {
      return false
    }
    if field.hasPresence {
      return true
    }
    guard let value = try? FieldDecoder(pool: pool).value(field, occurrences, in: bytes) else {
      return true
    }
    return MessageValue.isSet(field, value)
  }

  /// Whether a message has a field, as ``has(_:)`` tests it, and the field's value, decoded once.
  func presenceAndValue(_ field: FieldDescriptor) throws(WireError) -> (has: Bool, value: Value) {
    let occurrences = index.occurrences(of: field.number)
    let value = try FieldDecoder(pool: pool).value(field, occurrences, in: bytes)
    if occurrences.isEmpty {
      return (false, value)
    }
    return (field.hasPresence || MessageValue.isSet(field, value), value)
  }

  /// Whether a field without presence on the wire is set: its value is not its zero.
  private static func isSet(_ field: FieldDescriptor, _ value: Value) -> Bool {
    field.isRepeated ? !value.isZeroValue : value != zeroValue(field.type)
  }

  /// The fields that the message's type does not declare, in wire order of their numbers.
  var unknownFields: [RawField] {
    index.entries.filter { descriptor.fieldsByNumber[$0.number] == nil }
  }

  /// Messages are equal if their fields are: set or unset alike where they track presence, and
  /// with equal values (NaN equals nothing), and their unknown fields are the same bytes.
  func isEqual(to other: any ObjectValue) -> Bool {
    guard let other = other as? MessageValue, other.descriptor.fullName == descriptor.fullName
    else {
      return false
    }
    let mine = unknownFields
    let theirs = other.unknownFields
    guard mine.count == theirs.count else { return false }
    for (a, b) in zip(mine, theirs)
    where a.number != b.number || a.wireType != b.wireType || bytes[a.range] != other.bytes[b.range]
    {
      return false
    }
    for field in descriptor.fields {
      let hasMine = has(field)
      let hasTheirs = other.has(field)
      if !hasMine && !hasTheirs {
        continue
      }
      if hasMine != hasTheirs && field.hasPresence {
        return false
      }
      guard let a = try? read(field), let b = try? other.read(field) else {
        // A field that cannot be decoded, such as an Any of a type the pool does not have,
        // compares by its bytes.
        let rawA = index.occurrences(of: field.number).map { bytes[$0.range] }
        let rawB = other.index.occurrences(of: field.number).map { other.bytes[$0.range] }
        if rawA != rawB { return false }
        continue
      }
      if !celEqual(a, b) {
        return false
      }
    }
    return true
  }
}

/// CEL equality of two values of the same field: as structural equality, but numbers of different
/// kinds compare by value, as an Any's or a JSON value's contents may differ in kind.
func celEqual(_ a: Value, _ b: Value) -> Bool {
  switch (a, b) {
  case (.int(let x), .uint(let y)): return x >= 0 && UInt64(x) == y
  case (.uint(let x), .int(let y)): return y >= 0 && UInt64(y) == x
  case (.int(let x), .double(let y)): return Double(x) == y
  case (.double(let x), .int(let y)): return x == Double(y)
  case (.uint(let x), .double(let y)): return Double(x) == y
  case (.double(let x), .uint(let y)): return x == Double(y)
  case (.list(let x), .list(let y)):
    guard x.count == y.count else { return false }
    for i in 0..<x.count where !celEqual(x.element(at: i), y.element(at: i)) {
      return false
    }
    return true
  case (.map(let x), .map(let y)):
    guard x.count == y.count else { return false }
    var equal = true
    x.forEachKey { key in
      guard let v = y.value(forKey: key), let u = x.value(forKey: key), celEqual(u, v) else {
        equal = false
        return false
      }
      return true
    }
    return equal
  default:
    return a == b
  }
}
