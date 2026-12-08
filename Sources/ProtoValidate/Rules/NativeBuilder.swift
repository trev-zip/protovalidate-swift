internal import CEL

/// Builds native checks of the standard rules in `buf/validate/validate.proto`, like
/// protovalidate-go's native rules: comparisons, `const`, `in` and `not_in` of numbers, bools,
/// enums, strings and bytes, lengths and sizes, prefixes and substrings, the well-known string
/// formats, and the sizes and uniqueness of repeated and map fields.
///
/// A rule is checked natively only if its expression is exactly the one the native check was
/// written from; any other is compiled as CEL, so a `validate.proto` whose rules differ is still
/// checked as it says.
struct NativeBuilder {
  /// The type-specific rules message, such as a `buf.validate.StringRules`.
  let typeRules: MessageValue
  /// Formats a message as CEL's `format` does, or `nil` if it cannot.
  let format: (String, [Value]) -> String?

  /// What a rule's expression gives with the rules' values.
  private enum Outcome {
    /// Nothing: the expression gives no violation, whatever `this` is.
    case passes
    /// A violation with `message` when the check fails.
    case check(NativeCheck, message: String)
  }

  /// The native rules of the expressions of `field`, a rule set in `typeRules`, with `this` of type
  /// `this` and the rule path `path`: none for those that cannot fail with the rules' values, or
  /// `nil` to compile them all as CEL, if any is not checked natively.
  func build(
    _ field: FieldDescriptor, _ rules: [Compiler.Rule], this: CELType, path: [FieldPathElement]
  ) -> [NativeRule]? {
    // Only validate.proto's own rules, not predefined rules that extend its messages.
    guard field.fullName == nil,
      let (prefix, kind) = NativeBuilder.kinds[typeRules.descriptor.fullName],
      kind.accepts(this)
    else { return nil }
    var native: [NativeRule] = []
    for rule in rules {
      guard rule.expression != "true" else { continue }
      guard rule.id.hasPrefix(prefix + "."),
        let outcome = try? self.outcome(
          kind, field.name, String(rule.id.dropFirst(prefix.count + 1)), rule, this: this)
      else { return nil }
      if case .check(let check, let message) = outcome {
        native.append(NativeRule(check: check, id: rule.id, message: message, path: path))
      }
    }
    return native
  }

  // MARK: Kinds of rules

  /// The kinds of type-specific rules messages that have native checks.
  private enum Kind {
    /// Numbers, whose `this` is `type`, and which check for NaN if `float`.
    case number(type: CELType, float: Bool)
    case bool, string, bytes, enumeration, repeated, map

    /// Whether `this` has the type the native checks are written for.
    func accepts(_ this: CELType) -> Bool {
      switch (self, this) {
      case (.number(let type, _), _): this == type
      case (.bool, .bool), (.string, .string), (.bytes, .bytes), (.enumeration, .int),
        (.repeated, .list), (.map, .map):
        true
      default: false
      }
    }
  }

  /// The rules messages that have native checks, with the prefix of their rules' IDs.
  private static let kinds: [String: (String, Kind)] = [
    "buf.validate.FloatRules": ("float", .number(type: .double, float: true)),
    "buf.validate.DoubleRules": ("double", .number(type: .double, float: true)),
    "buf.validate.Int32Rules": ("int32", .number(type: .int, float: false)),
    "buf.validate.Int64Rules": ("int64", .number(type: .int, float: false)),
    "buf.validate.SInt32Rules": ("sint32", .number(type: .int, float: false)),
    "buf.validate.SInt64Rules": ("sint64", .number(type: .int, float: false)),
    "buf.validate.SFixed32Rules": ("sfixed32", .number(type: .int, float: false)),
    "buf.validate.SFixed64Rules": ("sfixed64", .number(type: .int, float: false)),
    "buf.validate.UInt32Rules": ("uint32", .number(type: .uint, float: false)),
    "buf.validate.UInt64Rules": ("uint64", .number(type: .uint, float: false)),
    "buf.validate.Fixed32Rules": ("fixed32", .number(type: .uint, float: false)),
    "buf.validate.Fixed64Rules": ("fixed64", .number(type: .uint, float: false)),
    "buf.validate.BoolRules": ("bool", .bool),
    "buf.validate.StringRules": ("string", .string),
    "buf.validate.BytesRules": ("bytes", .bytes),
    "buf.validate.EnumRules": ("enum", .enumeration),
    "buf.validate.RepeatedRules": ("repeated", .repeated),
    "buf.validate.MapRules": ("map", .map),
  ]

