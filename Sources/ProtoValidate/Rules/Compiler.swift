internal import CEL
internal import ProtoWire
internal import Synchronization

/// Compiles the `buf.validate` rules of a message type, and of the types it contains, into plans
/// that the evaluator follows, as protovalidate-go's builder does.
///
/// A plan per message type holds its message rules (CEL expressions, oneof rules), its oneofs that
/// are required, and a plan per field: whether it is required, how it is ignored, and the
/// evaluations of its value: its rules (custom rules' CEL programs, and the standard rules, checked
/// natively where ``NativeBuilder`` can or as their predefined expressions with `rules` and `rule`
/// folded in), nested messages, defined enum values, Any type URLs, and the items of repeated and
/// map fields.
final class Compiler {
  let pool: DescriptorPool
  let environments: EnvironmentCache
  /// Whether standard rules are checked natively where they can be, the rest are compiled with
  /// `rules` and `rule` folded in, and programs bind only the variables they read. Without,
  /// every rule is compiled as its expression with every variable bound, as before any of that:
  /// what the tests check the optimized rules against.
  let optimized: Bool
  private var plans: [MessagePlan] = []
  private var planIndex: [String: Int] = [:]
  private var parsed: [String: Result<ParsedExpression, CompileError>] = [:]

  static let fieldRules = "buf.validate.FieldRules"
  static let messageRules = "buf.validate.MessageRules"
  static let oneofRules = "buf.validate.OneofRules"
  static let predefinedRules = "buf.validate.PredefinedRules"

  init(pool: DescriptorPool, environments: EnvironmentCache, optimized: Bool = true) {
    self.pool = pool
    self.environments = environments
    self.optimized = optimized
  }

  /// The plans of the message type `descriptor` and the types it contains; the type's is the first.
  func compile(_ descriptor: MessageDescriptor) -> Plans {
    _ = build(descriptor)
    return prune(Plans(messages: plans))
  }

  // MARK: Messages

  /// The index of a message type's plan, built the first time the type is met.
  private func build(_ descriptor: MessageDescriptor) -> Int {
    if let index = planIndex[descriptor.fullName] {
      return index
    }
    let index = plans.count
    planIndex[descriptor.fullName] = index
    plans.append(MessagePlan(typeName: descriptor.fullName))
    let plan: MessagePlan
    do {
      plan = try buildMessage(descriptor)
    } catch {
      plan = MessagePlan(typeName: descriptor.fullName, error: error.message)
    }
    plans[index] = plan
    return index
  }

  private func buildMessage(_ descriptor: MessageDescriptor) throws(RuleError) -> MessagePlan {
    var plan = MessagePlan(typeName: descriptor.fullName)
    let messageRules = try extensionRules(descriptor.options, Compiler.messageRules)
    plan.cel = try compilePrograms(
      celRules(messageRules), variables: VariableTypes(this: .object(descriptor.fullName)),
      constants: [:], path: [])
    let messageOneofs = try self.messageOneofs(descriptor, messageRules)
    var inMessageOneof = Set<String>()
    for case .messageOneof(let names, _, _) in messageOneofs {
      inMessageOneof.formUnion(names)
    }
    plan.oneofs = messageOneofs
    for oneof in descriptor.oneofs {
      let rules = try extensionRules(oneof.options, Compiler.oneofRules)
      if try boolRule(rules, "required") {
        plan.oneofs.append(
          .required(
            name: oneof.name, members: oneof.fieldNames.compactMap { descriptor.fieldsByName[$0] }))
      }
    }
    for field in descriptor.fields {
      plan.fields.append(try buildField(field, inMessageOneof: inMessageOneof.contains(field.name)))
    }
    return plan
  }

