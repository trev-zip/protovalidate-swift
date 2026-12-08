/// The type of a protobuf field, numbered as `google.protobuf.FieldDescriptorProto.Type` numbers
/// it, which violations' field paths report.
public enum FieldType: Int32, Sendable, Hashable, CaseIterable {
  case double = 1
  case float = 2
  case int64 = 3
  case uint64 = 4
  case int32 = 5
  case fixed64 = 6
  case fixed32 = 7
  case bool = 8
  case string = 9
  case group = 10
  case message = 11
  case bytes = 12
  case uint32 = 13
  case `enum` = 14
  case sfixed32 = 15
  case sfixed64 = 16
  case sint32 = 17
  case sint64 = 18
}

extension FieldType {
  /// The name `buf.validate.FieldRules` gives the rules of a scalar of this type, such as
  /// `int32`; `nil` for groups and messages.
  var rulesName: String? {
    switch self {
    case .double: "double"
    case .float: "float"
    case .int64: "int64"
    case .uint64: "uint64"
    case .int32: "int32"
    case .fixed64: "fixed64"
    case .fixed32: "fixed32"
    case .bool: "bool"
    case .string: "string"
    case .bytes: "bytes"
    case .uint32: "uint32"
    case .enum: "enum"
    case .sfixed32: "sfixed32"
    case .sfixed64: "sfixed64"
    case .sint32: "sint32"
    case .sint64: "sint64"
    case .group, .message: nil
    }
  }

  /// Whether a repeated field of this type may be packed.
  var isPackable: Bool {
    switch self {
    case .string, .bytes, .group, .message: false
    default: true
    }
  }
}
