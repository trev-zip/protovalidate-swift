internal import ProtoWire

/// What checking the strings that must be valid UTF-8 does with each field of the messages that can
/// hold one, worked out once for a pool so that checking a message looks up only field numbers.
///
/// A message type can hold such a string in a field of its own, a known extension, or a message,
/// group or map it contains. Each such type, and each map entry such a type contains, is a node,
/// whose steps say what to do with the fields that can hold one; other fields have no step.
struct UTF8Plan: Sendable {
  /// What to do with a field.
  enum Step: Sendable {
    /// Check that the field, a string with a length-delimited wire type, is valid UTF-8, or fail
    /// naming it.
    case string(field: String)
    /// Check the message or group in a field of this wire type, by the node of its type.
    case message(node: Int, wireType: WireType)
    /// Check the map entry in a length-delimited field, by its node.
    case mapEntry(node: Int)
  }

  /// The steps of each node, by field number.
  let nodes: [[Int32: Step]]
  /// The node of each message type that can hold such a string, by full name.
  let types: [String: Int]

  /// The plan of a pool's messages and extensions.
  init(messages: [String: MessageDescriptor], extensions: [String: [FieldDescriptor]]) {
    let holding = UTF8Plan.typesHolding(messages, extensions)
    var types: [String: Int] = [:]
    for name in holding.sorted() {
      types[name] = types.count
    }
    var nodes = [[Int32: Step]](repeating: [:], count: types.count)
    func step(_ field: FieldDescriptor) -> Step? {
      switch field.kind {
      case .scalar:
        return field.validatesUTF8 ? .string(field: field.qualifiedName) : nil
      case .enumeration:
        return nil
      case .message(let type):
        guard let node = types[type] else { return nil }
        return .message(node: node, wireType: field.type == .group ? .startGroup : .lengthDelimited)
      case .map(let key, let value):
        var entry: [Int32: Step] = [:]
        entry[1] = step(key)
        entry[2] = step(value)
        guard !entry.isEmpty else { return nil }
        nodes.append(entry)
        return .mapEntry(node: nodes.count - 1)
      }
    }
    for (name, node) in types {
      // A declared field takes its number over an extension that claims it.
      for field in (extensions[name] ?? []) + messages[name]!.fields {
        let fieldStep = step(field)
        nodes[node][field.number] = fieldStep
      }
    }
    self.nodes = nodes
    self.types = types
  }

  /// The message types that can hold a string that must be valid UTF-8: those that hold one in a
  /// field of their own, and then, from each type found, the types that contain it, so that each
  /// type and field is looked at once.
  private static func typesHolding(
    _ messages: [String: MessageDescriptor], _ extensions: [String: [FieldDescriptor]]
  ) -> Set<String> {
    var found: Set<String> = []
    var containers: [String: [String]] = [:]
    var queue: [String] = []
    for (name, message) in messages {
      var holds = false
      for field in message.fields + (extensions[name] ?? []) {
        var kinds = [field.kind]
        if case .map(let key, let value) = field.kind {
          kinds = [key.kind, value.kind]
          holds = holds || key.validatesUTF8 || value.validatesUTF8
        }
        holds = holds || field.validatesUTF8
        for case .message(let type) in kinds {
          containers[type, default: []].append(name)
        }
      }
      if holds {
        found.insert(name)
        queue.append(name)
      }
    }
    while let type = queue.popLast() {
      for container in containers[type] ?? [] where found.insert(container).inserted {
        queue.append(container)
      }
    }
    return found
  }
}

/// Checks that every string an encoded message holds that must be valid UTF-8 is, as protobuf-go,
/// protobuf-java and the C++ runtime check it when they parse, whether or not a rule reads it.
///
/// It reads the message's fields and goes into the messages, groups and map entries it contains,
/// and into its known extensions, but only into those that can hold such a string, as the pool's
/// ``UTF8Plan`` says. It builds no values: the strings' bytes are checked where they are. A field
/// with another wire type than its own is not that field, so protobuf keeps it as an unknown
/// field, and so is it left here. Malformed wire data in what it reads fails too. Which invalid
/// string it reports, of several, is not specified.
///
/// The messages to check are kept on a stack rather than read by recursion, so that however deeply
/// a message nests, checking it does not overflow the call stack.
struct UTF8Check {
  let plan: UTF8Plan

  /// A message, group or map entry still to check, and its node.
  private struct Pending {
    let bytes: ArraySlice<UInt8>
    let node: Int
  }

  /// Checks an encoded message whose type is the node `node`.
  func check(_ bytes: ArraySlice<UInt8>, node: Int) throws(WireError) {
    var pending = [Pending(bytes: bytes, node: node)]
    try drain(&pending)
  }

  /// Checks a message, whose fields are already indexed, whose type is the node `node`.
  func check(_ message: MessageValue, node: Int) throws(WireError) {
    var pending: [Pending] = []
    for raw in message.index.entries {
      try visit(raw, in: message.bytes, of: node, &pending)
    }
    try drain(&pending)
  }

  private func drain(_ pending: inout [Pending]) throws(WireError) {
    while let next = pending.popLast() {
      var reader = WireReader(next.bytes)
      while let raw = try reader.readField() {
        try visit(raw, in: next.bytes, of: next.node, &pending)
      }
    }
  }

  /// Checks a field if it is a string that must be valid UTF-8, and puts a message, group or map
  /// entry that can hold one on the stack.
  private func visit(
    _ raw: RawField, in bytes: ArraySlice<UInt8>, of node: Int, _ pending: inout [Pending]
  ) throws(WireError) {
    switch plan.nodes[node][raw.number] {
    case .string(let field):
      guard raw.wireType == .lengthDelimited else { return }
      guard isValidUTF8(bytes[raw.range]) else { throw invalidUTF8(field) }
    case .message(let type, let wireType):
      guard raw.wireType == wireType else { return }
      pending.append(Pending(bytes: bytes[raw.range], node: type))
    case .mapEntry(let entry):
      guard raw.wireType == .lengthDelimited else { return }
      pending.append(Pending(bytes: bytes[raw.range], node: entry))
    case nil:
      return
    }
  }
}

/// Whether bytes are valid UTF-8, checked where they are.
func isValidUTF8(_ bytes: ArraySlice<UInt8>) -> Bool {
  if bytes.allSatisfy({ $0 < 0x80 }) {
    return true
  }
  var iterator = bytes.makeIterator()
  var decoder = UTF8()
  while true {
    switch decoder.decode(&iterator) {
    case .scalarValue: continue
    case .emptyInput: return true
    case .error: return false
    }
  }
}

/// The error of a string field that must hold valid UTF-8 and does not.
func invalidUTF8(_ field: String) -> WireError {
  WireError("string field \(field) contains invalid UTF-8")
}
