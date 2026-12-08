internal import ProtoWire

/// A rule a message broke, as `buf.validate.Violation` describes it: the field it applies to (none
/// for a rule on the message itself), the path of the rule within `buf.validate`'s rules, its ID,
/// a message saying what broke it, and, for a rule on a map field, whether it applies to the key
/// rather than the value.
public struct Violation: Sendable, Hashable, CustomStringConvertible {
  /// The path to the field that broke the rule, from the message that was validated.
  public var field: [FieldPathElement]
  /// The path to the rule in `buf.validate.FieldRules` (or `MessageRules`, ...).
  public var rule: [FieldPathElement]
  /// The rule's ID, such as `string.min_len`.
  public var ruleID: String
  /// What broke the rule.
  public var message: String
  /// Whether the rule applies to a map key rather than its value.
  public var forKey: Bool

  /// Creates a violation.
  public init(
    field: [FieldPathElement] = [], rule: [FieldPathElement] = [], ruleID: String, message: String,
    forKey: Bool = false
  ) {
    self.field = field
    self.rule = rule
    self.ruleID = ruleID
    self.message = message
    self.forKey = forKey
  }

  /// The field path as protovalidate prints it, such as `items[2].name`, then the message.
  public var description: String {
    let path = Violation.format(field)
    return path.isEmpty ? message : "\(path): \(message)"
  }

  /// A field path as protovalidate prints it: names joined by dots, with subscripts.
  static func format(_ path: [FieldPathElement]) -> String {
    var out = ""
    for element in path {
      if !out.isEmpty {
        out += "."
      }
      out += element.fieldName
      switch element.subscript {
      case nil: break
      case .index(let i): out += "[\(i)]"
      case .boolKey(let b): out += "[\(b)]"
      case .intKey(let i): out += "[\(i)]"
      case .uintKey(let u): out += "[\(u)]"
      case .stringKey(let s): out += "[\"\(s)\"]"
      }
    }
    return out
  }
}

/// A step of a field path: a field, with the index or key of a repeated or map field's item.
public struct FieldPathElement: Sendable, Hashable {
  /// The field's number; `nil` for a oneof.
  public var fieldNumber: Int32?
  /// The field's name, an extension's full name in brackets, or a oneof's name.
  public var fieldName: String
  /// The field's type; `nil` for a oneof.
  public var fieldType: FieldType?
  /// A map field's key type, with a key subscript.
  public var keyType: FieldType?
  /// A map field's value type, with a key subscript.
  public var valueType: FieldType?
  /// The index or key of an item of a repeated or map field.
  public var `subscript`: Subscript?

  /// An index or key.
  public enum Subscript: Sendable, Hashable {
    case index(UInt64)
    case boolKey(Bool)
    case intKey(Int64)
    case uintKey(UInt64)
    case stringKey(String)
  }

  /// Creates an element.
  public init(
    fieldNumber: Int32? = nil, fieldName: String, fieldType: FieldType? = nil,
    keyType: FieldType? = nil,
    valueType: FieldType? = nil, subscript: Subscript? = nil
  ) {
    self.fieldNumber = fieldNumber
    self.fieldName = fieldName
    self.fieldType = fieldType
    self.keyType = keyType
    self.valueType = valueType
    self.subscript = `subscript`
  }
}

// MARK: - Encoding

extension Violation {
  /// Violations encoded as a `buf.validate.Violations` message, for an error's details.
  public static func encode(_ violations: [Violation]) -> [UInt8] {
    var writer = WireWriter()
    for violation in violations {
      writer.writeMessageField(1) { violation.write(to: &$0) }
    }
    return writer.bytes
  }

  /// The violation encoded as a `buf.validate.Violation` message.
  public var encoded: [UInt8] {
    var writer = WireWriter()
    write(to: &writer)
    return writer.bytes
  }

  /// Violation: rule_id 2, message 3, for_key 4, field 5, rule 6.
  func write(to writer: inout WireWriter) {
    if !field.isEmpty {
      writer.writeMessageField(5) { FieldPathElement.write(field, to: &$0) }
    }
    if !rule.isEmpty {
      writer.writeMessageField(6) { FieldPathElement.write(rule, to: &$0) }
    }
    writer.writeStringField(2, ruleID)
    writer.writeStringField(3, message)
    if forKey {
      writer.writeBoolField(4, true)
    }
  }
}

extension FieldPathElement {
  /// FieldPath: elements 1.
  static func write(_ path: [FieldPathElement], to writer: inout WireWriter) {
    for element in path {
      writer.writeMessageField(1) { element.write(to: &$0) }
    }
  }

  /// FieldPathElement: field_number 1, field_name 2, field_type 3, key_type 4, value_type 5, and
  /// the subscript: index 6, bool_key 7, int_key 8, uint_key 9, string_key 10.
  func write(to writer: inout WireWriter) {
    if let fieldNumber {
      writer.writeIntField(1, Int64(fieldNumber))
    }
    writer.writeStringField(2, fieldName)
    if let fieldType {
      writer.writeIntField(3, Int64(fieldType.rawValue))
    }
    if let keyType {
      writer.writeIntField(4, Int64(keyType.rawValue))
    }
    if let valueType {
      writer.writeIntField(5, Int64(valueType.rawValue))
    }
    switch `subscript` {
    case nil: break
    case .index(let i): writer.writeVarintField(6, i)
    case .boolKey(let b): writer.writeBoolField(7, b)
    case .intKey(let i): writer.writeIntField(8, i)
    case .uintKey(let u): writer.writeVarintField(9, u)
    case .stringKey(let s): writer.writeStringField(10, s)
    }
  }
}