  /// What the expression of `rule`, with the ID `name` after its prefix, of the rule set `field`
  /// gives, or `nil` if it has no native check.
  private func outcome(
    _ kind: Kind, _ field: String, _ name: String, _ rule: Compiler.Rule, this: CELType
  ) throws(RuleError) -> Outcome? {
    switch (kind, field) {
    case (.number, "const"), (.bool, "const"), (.enumeration, "const"):
      return try const(rule, "must equal %s")
    case (.string, "const"):
      return try const(rule, "must equal `%s`")
    case (.bytes, "const"):
      return try const(rule, "must be %x")
    case (.number, "in"), (.enumeration, "in"), (.string, "in"):
      guard
        rule.expression
          == "!(this in getField(rules, 'in')) ? \(formatting("must be in list %s", "getField(rules, 'in')"))"
      else {
        return nil
      }
      return try check(.notIn(try list("in")), "must be in list %s", "in")
    case (.bytes, "in"):
      guard
        rule.expression
          == "getField(rules, 'in').size() > 0 && !(this in getField(rules, 'in')) ? \(formatting("must be in list %s", "getField(rules, 'in')"))"
      else { return nil }
      let values = try list("in")
      return values.isEmpty ? .passes : try check(.notIn(values), "must be in list %s", "in")
    case (.number, "not_in"), (.enumeration, "not_in"), (.string, "not_in"), (.bytes, "not_in"):
      guard
        rule.expression
          == "this in rules.not_in ? \(formatting("must not be in list %s", "rules.not_in"))"
      else {
        return nil
      }
      return try check(.isIn(try list("not_in")), "must not be in list %s", "not_in")
    case (.number(_, true), "finite"):
      guard
        rule.expression
          == "rules.finite ? (this.isNan() || this.isInf() ? 'must be finite' : '') : ''"
      else { return nil }
      return try value("finite") == .bool(true)
        ? .check(.notFinite, message: "must be finite") : .passes
    case (.number(_, let float), "lt"), (.number(_, let float), "lte"),
      (.number(_, let float), "gt"), (.number(_, let float), "gte"):
      return try range(field, name, rule, float: float)
    case (.string, _):
      return try string(field, name, rule)
    case (.bytes, _):
      return try bytes(field, name, rule)
    case (.repeated, "min_items"):
      return try size(rule, .count, .min, "min_items", "must contain at least %d item(s)")
    case (.repeated, "max_items"):
      return try size(rule, .count, .max, "max_items", "must contain no more than %s item(s)")
    case (.repeated, "unique"):
      // `unique` is declared for lists of these, and fails to compile on others.
      guard case .list(let element) = this,
        [.bool, .int, .uint, .double, .string, .bytes].contains(element),
        rule.expression == "!rules.unique || this.unique()"
      else { return nil }
      return try flag("unique", .notUnique, rule)
    case (.map, "min_pairs"):
      return try size(rule, .count, .min, "min_pairs", "map must be at least %d entries")
    case (.map, "max_pairs"):
      return try size(rule, .count, .max, "max_pairs", "map must be at most %d entries")
    default:
      return nil
    }
  }

  // MARK: Numbers