  /// A message's oneof rules: fields it names, which must exist, at most once each.
  private func messageOneofs(_ descriptor: MessageDescriptor, _ rules: MessageValue?)
    throws(RuleError)
    -> [OneofPlan]
  {
    guard let rules else { return [] }
    var result: [OneofPlan] = []
    for rule in try listRule(rules, "oneof") {
      guard case .object(let object) = rule, let oneof = object as? MessageValue else { continue }
      let names = try listRule(oneof, "fields").compactMap { value -> String? in
        if case .string(let s) = value { return s }
        return nil
      }
      if names.isEmpty {
        throw RuleError(
          "at least one field must be specified in oneof rule for the message \(descriptor.fullName)"
        )
      }
      if Set(names).count != names.count {
        throw RuleError("duplicate field in oneof rule for the message \(descriptor.fullName)")
      }
      var fields: [FieldDescriptor] = []
      for name in names {
        guard let field = descriptor.fieldsByName[name] else {
          throw RuleError("field \(name) not found in message \(descriptor.fullName)")
        }
        fields.append(field)
      }
      result.append(
        .messageOneof(names: names, fields: fields, required: try boolRule(oneof, "required")))
    }
    return result
  }

  // MARK: Fields

  private func buildField(_ field: FieldDescriptor, inMessageOneof: Bool) throws(RuleError)
    -> FieldPlan
  {
    let element = Compiler.element(field)
    var plan = FieldPlan(
      field: field, element: element, isAny: field.messageType == WellKnown.any, required: false,
      requiredPath: [], ignore: .unspecified, hasPresence: !field.isRepeated && field.hasPresence,
      error: nil, value: ValuePlan(zero: zero(field, forItems: false)))
    do {
      let rules = try extensionRules(field.options, Compiler.fieldRules)
      // A field in a message oneof rule is ignored when unset, unless its rules say otherwise.
      var ignore = try ignoreRule(rules)
      if ignore == .unspecified, inMessageOneof, let rules, !rules.has(name: "ignore") {
        ignore = .ifZeroValue
      }
      plan.ignore = ignore
      plan.required = try boolRule(rules, "required")
      if plan.required {
        plan.requiredPath = [try rulesElement(Compiler.fieldRules, "required")]
      }
      plan.value = try buildValue(field, rules, ignore: ignore, prefix: [], element: element)
    } catch {
      plan.error = error.message
    }
    return plan
  }

  /// The plan of a field's value, or of an item, key or value of it when `prefix` (the rule path
  /// to their rules) is not empty.
  private func buildValue(
    _ field: FieldDescriptor, _ rules: MessageValue?, ignore: Ignore, prefix: [FieldPathElement],
    element: FieldPathElement?
  ) throws(RuleError) -> ValuePlan {
    let forItems = !prefix.isEmpty
    var value = ValuePlan(zero: zero(field, forItems: forItems))
    if ignore == .always {
      return value
    }
    value.ignoreEmpty = forItems && ignore == .ifZeroValue
    let this = thisType(field, forItems: forItems)
    try fieldExpressions(rules, this: this, prefix: prefix, element: element, into: &value)
    embedded(field, forItems: forItems, element: element, into: &value)
    try standardRules(
      field, rules, forItems: forItems, this: this, prefix: prefix, element: element, into: &value)
    if !forItems, case .map(let key, let mapValue) = field.kind {
      let mapRules = try messageRule(rules, "map")
      let mapElement = try rulesElement(Compiler.fieldRules, "map")
      let keys = try nestedValue(key, mapRules, "keys", mapElement, "buf.validate.MapRules")
      let values = try nestedValue(
        mapValue, mapRules, "values", mapElement, "buf.validate.MapRules")
      value.rules.append(
        .pairs(
          element: element, prefix: prefix, keyType: key.type, valueType: mapValue.type, keys: keys,
          values: values))
    } else if !forItems, field.isRepeated {
      let repeatedRules = try messageRule(rules, "repeated")
      let repeatedElement = try rulesElement(Compiler.fieldRules, "repeated")
      let items = try nestedValue(
        field, repeatedRules, "items", repeatedElement, "buf.validate.RepeatedRules")
      value.rules.append(.items(element: element, prefix: prefix, items))
    }
    return value
  }

