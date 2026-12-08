internal import ProtoWire

/// The fields of an encoded message, read in one pass, for reading descriptors and rules by
/// field number.
struct WireFields: Sendable {
  let bytes: ArraySlice<UInt8>
  let fields: [RawField]

  init(_ bytes: ArraySlice<UInt8>) throws(WireError) {
    self.bytes = bytes
    fields = try WireReader.fields(bytes)
  }

  /// Whether the field `number` appears.
  func has(_ number: Int32) -> Bool {
    fields.contains { $0.number == number }
  }

  /// The payloads of every occurrence of the length-delimited field `number`.
  func repeatedBytes(_ number: Int32) throws(WireError) -> [ArraySlice<UInt8>] {
    var result: [ArraySlice<UInt8>] = []
    for field in fields where field.number == number {
      result.append(try field.payload(in: bytes))
    }
    return result
  }

  /// The payload of the length-delimited field `number`: every occurrence's, concatenated, as an
  /// embedded message that appears more than once is their merge.
  func message(_ number: Int32) throws(WireError) -> ArraySlice<UInt8>? {
    let parts = try repeatedBytes(number)
    switch parts.count {
    case 0: return nil
    case 1: return parts[0]
    default: return ArraySlice(parts.joined())
    }
  }

  /// The last occurrence of the string field `number`.
  func string(_ number: Int32) throws(WireError) -> String? {
    guard let field = fields.last(where: { $0.number == number }) else { return nil }
    return String(decoding: try field.payload(in: bytes), as: UTF8.self)
  }

  /// The last occurrence of the varint field `number`.
  func varint(_ number: Int32) throws(WireError) -> UInt64? {
    guard let field = fields.last(where: { $0.number == number }) else { return nil }
    return try field.varint(in: bytes)
  }

  /// The last occurrence of the bool field `number`.
  func bool(_ number: Int32) throws(WireError) -> Bool? {
    try varint(number).map { $0 != 0 }
  }

  /// The last occurrence of the int32 field `number`.
  func int32(_ number: Int32) throws(WireError) -> Int32? {
    try varint(number).map { Int32(truncatingIfNeeded: $0) }
  }
}
