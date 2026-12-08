internal import CEL

/// The message and enum types of a descriptor pool, for cel-swift's type checker and interpreter.
struct PoolTypeProvider: TypeProvider {
  let pool: DescriptorPool

  func enumValue(_ enumName: String) -> Value {
    if let value = enumConstant(enumName) {
      return value
    }
    return .error(EvalError("unknown enum name '\(enumName)'"))
  }

  func findIdent(_ identName: String) -> Value? {
    enumConstant(identName)
  }

  /// The value of an enum constant, `pkg.Enum.VALUE`, as an int.
  private func enumConstant(_ name: String) -> Value? {
    guard let dot = name.lastIndex(of: ".") else { return nil }
    let enumName = String(name[..<dot])
    let valueName = String(name[name.index(after: dot)...])
    guard let number = pool.enums[enumName]?.numbersByName[valueName] else { return nil }
    return .int(Int64(number))
  }

  func findStructType(_ structType: String) -> CELType? {
    guard let message = pool.message(structType), !message.isMapEntry else { return nil }
    return .type(.objectType(message.fullName))
  }

  func findStructFieldNames(_ structType: String) -> [String]? {
    pool.message(structType)?.fields.map(\.name)
  }

  func findStructFieldType(_ structType: String, fieldName: String) -> StructFieldType? {
    guard let message = pool.message(structType),
      let field = pool.fieldOrExtension(message, fieldName)
    else { return nil }
    return StructFieldType(
      name: fieldName, type: celType(of: field),
      isSet: { object in
        guard let message = object as? MessageValue else {
          return object.isFieldSet(fieldName) == .bool(true)
        }
        return message.has(field)
      },
      getFrom: { object in
        guard let message = object as? MessageValue else { return object.field(fieldName) }
        return message.value(of: field)
      })
  }

  func newValue(_ structType: String, fields: [String: Value]) -> Value {
    .error(EvalError("creating messages is not supported: \(structType)"))
  }
}

/// A field's CEL type: a list for a repeated field, a map for a map field, and the well-known
/// types as CEL has them.
func celType(of field: FieldDescriptor) -> CELType {
  switch field.kind {
  case .map(let key, let value):
    return .map(key: elementType(of: key), value: elementType(of: value))
  default:
    return field.isRepeated ? .list(elementType(of: field)) : elementType(of: field)
  }
}

/// The CEL type of a field's elements: of its value for a singular field.
func elementType(of field: FieldDescriptor) -> CELType {
  switch field.kind {
  case .message(let name): return .objectType(name)
  case .enumeration: return .int
  case .map: return celType(of: field)
  case .scalar(let type):
    switch type {
    case .double, .float: return .double
    case .uint32, .uint64, .fixed32, .fixed64: return .uint
    case .bool: return .bool
    case .string: return .string
    case .bytes: return .bytes
    default: return .int
    }
  }
}