  /// The type of `this` in a field's rules: the field's, an item's, or a wrapper's value's.
  private func thisType(_ field: FieldDescriptor, forItems: Bool) -> CELType {
    let type =
      forItems && field.isRepeated && !field.isMap ? elementType(of: field) : celType(of: field)
    if case .wrapper(let wrapped) = type {
      return wrapped
    }
    return type
  }

  /// The field's own CEL rules: `cel_expression` and `cel`, whose rule paths are the FieldRules
  /// field and their index in it.
  private func fieldExpressions(
    _ rules: MessageValue?, this: CELType, prefix: [FieldPathElement], element: FieldPathElement?,
    into value: inout ValuePlan
  ) throws(RuleError) {
    guard let rules else { return }
    var programs: [RuleProgram] = []
    for (field, list) in [
      ("cel_expression", try shorthandRules(rules)), ("cel", try fullRules(rules)),
    ] {
      let base = try rulesElement(Compiler.fieldRules, field)
      for (i, rule) in list.enumerated() {
        var path = base
        path.subscript = .index(UInt64(i))
        programs += try compilePrograms(
          [rule], variables: VariableTypes(this: this), constants: [:], path: [path])
      }
    }
    if !programs.isEmpty {
      value.rules.append(.rules(element: element, prefix: prefix, programs.map(RuleCheck.cel)))
    }
  }

  /// A nested message's own rules.
  private func embedded(
    _ field: FieldDescriptor, forItems: Bool, element: FieldPathElement?,
    into value: inout ValuePlan
  ) {
    guard case .message(let type) = field.kind, forItems || !field.isRepeated,
      !WellKnown.isWellKnown(type), let descriptor = pool.message(type)
    else { return }
    value.nested.append(.embedded(element: element, plan: build(descriptor)))
  }

  /// The rules of the type-specific rules message that FieldRules sets.
  private func standardRules(
    _ field: FieldDescriptor, _ rules: MessageValue?, forItems: Bool, this: CELType,
    prefix: [FieldPathElement], element: FieldPathElement?, into value: inout ValuePlan
  ) throws(RuleError) {
    guard let rules, let set = setTypeRules(rules) else { return }
    let expected = expectedRules(field, forItems: forItems)
    guard let expected else {
      throw RuleError(
        "mismatched message rules, \"buf.validate.FieldRules.\(set.name)\" is not a valid rule for field \"\(field.name)\""
      )
    }
    if expected != set.name {
      throw RuleError(
        "expected rule \"buf.validate.FieldRules.\(expected)\", got \"buf.validate.FieldRules.\(set.name)\" on field \"\(field.name)\""
      )
    }
    guard case .object(let object) = rules.value(of: set), let typeRules = object as? MessageValue
    else {
      throw RuleError("cannot read buf.validate.FieldRules.\(set.name)")
    }
    let setElement = Compiler.element(set)
    try nativeRules(
      field, set.name, typeRules, prefix: prefix, element: element, setElement: setElement,
      into: &value)
    let checks = try predefinedRules(typeRules, setElement: setElement, this: this)
    if !checks.isEmpty {
      value.rules.append(.rules(element: element, prefix: prefix, checks))
    }
  }

  /// The member of FieldRules' `type` oneof that is set, if one is.
  private func setTypeRules(_ rules: MessageValue) -> FieldDescriptor? {
    guard let oneof = rules.descriptor.oneofs.firstIndex(where: { $0.name == "type" }) else {
      return nil
    }
    return rules.descriptor.fields.last {
      $0.oneofIndex == oneof && rules.index.contains($0.number)
    }
  }

  /// The FieldRules member a field's type takes, or `nil` for a message type that takes none.
  private func expectedRules(_ field: FieldDescriptor, forItems: Bool) -> String? {
    if !forItems && field.isMap { return "map" }
    if !forItems && field.isRepeated { return "repeated" }
    switch field.kind {
    case .message(let type):
      switch type {
      case WellKnown.any: return "any"
      case WellKnown.duration: return "duration"
      case WellKnown.timestamp: return "timestamp"
      case "google.protobuf.FieldMask": return "field_mask"
      default: return WellKnown.wrapperType(type)?.rulesName
      }
    case .enumeration: return "enum"
    case .scalar(let type): return type.rulesName
    case .map: return nil
    }
  }