  /// The expressions of `lt`, `lte`, `gt` and `gte`, of which one applies to the bounds that are
  /// set, each failing on a value outside them, and on NaN for floats.
  private func range(_ field: String, _ name: String, _ rule: Compiler.Rule, float: Bool)
    throws(RuleError) -> Outcome?
  {
    // The words of each bound, and its failing comparisons: alone and in a range, and in an
    // exclusive range (its complement).
    let lowers = [
      "gt": ("greater than", "this <= rules.gt"),
      "gte": ("greater than or equal to", "this < rules.gte"),
    ]
    let uppers = [
      "lt": ("less than", "this >= rules.lt", "rules.lt <= this"),
      "lte": ("less than or equal to", "this > rules.lte", "rules.lte < this"),
    ]
    let nan = float ? "this.isNan() || " : ""
    if let (words, fails, _) = uppers[field] {
      guard name == field,
        rule.expression
          == "!has(rules.gte) && !has(rules.gt) && \(float ? "(\(nan)\(fails))" : fails)? \(formatting("must be \(words) %s", "rules.\(field)"))"
      else { return nil }
      if typeRules.has(name: "gte") || typeRules.has(name: "gt") {
        return .passes
      }
      let bound = try value(field)
      return try check(
        .range(NumericRange(shape: field == "lt" ? .lt : .lte, lower: bound, upper: bound)),
        "must be \(words) %s", field)
    }
    guard let (lowerWords, lowerFails) = lowers[field] else { return nil }
    let lower = try value(field)
    if name == field {
      guard
        rule.expression
          == "!has(rules.lt) && !has(rules.lte) && \(float ? "(\(nan)\(lowerFails))" : lowerFails)? \(formatting("must be \(lowerWords) %s", "rules.\(field)"))"
      else { return nil }
      if typeRules.has(name: "lt") || typeRules.has(name: "lte") {
        return .passes
      }
      return try check(
        .range(NumericRange(shape: field == "gt" ? .gt : .gte, lower: lower, upper: lower)),
        "must be \(lowerWords) %s", field)
    }
    for (upperField, (upperWords, upperFails, upperExclusive)) in uppers {
      let shapes: [String: (NumericRange.Shape, NumericRange.Shape)] = [
        "gt_lt": (.gtLt, .gtLtExclusive), "gt_lte": (.gtLte, .gtLteExclusive),
        "gte_lt": (.gteLt, .gteLtExclusive), "gte_lte": (.gteLte, .gteLteExclusive),
      ]
      guard let (inclusive, exclusive) = shapes["\(field)_\(upperField)"] else { continue }
      let inRange: Bool
      let shape: NumericRange.Shape
      let words: String
      switch name {
      case "\(field)_\(upperField)":
        guard
          rule.expression
            == "has(rules.\(upperField)) && rules.\(upperField) >= rules.\(field) && (\(nan)\(upperFails) || \(lowerFails))? \(formatting("must be \(lowerWords) %s and \(upperWords) %s", "rules.\(field), rules.\(upperField)"))"
        else { return nil }
        (inRange, shape, words) = (true, inclusive, "and")
      case "\(field)_\(upperField)_exclusive":
        guard
          rule.expression
            == "has(rules.\(upperField)) && rules.\(upperField) < rules.\(field) && (\(nan)\(float ? "(\(upperExclusive) && \(lowerFails))" : "\(upperExclusive) && \(lowerFails)"))? \(formatting("must be \(lowerWords) %s or \(upperWords) %s", "rules.\(field), rules.\(upperField)"))"
        else { return nil }
        (inRange, shape, words) = (false, exclusive, "or")
      default:
        continue
      }
      guard typeRules.has(name: upperField) else { return .passes }
      let upper = try value(upperField)
      // `rules.lt >= rules.gt` for a range, `rules.lt < rules.gt` for an exclusive one: neither
      // holds when a bound is NaN.
      guard let ordered = NativeBuilder.compare(upper, lower) else { return nil }
      if (inRange ? ordered.greaterOrEqual : ordered.less) == false {
        return .passes
      }
      return try check(
        .range(NumericRange(shape: shape, lower: lower, upper: upper)),
        "must be \(lowerWords) %s \(words) \(upperWords) %s", field, upperField)
    }
    return nil
  }

  /// Whether `a < b` and `a >= b`, of two numbers of one kind, as CEL compares them.
  private static func compare(_ a: Value, _ b: Value) -> (less: Bool, greaterOrEqual: Bool)? {
    switch (a, b) {
    case (.int(let x), .int(let y)): (x < y, x >= y)
    case (.uint(let x), .uint(let y)): (x < y, x >= y)
    case (.double(let x), .double(let y)): (x < y, x >= y)
    default: nil
    }
  }

  // MARK: Strings and bytes

