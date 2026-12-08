internal import CEL
internal import ProtoWire

/// The message and enum types of a `FileDescriptorSet`, decoded by hand so that no protobuf library
/// is needed.
///
/// Each field's features are resolved as protoc resolves them, whether its file is proto2, proto3
/// or an edition: whether it tracks presence and whether a message field is delimited (a group).
/// Options are kept as their encoded bytes, with any extensions on them, for the rules to be read
/// from.
final class DescriptorPool: Sendable {
  let messages: [String: MessageDescriptor]
  /// The set's message types, which message fields refer to by index (``MessageRef/message(_:)``).
  let messageList: [MessageDescriptor]
  let enums: [String: EnumDescriptor]
  /// Extensions by the full name of the message they extend.
  let extensions: [String: [FieldDescriptor]]
  /// What checking the strings that must be valid UTF-8 does with each field of the messages that
  /// can hold one.
  let utf8Plan: UTF8Plan

  /// The types of an encoded `FileDescriptorSet`.
  init(descriptorSet: ArraySlice<UInt8>) throws(DescriptorSetError) {
    do {
      let set = try WireFields(descriptorSet)
      var files: [RawFile] = []
      for file in try set.repeatedBytes(1) {
        files.append(try RawFile(file))
      }
      var enums: [String: EnumDescriptor] = [:]
      for file in files {
        for e in file.enums { enums[e.fullName] = e }
      }
      var rawMessages: [String: RawMessage] = [:]
      for file in files {
        for m in file.messages { rawMessages[m.fullName] = m }
      }
      let names = rawMessages.keys.sorted()
      let resolver = Resolver(
        rawMessages: rawMessages, enums: enums,
        indices: Dictionary(uniqueKeysWithValues: names.enumerated().map { ($1, $0) }))
      var messages: [String: MessageDescriptor] = [:]
      var messageList: [MessageDescriptor] = []
      for name in names {
        let message = try resolver.message(rawMessages[name]!)
        messages[name] = message
        messageList.append(message)
      }
      var extensions: [String: [FieldDescriptor]] = [:]
      for file in files {
        for x in file.extensions {
          let field = try resolver.field(x)
          extensions[x.extendee ?? "", default: []].append(field)
        }
      }
      // The well-known types a message literal may build, if the set lacks their files.
      let builtIn = WellKnown.builtInTypes()
      for e in builtIn.enums where enums[e.fullName] == nil {
        enums[e.fullName] = e
      }
      for m in builtIn.messages where messages[m.fullName] == nil {
        messages[m.fullName] = m
      }
      self.messages = messages
      self.messageList = messageList
      self.enums = enums
      self.extensions = extensions
      utf8Plan = UTF8Plan(messages: messages, extensions: extensions)
    } catch let error as WireError {
      throw DescriptorSetError("invalid FileDescriptorSet: \(error.message)")
    } catch let error as DescriptorSetError {
      throw error
    } catch {
      throw DescriptorSetError("invalid FileDescriptorSet: \(error)")
    }
  }

  /// A message type by full name.
  func message(_ name: String) -> MessageDescriptor? {
    messages[name]
  }

  /// A message's field, or an extension of it by full name.
  func fieldOrExtension(_ message: MessageDescriptor, _ name: String) -> FieldDescriptor? {
    if let field = message.fieldsByName[name] {
      return field
    }
    return extensions[message.fullName]?.first { $0.fullName == name }
  }
}

/// A `FileDescriptorSet` that cannot be read.
public struct DescriptorSetError: Error, Sendable, Equatable, CustomStringConvertible {
  /// What is wrong with it.
  public var message: String

  init(_ message: String) {
    self.message = message
  }

  public var description: String { message }
}

/// A message type.
final class MessageDescriptor: Sendable {
  let fullName: String
  /// The fields, in declaration order.
  let fields: [FieldDescriptor]
  let fieldsByName: [String: FieldDescriptor]
  let fieldsByNumber: [Int32: FieldDescriptor]
  let oneofs: [OneofDescriptor]
  let isMapEntry: Bool
  let options: ArraySlice<UInt8>