  /// The rules implemented natively, as they have no expressions: enums' `defined_only`, and
  /// Any's `in` and `not_in`.
  private func nativeRules(
    _ field: FieldDescriptor, _ setName: String, _ typeRules: MessageValue,
    prefix: [FieldPathElement],
    element: FieldPathElement?, setElement: FieldPathElement, into value: inout ValuePlan
  ) throws(RuleError) {
    switch (field.kind, setName) {
    case (.enumeration(let name), "enum"):
      guard try boolRule(typeRules, "defined_only"), let descriptor = pool.enums[name] else {
        return
      }
      let path = [setElement, try rulesElement("buf.validate.EnumRules", "defined_only")]
      value.rules.append(
        .definedEnum(
          element: element, path: prefix + path, numbers: Set(descriptor.values.map(\.number))))
    case (_, "any"):
      let inList = try stringList(typeRules, "in")
      let notIn = try stringList(typeRules, "not_in")
      if inList.isEmpty && notIn.isEmpty { return }
      value.rules.append(
        .any(
          element: element, prefix: prefix,
          inPath: [setElement, try rulesElement("buf.validate.AnyRules", "in")], in: inList,
          notInPath: [setElement, try rulesElement("buf.validate.AnyRules", "not_in")], notIn: notIn
        ))
    default:
      return
    }
  }

  /// The predefined rules of each rule set in a type-specific rules message, in field order, then
  /// extensions in number order: checked natively where they can be, and otherwise their
  /// expressions' programs, with the message as `rules` and the rule's value as `rule`.
  private func predefinedRules(
    _ typeRules: MessageValue, setElement: FieldPathElement, this: CELType
  )
    throws(RuleError) -> [RuleCheck]
  {
    let descriptor = typeRules.descriptor
    let extensions = (pool.extensions[descriptor.fullName] ?? [])
      .filter { typeRules.index.contains($0.number) }
      .sorted { $0.number < $1.number }
    for entry in typeRules.index.entries
    where descriptor.fieldsByNumber[entry.number] == nil
      && !extensions.contains(where: { $0.number == entry.number })
    {
      throw RuleError("unknown rules in \(descriptor.fullName)")
    }
    let set = descriptor.fields.filter { typeRules.has($0) } + extensions
    let native = NativeBuilder(typeRules: typeRules, format: environments.format)
    var checks: [RuleCheck] = []
    for ruleField in set {
      let predefined = try extensionRules(ruleField.options, Compiler.predefinedRules)
      let rules = try fullRules(predefined)
      if rules.isEmpty { continue }
      let path = [setElement, Compiler.element(ruleField)]
      if optimized, let nativeChecks = native.build(ruleField, rules, this: this, path: path) {
        checks += nativeChecks.map(RuleCheck.native)
        continue
      }
      let ruleValue = typeRules.value(of: ruleField)
      if case .error(let error) = ruleValue {
        throw RuleError("cannot read \(descriptor.fullName): \(error.message)")
      }
      // validate.proto's own rules read only its fields of `rules`, which folding keeps; a
      // predefined rule may read the extensions it sets, which folding would drop.
      var fold: [String: Value] = optimized ? ["rule": ruleValue] : [:]
      if optimized && ruleField.fullName == nil {
        fold["rules"] = .object(typeRules)
      }
      checks += try compilePrograms(
        rules,
        variables: VariableTypes(
          this: this, rules: .object(descriptor.fullName), rule: celType(of: ruleField)),
        constants: ["rules": .object(typeRules), "rule": ruleValue], fold: fold, path: path
      ).map(RuleCheck.cel)
    }
    return checks
  }