  private func string(_ field: String, _ name: String, _ rule: Compiler.Rule) throws(RuleError)
    -> Outcome?
  {
    switch field {
    case "len":
      return try size(
        rule, .characters, .exact, field, "must be %s characters",
        expression: "uint(this.size()) != rules.len")
    case "min_len":
      return try size(
        rule, .characters, .min, field, "must be at least %s characters",
        expression: "uint(this.size()) < rules.min_len")
    case "max_len":
      return try size(
        rule, .characters, .max, field, "must be at most %s characters",
        expression: "uint(this.size()) > rules.max_len")
    case "len_bytes":
      return try size(
        rule, .utf8, .exact, field, "must be %s bytes",
        expression: "uint(bytes(this).size()) != rules.len_bytes")
    case "min_bytes":
      return try size(
        rule, .utf8, .min, field, "must be at least %s bytes",
        expression: "uint(bytes(this).size()) < rules.min_bytes")
    case "max_bytes":
      return try size(
        rule, .utf8, .max, field, "must be at most %s bytes",
        expression: "uint(bytes(this).size()) > rules.max_bytes")
    case "prefix":
      return try part(
        rule, field, "!this.startsWith(rules.prefix)", "does not have prefix `%s`",
        NativeCheck.lacksPrefix)
    case "suffix":
      return try part(
        rule, field, "!this.endsWith(rules.suffix)", "does not have suffix `%s`",
        NativeCheck.lacksSuffix)
    case "contains":
      return try part(
        rule, field, "!this.contains(rules.contains)", "does not contain substring `%s`",
        NativeCheck.lacksPart)
    case "not_contains":
      return try part(
        rule, field, "this.contains(rules.not_contains)", "contains substring `%s`",
        NativeCheck.hasPart)
    case "uri_ref":
      guard name == field, rule.expression == "!rules.uri_ref || this.isUriRef()" else {
        return nil
      }
      return try flag(field, .notFormat(.uriRef, emptyPasses: false), rule)
    default:
      guard let (call, format) = NativeBuilder.formats[field] else { return nil }
      if name == field {
        guard rule.expression == "!rules.\(field) || this == '' || \(call)" else { return nil }
        return try flag(field, .notFormat(format, emptyPasses: true), rule)
      }
      guard name == "\(field)_empty", rule.expression == "!rules.\(field) || this != ''" else {
        return nil
      }
      return try flag(field, .empty, rule)
    }
  }

  /// The well-known string formats whose rules fail on an invalid string and, by another rule, an
  /// empty one: the call that checks a string, and the format it checks.
  private static let formats: [String: (String, StringFormat)] = [
    "email": ("this.isEmail()", .email),
    "hostname": ("this.isHostname()", .hostname),
    "ip": ("this.isIp()", .ip(version: 0)),
    "ipv4": ("this.isIp(4)", .ip(version: 4)),
    "ipv6": ("this.isIp(6)", .ip(version: 6)),
    "uri": ("this.isUri()", .uri),
    "address": ("this.isHostname() || this.isIp()", .address),
    "uuid": (
      "this.matches('^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$')",
      .uuid
    ),
    "tuuid": ("this.matches('^[0-9a-fA-F]{32}$')", .tuuid),
    "ulid": ("this.matches('^[0-7][0-9A-HJKMNP-TV-Za-hjkmnp-tv-z]{25}$')", .ulid),
    "ip_with_prefixlen": ("this.isIpPrefix()", .ipPrefix(version: 0, strict: false)),
    "ipv4_with_prefixlen": ("this.isIpPrefix(4)", .ipPrefix(version: 4, strict: false)),
    "ipv6_with_prefixlen": ("this.isIpPrefix(6)", .ipPrefix(version: 6, strict: false)),
    "ip_prefix": ("this.isIpPrefix(true)", .ipPrefix(version: 0, strict: true)),
    "ipv4_prefix": ("this.isIpPrefix(4, true)", .ipPrefix(version: 4, strict: true)),
    "ipv6_prefix": ("this.isIpPrefix(6, true)", .ipPrefix(version: 6, strict: true)),
    "host_and_port": ("this.isHostAndPort(true)", .hostAndPort),
  ]

  private func bytes(_ field: String, _ name: String, _ rule: Compiler.Rule) throws(RuleError)
    -> Outcome?
  {
    switch field {
    case "len":
      return try size(rule, .count, .exact, field, "must be %s bytes")
    case "min_len":
      return try size(rule, .count, .min, field, "must be at least %s bytes")
    case "max_len":
      return try size(rule, .count, .max, field, "must be at most %s bytes")
    case "prefix":
      return try part(
        rule, field, "!this.startsWith(rules.prefix)", "does not have prefix %x",
        NativeCheck.lacksPrefix)
    case "suffix":
      return try part(
        rule, field, "!this.endsWith(rules.suffix)", "does not have suffix %x",
        NativeCheck.lacksSuffix)
    case "contains":
      return try part(
        rule, field, "!this.contains(rules.contains)", "does not contain %x", NativeCheck.lacksPart)
    case "ip", "ipv4", "ipv6", "uuid":
      let sizes = ["ip": [4, 16], "ipv4": [4], "ipv6": [16], "uuid": [16]][field]!
      if name == field {
        let allowed = sizes.map { " || this.size() == \($0)" }.joined()
        guard rule.expression == "!rules.\(field) || this.size() == 0\(allowed)" else { return nil }
        return try flag(field, .notSize(sizes), rule)
      }
      guard name == "\(field)_empty", rule.expression == "!rules.\(field) || this.size() != 0"
      else {
        return nil
      }
      return try flag(field, .empty, rule)
    default:
      return nil
    }
  }