  init(
    fullName: String, fields: [FieldDescriptor], oneofs: [OneofDescriptor], isMapEntry: Bool,
    options: ArraySlice<UInt8>
  ) {
    self.fullName = fullName
    self.fields = fields
    var byName: [String: FieldDescriptor] = [:]
    var byNumber: [Int32: FieldDescriptor] = [:]
    for field in fields {
      byName[field.name] = field
      byNumber[field.number] = field
    }
    fieldsByName = byName
    fieldsByNumber = byNumber
    self.oneofs = oneofs
    self.isMapEntry = isMapEntry
    self.options = options
  }
}

/// A oneof: its name, options and fields. A proto3 `optional` field's synthetic oneof is one too.
struct OneofDescriptor: Sendable {
  let name: String
  let options: ArraySlice<UInt8>
  let fieldNames: [String]
  let isSynthetic: Bool
}

/// What a field holds.
enum FieldKind: Sendable {
  /// A scalar of a type other than enum, group and message.
  case scalar(FieldType)
  /// An enum, by full name.
  case enumeration(String)
  /// A message or group, by full name.
  case message(String)
  /// A map, whose entries' keys and values are these fields.
  case map(key: FieldDescriptor, value: FieldDescriptor)
}

/// A message field's type, resolved when its pool is made, so that its values are decoded without
/// looking the type up by name.
enum MessageRef: Sendable {
  /// A type CEL has a value of its own for.
  case wellKnown(WellKnown.Kind)
  /// Another type: the pool's ``DescriptorPool/messageList`` at this index.
  case message(Int)
}

/// A field, or an extension.
final class FieldDescriptor: Sendable {
  let name: String
  /// An extension's full name, as `[name]` in field paths.
  let fullName: String?
  /// The field's full name: its message's full name and its name, or an extension's full name.
  let qualifiedName: String
  let number: Int32
  /// The type, as descriptor.proto has it: groups and messages (map fields too) are `.group` and
  /// `.message`.
  let type: FieldType
  let kind: FieldKind
  /// Whether the field is repeated (map fields are).
  let isRepeated: Bool
  /// Whether a singular field tracks presence, rather than being unset when it holds its default.
  let hasPresence: Bool
  /// Whether a string field must hold valid UTF-8, as proto3 strings and editions strings with
  /// `utf8_validation = VERIFY` must; proto2 strings need not.
  let validatesUTF8: Bool
  let oneofIndex: Int?
  let options: ArraySlice<UInt8>
  /// The value of an unset scalar field: a proto2 default, or the type's zero.
  let defaultValue: Value
  /// The type of a message field, resolved.
  let messageRef: MessageRef?

  /// A field; `messageIndex` is the index of a message field's type in its pool's
  /// ``DescriptorPool/messageList``, which a well-known type needs none of.
  init(
    name: String, fullName: String?, qualifiedName: String, number: Int32, type: FieldType,
    kind: FieldKind, isRepeated: Bool, hasPresence: Bool, validatesUTF8: Bool, oneofIndex: Int?,
    options: ArraySlice<UInt8>, defaultValue: Value, messageIndex: Int? = nil
  ) {
    self.name = name
    self.fullName = fullName
    self.qualifiedName = qualifiedName
    self.number = number
    self.type = type
    self.kind = kind
    self.isRepeated = isRepeated
    self.hasPresence = hasPresence
    self.validatesUTF8 = validatesUTF8
    self.oneofIndex = oneofIndex
    self.options = options
    self.defaultValue = defaultValue
    if case .message(let name) = kind {
      messageRef =
        WellKnown.Kind(name).map(MessageRef.wellKnown) ?? messageIndex.map(MessageRef.message)
    } else {
      messageRef = nil
    }
  }

  /// Whether the field is a map.
  var isMap: Bool {
    if case .map = kind { return true }
    return false
  }