  /// The plan of a map's keys or values, or a list's items, whose rules are the FieldRules in
  /// `member` of `parent`.
  private func nestedValue(
    _ field: FieldDescriptor, _ parent: MessageValue?, _ member: String,
    _ parentElement: FieldPathElement,
    _ parentType: String
  ) throws(RuleError) -> ValuePlan {
    let rules = try messageRule(parent, member)
    let prefix = [parentElement, try rulesElement(parentType, member)]
    return try buildValue(field, rules, ignore: try ignoreRule(rules), prefix: prefix, element: nil)
  }

  /// The value an item, key or value is compared with to ignore it when it is the zero value.
  private func zero(_ field: FieldDescriptor, forItems: Bool) -> Value {
    if !forItems && field.isMap { return .map(OrderedMap()) }
    if !forItems && field.isRepeated { return .list(ArrayList()) }
    switch field.kind {
    case .message(let type):
      return FieldDecoder(pool: pool).unsetMessage(type)
    case .enumeration:
      return .int(0)
    case .scalar(let type):
      return zeroValue(type)
    case .map:
      return .map(OrderedMap())
    }
  }

  // MARK: Programs

  /// The types of the variables of an expression.
  struct VariableTypes: Hashable {
    var this: CELType
    var rules: CELType?
    var rule: CELType?
  }

  /// Compiles rules' expressions: type-checked with `variables`, and `now`, with `constants`
  /// bound, with each program's rule path `path`.
  ///
  /// The variables in `fold` are folded into the expressions as constants, and expressions that
  /// are then constants that always pass are left out. An expression that cannot be folded is
  /// compiled as it is, with the variables bound to their values.
  private func compilePrograms(
    _ rules: [Rule], variables: VariableTypes, constants: [String: Value],
    fold: [String: Value] = [:], path: [FieldPathElement]
  ) throws(RuleError) -> [RuleProgram] {
    guard !rules.isEmpty else { return [] }
    let environment = try environments.environment(variables)
    var programs: [RuleProgram] = []
    for rule in rules {
      let parsedExpression = try parse(rule, environment)
      let checked: CheckedExpression
      do {
        checked = try environment.check(parsedExpression)
      } catch {
        throw RuleError("failed to compile expression \(rule.id): \(error.description)")
      }
      switch checked.outputType {
      case .bool, .string, .dyn, .any, .wrapper(.bool), .wrapper(.string):
        break
      case let output:
        throw RuleError("expression \(rule.id) outputs \(output), wanted either bool or string")
      }
      var expression = checked
      if !fold.isEmpty,
        let folded = try? environment.optimize(
          checked, .constantFolding(knownValues: CEL.Variables(fold)))
      {
        expression = folded
      }
      let text = expression.description
      if optimized && (text == "true" || text == "\"\"") {
        continue
      }
      do {
        var options: [Program.Option] = [.optimize]
        // Only the variables the expression still reads, once folded, are bound.
        let globals = constants.filter { !optimized || Compiler.mentions(text, $0.key) }
        if !globals.isEmpty {
          options.append(.globals(globals))
        }
        let program = try environment.program(expression, options: options)
        programs.append(
          RuleProgram(
            program: program, id: rule.id, message: rule.message, expression: rule.expression,
            path: path, readsNow: !optimized || Compiler.mentions(text, "now")))
      } catch {
        throw RuleError("failed to compile expression \(rule.id): \(error.description)")
      }
    }
    return programs
  }

  /// Whether an expression's text, as `CheckedExpression` prints it, may read the variable `name`:
  /// whether it has the name as a word, or cannot be printed, as a comprehension cannot.
  static func mentions(_ text: String, _ name: String) -> Bool {
    if text == "<unprintable>" {
      return true
    }
    func isIdentifier(_ c: UInt8) -> Bool {
      c == UInt8(ascii: "_") || (c >= 0x30 && c <= 0x39)
        || ((c | 0x20) >= 0x61 && (c | 0x20) <= 0x7a)
    }
    let text = Array(text.utf8)
    let word = Array(name.utf8)
    guard text.count >= word.count else { return false }
    for start in 0...(text.count - word.count)
    where text[start..<(start + word.count)].elementsEqual(word)
      && (start == 0 || !isIdentifier(text[start - 1]))
      && (start + word.count == text.count || !isIdentifier(text[start + word.count]))
    {
      return true
    }
    return false
  }

