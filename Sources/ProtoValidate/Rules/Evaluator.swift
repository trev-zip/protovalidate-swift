internal import CEL
internal import ProtoWire

/// What a field's rules check: a CEL value, or an Any kept encoded, as its rules read its type URL.
enum Subject {
  case value(Value)
  case any(ArraySlice<UInt8>)
  case anyList([ArraySlice<UInt8>])
}

/// Why a message could not be checked.
enum EvaluationFailure: Error {
  case compilation(String)
  case runtime(String)
}

/// Follows a type's plans over a message, and collects the rules it breaks.
struct Evaluator {
  let plans: Plans
  let pool: DescriptorPool
  /// The time `now` is in rules' expressions, read once per validation, when an expression first
  /// reads it.
  let now: NowClock

  /// The violations of a message of the plan `plan`, added to `violations`.
  func message(_ plan: Int, _ message: MessageValue, into violations: inout [Violation])
    throws(EvaluationFailure)
  {
    let plan = plans.messages[plan]
    if let error = plan.error {
      throw .compilation(error)
    }
    try programs(plan.cel, this: .object(message), element: nil, prefix: [], into: &violations)
    for oneof in plan.oneofs {
      self.oneof(oneof, message, into: &violations)
    }
    for field in plan.fields {
      try self.field(field, message, into: &violations)
    }
  }

  private func oneof(
    _ oneof: OneofPlan, _ message: MessageValue, into violations: inout [Violation]
  ) {
    switch oneof {
    case .messageOneof(let names, let fields, let required):
      let set = fields.filter { message.has($0) }.count
      if set > 1 {
        violations.append(
          Violation(
            ruleID: "message.oneof",
            message: "only one of \(names.joined(separator: ", ")) can be set"))
      } else if required && set != 1 {
        violations.append(
          Violation(
            ruleID: "message.oneof", message: "one of \(names.joined(separator: ", ")) must be set")
        )
      }
    case .required(let name, let members):
      if !members.contains(where: { message.has($0) }) {
        violations.append(
          Violation(
            field: [FieldPathElement(fieldName: name)], ruleID: "required",
            message: "exactly one field is required in oneof"))
      }
    }
  }

  private func field(_ plan: FieldPlan, _ message: MessageValue, into violations: inout [Violation])
    throws(EvaluationFailure)
  {
    if let error = plan.error {
      throw .compilation(error)
    }
    let (has, subject) = try read(plan, message)
    if plan.required && !has {
      violations.append(
        Violation(
          field: [plan.element], rule: plan.requiredPath, ruleID: "required",
          message: "value is required"))
      return
    }
    if !has && (plan.hasPresence || plan.ignore == .ifZeroValue) {
      return
    }
    try value(plan.value, subject, into: &violations)
  }

  /// Whether a message has a field, and the field's value: an Any's kept encoded, singular (`null`
  /// when unset) or repeated.
  private func read(_ plan: FieldPlan, _ message: MessageValue) throws(EvaluationFailure) -> (
    Bool, Subject
  ) {
    if plan.isAny {
      return (message.has(plan.field), try anySubject(plan, message))
    }
    do {
      let (has, value) = try message.presenceAndValue(plan.field)
      return (has, .value(value))
    } catch {
      throw .runtime(error.message)
    }
  }

  /// An Any field's value, kept encoded.
  private func anySubject(_ plan: FieldPlan, _ message: MessageValue) throws(EvaluationFailure)
    -> Subject
  {
    var payloads: [ArraySlice<UInt8>] = []
    for raw in message.index.occurrences(of: plan.field.number) {
      guard raw.wireType == .lengthDelimited else {
        throw .runtime("malformed google.protobuf.Any")
      }
      payloads.append(message.bytes[raw.range])
    }
    if plan.field.isRepeated {
      return .anyList(payloads)
    }
    switch payloads.count {
    case 0: return .value(.null)
    case 1: return .any(payloads[0])
    default: return .any(ArraySlice(payloads.joined()))
    }
  }

  // MARK: Values

  private func value(_ plan: ValuePlan, _ subject: Subject, into violations: inout [Violation])
    throws(EvaluationFailure)
  {
    if plan.ignoreEmpty, celEqual(try celValue(subject), plan.zero) {
      return
    }
    for evaluation in plan.rules {
      try evaluate(evaluation, subject, into: &violations)
    }
    for evaluation in plan.nested {
      try evaluate(evaluation, subject, into: &violations)
    }
  }