  /// The message type of a message or group field.
  var messageType: String? {
    if case .message(let name) = kind { return name }
    return nil
  }

  /// The name of the field in field paths: an extension's full name in brackets.
  var pathName: String {
    fullName.map { "[\($0)]" } ?? name
  }
}

/// An enum type.
final class EnumDescriptor: Sendable {
  let fullName: String
  /// The values, in declaration order.
  let values: [(name: String, number: Int32)]
  let numbersByName: [String: Int32]
  let isClosed: Bool

  init(fullName: String, values: [(name: String, number: Int32)], isClosed: Bool) {
    self.fullName = fullName
    self.values = values
    var byName: [String: Int32] = [:]
    for value in values { byName[value.name] = value.number }
    numbersByName = byName
    self.isClosed = isClosed
  }

  /// Whether `number` is a defined value.
  func isDefined(_ number: Int32) -> Bool {
    values.contains { $0.number == number }
  }
}

// MARK: - Features

/// The features in effect for a declaration, which editions resolve and proto2 and proto3 fix.
struct Features: Sendable {
  var fieldPresence: UInt64
  var enumType: UInt64
  var repeatedFieldEncoding: UInt64
  var utf8Validation: UInt64
  var messageEncoding: UInt64

  static let explicit: UInt64 = 1
  static let implicit: UInt64 = 2
  static let closed: UInt64 = 2
  static let verify: UInt64 = 2
  static let delimited: UInt64 = 2

  static func defaults(_ syntax: Syntax) -> Features {
    switch syntax {
    case .proto2:
      Features(
        fieldPresence: explicit, enumType: closed, repeatedFieldEncoding: 2, utf8Validation: 3,
        messageEncoding: 1)
    case .proto3:
      Features(
        fieldPresence: implicit, enumType: 1, repeatedFieldEncoding: 1, utf8Validation: verify,
        messageEncoding: 1)
    case .editions:
      Features(
        fieldPresence: explicit, enumType: 1, repeatedFieldEncoding: 1, utf8Validation: verify,
        messageEncoding: 1)
    }
  }

  /// These features refined by the `features` option, the field `featuresField` of `options`.
  func refined(by options: ArraySlice<UInt8>, featuresField: Int32) throws(WireError) -> Features {
    guard !options.isEmpty, let set = try WireFields(options).message(featuresField) else {
      return self
    }
    let fields = try WireFields(set)
    var result = self
    if let v = try fields.varint(1) { result.fieldPresence = v }
    if let v = try fields.varint(2) { result.enumType = v }
    if let v = try fields.varint(3) { result.repeatedFieldEncoding = v }
    if let v = try fields.varint(4) { result.utf8Validation = v }
    if let v = try fields.varint(5) { result.messageEncoding = v }
    return result
  }
}

enum Syntax: Sendable {
  case proto2, proto3, editions
}

// MARK: - Raw descriptors

/// A file's declarations, before their types are resolved.
private struct RawFile {
  var messages: [RawMessage] = []
  var enums: [EnumDescriptor] = []
  var extensions: [RawField] = []

  /// FileDescriptorProto: name 1, package 2, message_type 4, enum_type 5, extension 7, options 8,
  /// syntax 12, edition 14.
  init(_ bytes: ArraySlice<UInt8>) throws(WireError) {
    let f = try WireFields(bytes)
    let package = try f.string(2) ?? ""
    let syntax: Syntax =
      switch try f.string(12) {
      case "proto3": .proto3
      case "editions": .editions
      default: .proto2
      }
    let features = try Features.defaults(syntax).refined(
      by: try f.message(8) ?? [], featuresField: 50)
    let scope = Scope(prefix: package, syntax: syntax, features: features)
    try collect(f, scope, messageField: 4, enumField: 5, extensionField: 7)
  }