  /// An expression's parse, which each rule field's expressions share.
  private func parse(_ rule: Rule, _ environment: Environment) throws(RuleError) -> ParsedExpression
  {
    let result: Result<ParsedExpression, CompileError>
    if let cached = parsed[rule.expression] {
      result = cached
    } else {
      do {
        result = .success(try environment.parse(rule.expression))
      } catch {
        result = .failure(error)
      }
      parsed[rule.expression] = result
    }
    switch result {
    case .success(let expression):
      return expression
    case .failure(let error):
      throw RuleError("failed to compile expression \(rule.id): \(error.description)")
    }
  }

  // MARK: Reading rules

  /// A `buf.validate.Rule`.
  struct Rule {
    var id: String
    var message: String
    var expression: String
  }

  /// A message's or field's CEL rules: shorthand expressions, then full ones.
  private func celRules(_ rules: MessageValue?) throws(RuleError) -> [Rule] {
    guard let rules else { return [] }
    return try shorthandRules(rules) + fullRules(rules)
  }

  /// `cel_expression`: expressions that are their own IDs.
  private func shorthandRules(_ rules: MessageValue) throws(RuleError) -> [Rule] {
    guard rules.descriptor.fieldsByName["cel_expression"] != nil else { return [] }
    return try stringList(rules, "cel_expression").map { Rule(id: $0, message: "", expression: $0) }
  }

  /// `cel`: `buf.validate.Rule`s.
  private func fullRules(_ rules: MessageValue?) throws(RuleError) -> [Rule] {
    guard let rules else { return [] }
    var result: [Rule] = []
    for value in try listRule(rules, "cel") {
      guard case .object(let object) = value, let rule = object as? MessageValue else { continue }
      result.append(
        Rule(
          id: try stringRule(rule, "id"), message: try stringRule(rule, "message"),
          expression: try stringRule(rule, "expression")))
    }
    return result
  }

  /// The `buf.validate` rules message of the type `type` in encoded options, the extension 1159
  /// (1160 for predefined rules), or `nil`.
  private func extensionRules(_ options: ArraySlice<UInt8>, _ type: String) throws(RuleError)
    -> MessageValue?
  {
    guard !options.isEmpty else { return nil }
    let number: Int32 = type == Compiler.predefinedRules ? 1160 : 1159
    let bytes: ArraySlice<UInt8>?
    do {
      bytes = try WireFields(options).message(number)
    } catch {
      throw RuleError("cannot read options: \(error.message)")
    }
    guard let bytes else { return nil }
    guard let descriptor = pool.message(type) else {
      throw RuleError("cannot read \(type): the descriptor set does not have it")
    }
    do {
      return try MessageValue(pool: pool, descriptor: descriptor, bytes: bytes)
    } catch {
      throw RuleError("cannot read \(type): \(error.message)")
    }
  }

  private func read(_ rules: MessageValue, _ name: String) throws(RuleError) -> Value {
    guard let field = rules.descriptor.fieldsByName[name] else {
      throw RuleError("\(rules.descriptor.fullName) has no field \(name)")
    }
    let value = rules.value(of: field)
    if case .error(let error) = value {
      throw RuleError("cannot read \(rules.descriptor.fullName): \(error.message)")
    }
    return value
  }

  private func boolRule(_ rules: MessageValue?, _ name: String) throws(RuleError) -> Bool {
    guard let rules else { return false }
    return try read(rules, name) == .bool(true)
  }

  private func stringRule(_ rules: MessageValue, _ name: String) throws(RuleError) -> String {
    guard case .string(let s) = try read(rules, name) else { return "" }
    return s
  }