  private func evaluate(
    _ evaluation: Evaluation, _ subject: Subject, into violations: inout [Violation]
  )
    throws(EvaluationFailure)
  {
    switch evaluation {
    case .rules(let element, let prefix, let checks):
      try rules(
        checks, this: try celValue(subject), element: element, prefix: prefix, into: &violations)
    case .embedded(let element, let plan):
      guard case .value(.object(let object)) = subject, let nested = object as? MessageValue else {
        return
      }
      var found: [Violation] = []
      try message(plan, nested, into: &found)
      Evaluator.nest(found, element: element, prefix: [], into: &violations)
    case .definedEnum(let element, let path, let numbers):
      guard case .value(.int(let n)) = subject else { return }
      if Int32(exactly: n).map(numbers.contains) != true {
        violations.append(
          Evaluator.violation(
            element, path, "enum.defined_only", "value must be one of the defined enum values"))
      }
    case .any(let element, let prefix, let inPath, let inList, let notInPath, let notIn):
      guard case .any(let bytes) = subject else { return }
      let url: String
      do {
        url = try AnyFields.read(bytes).url
      } catch {
        throw .runtime("malformed google.protobuf.Any")
      }
      if !inList.isEmpty && !inList.contains(url) {
        violations.append(
          Evaluator.violation(
            element, prefix + inPath, "any.in", "type URL must be in the allow list"))
      }
      if notIn.contains(url) {
        violations.append(
          Evaluator.violation(
            element, prefix + notInPath, "any.not_in", "type URL must not be in the block list"))
      }
    case .items(let element, let prefix, let itemPlan):
      let items: [Subject]
      switch subject {
      case .value(.list(let list)): items = list.elements.map(Subject.value)
      case .anyList(let payloads): items = payloads.map(Subject.any)
      default: return
      }
      for (i, item) in items.enumerated() {
        var found: [Violation] = []
        try value(itemPlan, item, into: &found)
        if !found.isEmpty {
          Evaluator.nest(
            found, element: element?.subscripted(.index(UInt64(i))), prefix: prefix,
            into: &violations)
        }
      }
    case .pairs(let element, let prefix, let keyType, let valueType, let keyPlan, let valuePlan):
      guard case .value(.map(let map)) = subject else { return }
      // In key order, as a runtime error is the first one met.
      for key in map.keys.sorted(by: Evaluator.keyOrder) {
        var keyed: [Violation] = []
        var valued: [Violation] = []
        try value(keyPlan, .value(key.value), into: &keyed)
        try value(valuePlan, .value(map.value(forKey: key) ?? .null), into: &valued)
        if keyed.isEmpty && valued.isEmpty {
          continue
        }
        for i in keyed.indices {
          keyed[i].forKey = true
        }
        var at = element?.subscripted(Evaluator.keySubscript(key))
        at?.keyType = keyType
        at?.valueType = valueType
        Evaluator.nest(keyed + valued, element: at, prefix: prefix, into: &violations)
      }
    }
  }

  /// A value as CEL sees it: an Any unpacked.
  private func celValue(_ subject: Subject) throws(EvaluationFailure) -> Value {
    switch subject {
    case .value(let value):
      return value
    case .any(let bytes):
      return try unpack(bytes)
    case .anyList(let payloads):
      var values: [Value] = []
      for payload in payloads {
        values.append(try unpack(payload))
      }
      return .list(ArrayList(values))
    }
  }

  private func unpack(_ bytes: ArraySlice<UInt8>) throws(EvaluationFailure) -> Value {
    do {
      return try FieldDecoder(pool: pool).messageValue(WellKnown.any, bytes)
    } catch {
      throw .runtime(error.message)
    }
  }

  // MARK: Programs

  /// The violations of CEL programs with `this` bound to `this`.
  private func programs(
    _ programs: [RuleProgram], this: Value, element: FieldPathElement?, prefix: [FieldPathElement],
    into violations: inout [Violation]
  ) throws(EvaluationFailure) {
    var variables = Variables(this: this, now: now)
    for program in programs {
      try evaluate(
        program, variables.of(program), element: element, prefix: prefix, into: &violations)
    }
  }