  /// The messages, enums and extensions declared in a file or message.
  mutating func collect(
    _ decl: WireFields, _ scope: Scope, messageField: Int32, enumField: Int32, extensionField: Int32
  ) throws(WireError) {
    for e in try decl.repeatedBytes(enumField) {
      enums.append(try RawFile.enumeration(e, scope))
    }
    for x in try decl.repeatedBytes(extensionField) {
      extensions.append(try RawField(x, oneofs: [], scope, extensionScope: scope.prefix))
    }
    for m in try decl.repeatedBytes(messageField) {
      try message(m, scope)
    }
  }

  /// DescriptorProto: name 1, field 2, nested_type 3, enum_type 4, extension 6, options 7,
  /// oneof_decl 8.
  mutating func message(_ bytes: ArraySlice<UInt8>, _ outer: Scope) throws(WireError) {
    let m = try WireFields(bytes)
    let name = outer.qualify(try m.string(1) ?? "")
    let options = try m.message(7) ?? []
    let scope = Scope(
      prefix: name, syntax: outer.syntax,
      features: try outer.features.refined(by: options, featuresField: 12))
    var oneofs: [(name: String, options: ArraySlice<UInt8>)] = []
    for o in try m.repeatedBytes(8) {
      let oneof = try WireFields(o)
      oneofs.append((try oneof.string(1) ?? "", try oneof.message(2) ?? []))
    }
    var fields: [RawField] = []
    for f in try m.repeatedBytes(2) {
      fields.append(try RawField(f, oneofs: oneofs.map(\.name), scope, extensionScope: nil))
    }
    let isMapEntry = options.isEmpty ? false : (try WireFields(options).bool(7) ?? false)
    messages.append(
      RawMessage(
        fullName: name, fields: fields, oneofs: oneofs, isMapEntry: isMapEntry, options: options))
    try collect(m, scope, messageField: 3, enumField: 4, extensionField: 6)
  }

  /// EnumDescriptorProto: name 1, value 2, options 3; EnumValueDescriptorProto: name 1, number 2.
  static func enumeration(_ bytes: ArraySlice<UInt8>, _ scope: Scope) throws(WireError)
    -> EnumDescriptor
  {
    let e = try WireFields(bytes)
    let features = try scope.features.refined(by: try e.message(3) ?? [], featuresField: 7)
    var values: [(name: String, number: Int32)] = []
    for v in try e.repeatedBytes(2) {
      let value = try WireFields(v)
      values.append((try value.string(1) ?? "", try value.int32(2) ?? 0))
    }
    return EnumDescriptor(
      fullName: scope.qualify(try e.string(1) ?? ""), values: values,
      isClosed: scope.syntax == .proto2 || features.enumType == Features.closed)
  }
}

/// Where a declaration is: its enclosing name, and the features in effect there.
private struct Scope {
  let prefix: String
  let syntax: Syntax
  let features: Features

  func qualify(_ name: String) -> String {
    prefix.isEmpty ? name : "\(prefix).\(name)"
  }
}

private struct RawMessage {
  let fullName: String
  let fields: [RawField]
  let oneofs: [(name: String, options: ArraySlice<UInt8>)]
  let isMapEntry: Bool
  let options: ArraySlice<UInt8>
}

/// A field before its type is resolved.
private struct RawField {
  let name: String
  let fullName: String?
  let qualifiedName: String
  let number: Int32
  let typeNumber: Int32
  let typeName: String
  let isRepeated: Bool
  let hasPresence: Bool
  let validatesUTF8: Bool
  let isDelimited: Bool
  let oneofIndex: Int?
  let isProto3Optional: Bool
  let defaultText: String?
  let extendee: String?
  let options: ArraySlice<UInt8>