  private func listRule(_ rules: MessageValue, _ name: String) throws(RuleError) -> [Value] {
    guard case .list(let list) = try read(rules, name) else { return [] }
    return list.elements
  }

  private func stringList(_ rules: MessageValue, _ name: String) throws(RuleError) -> [String] {
    try listRule(rules, name).compactMap { value in
      if case .string(let s) = value { return s }
      return nil
    }
  }

  /// A message field of a rules message: the empty message when unset, `nil` without rules.
  private func messageRule(_ rules: MessageValue?, _ name: String) throws(RuleError)
    -> MessageValue?
  {
    guard let rules else { return nil }
    guard case .object(let object) = try read(rules, name) else { return nil }
    return object as? MessageValue
  }

  private func ignoreRule(_ rules: MessageValue?) throws(RuleError) -> Ignore {
    guard let rules, case .int(let n) = try read(rules, "ignore") else { return .unspecified }
    return Ignore(rawValue: n) ?? .unspecified
  }

  /// The path element of a field of a `buf.validate` message.
  private func rulesElement(_ type: String, _ name: String) throws(RuleError) -> FieldPathElement {
    guard let field = pool.message(type)?.fieldsByName[name] else {
      throw RuleError("the descriptor set has no field \(type).\(name)")
    }
    return Compiler.element(field)
  }

  /// A field's path element: its number, name (an extension's in brackets) and type.
  static func element(_ field: FieldDescriptor) -> FieldPathElement {
    FieldPathElement(fieldNumber: field.number, fieldName: field.pathName, fieldType: field.type)
  }
}

/// A rule that cannot be compiled.
struct RuleError: Error {
  var message: String

  init(_ message: String) {
    self.message = message
  }
}

extension MessageValue {
  /// Whether a field, by name, is set.
  func has(name: String) -> Bool {
    descriptor.fieldsByName[name].map(has) ?? false
  }
}

// MARK: - Environments

/// The CEL environments of rules' expressions, one per set of variable types, extending the
/// environment of protovalidate's library.
final class EnvironmentCache: Sendable {
  private let base: Environment
  private let environments = Mutex<[Compiler.VariableTypes: Environment]>([:])
  /// The program that formats natively checked rules' messages, made when first needed.
  private let formatter = Mutex<Program?>(nil)

  init(provider: PoolTypeProvider) throws(DescriptorSetError) {
    do {
      base = try Environment(options: ProtoValidateLibrary.options(provider: provider))
    } catch {
      throw DescriptorSetError("cannot make the CEL environment: \(error)")
    }
  }

  /// A message template formatted with arguments as CEL's `format` formats them, or `nil` if it
  /// cannot be: the message of a natively checked rule, as its expression would give it.
  func format(_ template: String, _ args: [Value]) -> String? {
    let program: Program
    if let formatter = formatter.withLock({ $0 }) {
      program = formatter
    } else {
      do {
        let environment = try base.extending(options: [
          .variable("template", .string), .variable("args", .list(.dyn)),
        ])
        program = try environment.program(environment.compile("template.format(args)"))
      } catch {
        return nil
      }
      formatter.withLock { $0 = program }
    }
    guard
      case .string(let message)? = try? program.evaluate([
        "template": .string(template), "args": .list(ArrayList(args)),
      ]).value
    else { return nil }
    return message
  }

  func environment(_ variables: Compiler.VariableTypes) throws(RuleError) -> Environment {
    if let environment = environments.withLock({ $0[variables] }) {
      return environment
    }
    var options: [Environment.Option] = [.variable("this", variables.this)]
    if let rules = variables.rules {
      options.append(.variable("rules", rules))
    }
    if let rule = variables.rule {
      options.append(.variable("rule", rule))
    }
    let environment: Environment
    do {
      environment = try base.extending(options: options)
    } catch {
      throw RuleError("cannot declare the variables of an expression: \(error)")
    }
    environments.withLock { $0[variables] = environment }
    return environment
  }
}