  /// The violations of a value's rules, in order: native checks, and CEL programs with `this`
  /// bound to `this`.
  private func rules(
    _ checks: [RuleCheck], this: Value, element: FieldPathElement?, prefix: [FieldPathElement],
    into violations: inout [Violation]
  ) throws(EvaluationFailure) {
    var variables = Variables(this: this, now: now)
    for check in checks {
      switch check {
      case .native(let rule):
        if try rule.fails(this) {
          violations.append(Evaluator.violation(element, prefix + rule.path, rule.id, rule.message))
        }
      case .cel(let program):
        try evaluate(
          program, variables.of(program), element: element, prefix: prefix, into: &violations)
      }
    }
  }

  /// The variables of a value's rules' expressions, made when a program first needs them: `this`,
  /// and for programs that may read it, `now`, read when an expression first reads it.
  private struct Variables {
    let this: Value
    let now: NowClock
    private var plain: CEL.Variables?
    private var withNow: CEL.Variables?

    init(this: Value, now: NowClock) {
      self.this = this
      self.now = now
    }

    mutating func of(_ program: RuleProgram) -> CEL.Variables {
      if !program.readsNow {
        if plain == nil {
          plain = CEL.Variables(["this": this])
        }
        return plain!
      }
      if withNow == nil {
        var variables = CEL.Variables(["this": this])
        let now = self.now
        variables.bind("now") { .timestamp(now.timestamp) }
        withNow = variables
      }
      return withNow!
    }
  }

  /// The violation of a CEL program, if any: it fails with `false`, or a non-empty string as its
  /// message.
  private func evaluate(
    _ program: RuleProgram, _ variables: CEL.Variables, element: FieldPathElement?,
    prefix: [FieldPathElement], into violations: inout [Violation]
  ) throws(EvaluationFailure) {
    let result: Value
    do {
      result = try program.program.evaluate(variables).value
    } catch {
      throw .runtime("error evaluating \(program.id): \(error.message)")
    }
    switch result {
    case .bool(true):
      return
    case .string(let message) where message.isEmpty:
      return
    case .bool(false):
      let message =
        program.message.isEmpty ? "\(quote(program.expression)) returned false" : program.message
      violations.append(Evaluator.violation(element, prefix + program.path, program.id, message))
    case .string(let message):
      violations.append(Evaluator.violation(element, prefix + program.path, program.id, message))
    case .error(let error):
      throw .runtime("error evaluating \(program.id): \(error.message)")
    default:
      throw .runtime(
        "error evaluating \(program.id): resolved to an unexpected type \(result.runtimeTypeName)")
    }
  }

  // MARK: Violations

  static func violation(
    _ element: FieldPathElement?, _ rule: [FieldPathElement], _ id: String, _ message: String
  ) -> Violation {
    Violation(field: element.map { [$0] } ?? [], rule: rule, ruleID: id, message: message)
  }

  /// A nested value's violations, added to `violations` with their field paths starting at
  /// `element` and their rule paths at `prefix`.
  static func nest(
    _ found: [Violation], element: FieldPathElement?, prefix: [FieldPathElement],
    into violations: inout [Violation]
  ) {
    for var violation in found {
      if let element {
        violation.field.insert(element, at: 0)
      }
      violation.rule = prefix + violation.rule
      violations.append(violation)
    }
  }

  static func keySubscript(_ key: MapKey) -> FieldPathElement.Subscript {
    switch key {
    case .bool(let b): .boolKey(b)
    case .int(let i): .intKey(i)
    case .uint(let u): .uintKey(u)
    case .string(let s): .stringKey(s)
    }
  }

  /// The order of a map's keys, which are all of one type.
  static func keyOrder(_ a: MapKey, _ b: MapKey) -> Bool {
    switch (a, b) {
    case (.bool(let x), .bool(let y)): !x && y
    case (.int(let x), .int(let y)): x < y
    case (.uint(let x), .uint(let y)): x < y
    case (.string(let x), .string(let y)): x.utf8.lexicographicallyPrecedes(y.utf8)
    default: false
    }
  }
}

extension FieldPathElement {
  func subscripted(_ newSubscript: Subscript) -> FieldPathElement {
    var element = self
    element.subscript = newSubscript
    return element
  }
}

/// A string quoted as Go's `%q` quotes printable text.
func quote(_ s: String) -> String {
  var out = "\""
  for scalar in s.unicodeScalars {
    switch scalar {
    case "\"": out += "\\\""
    case "\\": out += "\\\\"
    case "\n": out += "\\n"
    case "\t": out += "\\t"
    case "\r": out += "\\r"
    default: out.unicodeScalars.append(scalar)
    }
  }
  return out + "\""
}