  /// FieldDescriptorProto: name 1, extendee 2, number 3, label 4, type 5, type_name 6,
  /// default_value 7, options 8, oneof_index 9, proto3_optional 17.
  init(_ bytes: ArraySlice<UInt8>, oneofs: [String], _ scope: Scope, extensionScope: String?)
    throws(WireError)
  {
    let f = try WireFields(bytes)
    name = try f.string(1) ?? ""
    options = try f.message(8) ?? []
    let features = try scope.features.refined(by: options, featuresField: 21)
    let label = try f.int32(4) ?? 1
    typeNumber = try f.int32(5) ?? 0
    isProto3Optional = try f.bool(17) ?? false
    let index = try f.int32(9).map(Int.init)
    oneofIndex = index
    let inOneof = index.map { $0 >= 0 && $0 < oneofs.count } ?? false
    if label == 3 {
      hasPresence = false
    } else if typeNumber == FieldType.group.rawValue || typeNumber == FieldType.message.rawValue {
      hasPresence = true
    } else if inOneof || isProto3Optional || label == 2 {
      hasPresence = true
    } else {
      switch scope.syntax {
      case .proto2: hasPresence = true
      case .proto3: hasPresence = false
      case .editions: hasPresence = features.fieldPresence != Features.implicit
      }
    }
    isRepeated = label == 3
    validatesUTF8 =
      typeNumber == FieldType.string.rawValue && features.utf8Validation == Features.verify
    number = try f.int32(3) ?? 0
    typeName = RawField.stripDot(try f.string(6) ?? "")
    isDelimited =
      typeNumber == FieldType.group.rawValue
      || (typeNumber == FieldType.message.rawValue
        && features.messageEncoding == Features.delimited)
    defaultText = try f.string(7)
    extendee = try f.string(2).map(RawField.stripDot)
    let name = self.name
    fullName = extensionScope.map { $0.isEmpty ? name : "\($0).\(name)" }
    qualifiedName = fullName ?? scope.qualify(name)
  }

  static func stripDot(_ name: String) -> String {
    name.hasPrefix(".") ? String(name.dropFirst()) : name
  }
}

// MARK: - Resolution

/// Resolves fields' types once every type is known.
private struct Resolver {
  let rawMessages: [String: RawMessage]
  let enums: [String: EnumDescriptor]
  /// The index of each message type in the pool's list of them.
  let indices: [String: Int]

  func message(_ raw: RawMessage) throws(DescriptorSetError) -> MessageDescriptor {
    var fields: [FieldDescriptor] = []
    for f in raw.fields {
      fields.append(try field(f))
    }
    let oneofs = raw.oneofs.enumerated().map { index, oneof in
      let members = raw.fields.filter { $0.oneofIndex == index }
      return OneofDescriptor(
        name: oneof.name, options: oneof.options, fieldNames: members.map(\.name),
        isSynthetic: members.count == 1 && members[0].isProto3Optional)
    }
    return MessageDescriptor(
      fullName: raw.fullName, fields: fields, oneofs: oneofs, isMapEntry: raw.isMapEntry,
      options: raw.options)
  }

  func field(_ raw: RawField) throws(DescriptorSetError) -> FieldDescriptor {
    guard let declared = FieldType(rawValue: raw.typeNumber) else {
      throw DescriptorSetError("field \(raw.name) has an unknown type \(raw.typeNumber)")
    }
    var type = declared
    let kind: FieldKind
    switch declared {
    case .group, .message:
      if raw.isRepeated, let entry = rawMessages[raw.typeName], entry.isMapEntry,
        entry.fields.count == 2
      {
        let key = entry.fields.first { $0.number == 1 } ?? entry.fields[0]
        let value = entry.fields.first { $0.number == 2 } ?? entry.fields[1]
        kind = .map(key: try field(key), value: try field(value))
        type = .message
      } else {
        guard rawMessages[raw.typeName] != nil else {
          throw DescriptorSetError("field \(raw.name) has an unknown type \(raw.typeName)")
        }
        kind = .message(raw.typeName)
        type = raw.isDelimited ? .group : .message
      }
    case .enum:
      guard enums[raw.typeName] != nil else {
        throw DescriptorSetError("field \(raw.name) has an unknown enum \(raw.typeName)")
      }
      kind = .enumeration(raw.typeName)
    default:
      kind = .scalar(declared)
    }
    return FieldDescriptor(
      name: raw.name, fullName: raw.fullName, qualifiedName: raw.qualifiedName, number: raw.number,
      type: type, kind: kind, isRepeated: raw.isRepeated, hasPresence: raw.hasPresence,
      validatesUTF8: raw.validatesUTF8, oneofIndex: raw.oneofIndex, options: raw.options,
      defaultValue: try defaultValue(raw, kind), messageIndex: indices[raw.typeName])
  }