  // MARK: Shapes of rules

  /// `const`: `this != getField(rules, 'const') ? '<template>'.format(...) : ''`.
  private func const(_ rule: Compiler.Rule, _ template: String) throws(RuleError) -> Outcome? {
    guard
      rule.expression
        == "this != getField(rules, 'const') ? \(formatting(template, "getField(rules, 'const')"))"
    else { return nil }
    return try check(.notEqual(try value("const")), template, "const")
  }

  /// A size rule: `uint(this.size()) <op> rules.<field> ? '<template>'.format(...) : ''`, unless
  /// `expression` gives what comes before the `?`.
  private func size(
    _ rule: Compiler.Rule, _ measure: SizeMeasure, _ bound: SizeBound, _ field: String,
    _ template: String, expression: String? = nil
  ) throws(RuleError) -> Outcome? {
    let op =
      switch bound {
      case .exact: "!="
      case .min: "<"
      case .max: ">"
      }
    let condition = expression ?? "uint(this.size()) \(op) rules.\(field)"
    guard rule.expression == "\(condition) ? \(formatting(template, "rules.\(field)"))" else {
      return nil
    }
    guard case .uint(let limit) = try value(field) else { return nil }
    if bound == .min && limit == 0 {
      return .passes
    }
    return try check(.size(measure, bound, limit), template, field)
  }

  /// A prefix or substring rule: `<condition> ? '<template>'.format([rules.<field>]) : ''`.
  private func part(
    _ rule: Compiler.Rule, _ field: String, _ condition: String, _ template: String,
    _ make: ([UInt8]) -> NativeCheck
  ) throws(RuleError) -> Outcome? {
    guard rule.expression == "\(condition) ? \(formatting(template, "rules.\(field)"))" else {
      return nil
    }
    let bytes: [UInt8]
    switch try value(field) {
    case .string(let s): bytes = Array(s.utf8)
    case .bytes(let b): bytes = b
    default: return nil
    }
    return try check(make(bytes), template, field)
  }

  /// A rule set by a bool, such as `string.email`, which gives its static message: it cannot fail
  /// when the bool is false.
  private func flag(_ field: String, _ check: NativeCheck, _ rule: Compiler.Rule) throws(RuleError)
    -> Outcome
  {
    guard try value(field) == .bool(true) else { return .passes }
    let message =
      rule.message.isEmpty ? "\(quote(rule.expression)) returned false" : rule.message
    return .check(check, message: message)
  }

  /// A check whose message is `template` formatted with the values of the rules `fields`.
  private func check(_ check: NativeCheck, _ template: String, _ fields: String...)
    throws(RuleError) -> Outcome?
  {
    var args: [Value] = []
    for field in fields {
      args.append(try value(field))
    }
    guard let message = format(template, args) else { return nil }
    return .check(check, message: message)
  }

  /// The tail of an expression that gives `template` formatted with `args` on failure.
  private func formatting(_ template: String, _ args: String) -> String {
    "'\(template)'.format([\(args)]) : ''"
  }

  // MARK: Rules' values

  /// The value of a rule.
  private func value(_ name: String) throws(RuleError) -> Value {
    guard let field = typeRules.descriptor.fieldsByName[name] else {
      throw RuleError("\(typeRules.descriptor.fullName) has no field \(name)")
    }
    let value = typeRules.value(of: field)
    if case .error(let error) = value {
      throw RuleError("cannot read \(typeRules.descriptor.fullName): \(error.message)")
    }
    return value
  }

  /// The elements of a repeated rule.
  private func list(_ name: String) throws(RuleError) -> [Value] {
    guard case .list(let list) = try value(name) else {
      throw RuleError("\(typeRules.descriptor.fullName).\(name) is not a list")
    }
    return list.elements
  }
}