  /// The value of an unset field: a proto2 default as protoc writes it, or the type's zero.
  func defaultValue(_ raw: RawField, _ kind: FieldKind) throws(DescriptorSetError) -> Value {
    switch kind {
    case .map, .message:
      return .null
    case .enumeration(let name):
      let descriptor = enums[name]!
      if let text = raw.defaultText {
        guard let number = descriptor.numbersByName[text] else {
          throw DescriptorSetError("field \(raw.name) has an unknown default \(text)")
        }
        return .int(Int64(number))
      }
      if descriptor.isClosed, let first = descriptor.values.first {
        return .int(Int64(first.number))
      }
      return .int(0)
    case .scalar(let type):
      guard let text = raw.defaultText else { return zeroValue(type) }
      guard let value = Resolver.parseDefault(type, text) else {
        throw DescriptorSetError("field \(raw.name) has an invalid default \(text)")
      }
      return value
    }
  }

  static func parseDefault(_ type: FieldType, _ text: String) -> Value? {
    switch type {
    case .bool: return .bool(text == "true")
    case .string: return .string(text)
    case .bytes: return .bytes(unescapeC(text))
    case .double, .float:
      switch text {
      case "inf": return .double(.infinity)
      case "-inf": return .double(-.infinity)
      case "nan": return .double(.nan)
      default: return Double(text).map(Value.double)
      }
    case .uint32, .uint64, .fixed32, .fixed64:
      return UInt64(text).map(Value.uint)
    default:
      return Int64(text).map(Value.int)
    }
  }

  /// protoc escapes bytes defaults C-style.
  static func unescapeC(_ text: String) -> [UInt8] {
    let s = Array(text.utf8)
    var out: [UInt8] = []
    var i = 0
    func isOctal(_ c: UInt8) -> Bool { c >= 0x30 && c <= 0x37 }
    func hex(_ c: UInt8) -> UInt8? {
      switch c {
      case 0x30...0x39: c - 0x30
      case 0x61...0x66: c - 0x61 + 10
      case 0x41...0x46: c - 0x41 + 10
      default: nil
      }
    }
    while i < s.count {
      guard s[i] == UInt8(ascii: "\\"), i + 1 < s.count else {
        out.append(s[i])
        i += 1
        continue
      }
      let c = s[i + 1]
      if isOctal(c) {
        var value = 0
        var j = i + 1
        while j < s.count, j < i + 4, isOctal(s[j]) {
          value = value * 8 + Int(s[j] - 0x30)
          j += 1
        }
        out.append(UInt8(truncatingIfNeeded: value))
        i = j
      } else if c == UInt8(ascii: "x"), i + 3 < s.count, let h = hex(s[i + 2]),
        let l = hex(s[i + 3])
      {
        out.append(h << 4 | l)
        i += 4
      } else {
        switch c {
        case UInt8(ascii: "n"): out.append(0x0a)
        case UInt8(ascii: "r"): out.append(0x0d)
        case UInt8(ascii: "t"): out.append(0x09)
        default: out.append(c)
        }
        i += 2
      }
    }
    return out
  }
}

/// The zero value of a scalar type.
func zeroValue(_ type: FieldType) -> Value {
  switch type {
  case .double, .float: .double(0)
  case .uint32, .uint64, .fixed32, .fixed64: .uint(0)
  case .bool: .bool(false)
  case .string: .string("")
  case .bytes: .bytes([])
  case .group, .message: .null
  default: .int(0)
  }
}
