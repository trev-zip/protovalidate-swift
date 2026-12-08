internal import CEL

/// The compiled rules of a message type and the types it contains: a plan per type, which the
/// evaluator follows, addressed by index so that recursive types refer to themselves.
///
/// Rules that cannot be compiled are kept as errors in the plan of their message or field, which
/// validation reports when it reaches them. Types that have nothing to check, however deep, are
/// left out.
struct Plans: Sendable {
  var messages: [MessagePlan]
}

/// A message type's plan: its message rules (CEL expressions, oneof rules), its oneofs that are
/// required, and a plan per field.
struct MessagePlan: Sendable {
  var typeName: String
  var error: String?
  var cel: [RuleProgram] = []
  var oneofs: [OneofPlan] = []
  var fields: [FieldPlan] = []

  /// Whether the plan checks nothing, so that its messages need not be decoded.
  var isEmpty: Bool {
    error == nil && cel.isEmpty && oneofs.isEmpty && fields.isEmpty
  }
}

/// A oneof rule.
enum OneofPlan: Sendable {
  /// A `buf.validate.MessageRules.oneof` rule over fields, which at most one may be set (exactly
  /// one if it is required).
  case messageOneof(names: [String], fields: [FieldDescriptor], required: Bool)
  /// A oneof that `buf.validate.OneofRules.required` requires one of the members of.
  case required(name: String, members: [FieldDescriptor])
}

/// How a field is ignored, as `buf.validate.Ignore` numbers it.
enum Ignore: Int64, Sendable {
  case unspecified = 0
  case ifZeroValue = 1
  case always = 3
}

/// A field's plan: whether it is required, how it is ignored, and the evaluations of its value.
struct FieldPlan: Sendable {
  var field: FieldDescriptor
  var element: FieldPathElement
  var isAny: Bool
  var required: Bool
  var requiredPath: [FieldPathElement]
  var ignore: Ignore
  var hasPresence: Bool
  var error: String?
  var value: ValuePlan
}

/// The evaluations of a value: a field's, or an item, key or value of one.
struct ValuePlan: Sendable {
  /// The rules of the value itself.
  var rules: [Evaluation] = []
  /// The rules of the message it is, its type's.
  var nested: [Evaluation] = []
  /// Whether the value is skipped when it is its type's zero value (`zero`).
  var ignoreEmpty = false
  var zero: Value

  var isEmpty: Bool { rules.isEmpty && nested.isEmpty }
}

/// An evaluation of a value. `element` is the field path element of the value's field (none for
/// items, keys and values, whose element their list or map adds), and `prefix` the rule path to
/// the rules of items, keys and values.
indirect enum Evaluation: Sendable {
  /// Rules of the value, in order: CEL programs with the value as `this`, and standard rules
  /// checked natively.
  case rules(element: FieldPathElement?, prefix: [FieldPathElement], [RuleCheck])
  /// The plan of the message type the value is, by index.
  case embedded(element: FieldPathElement?, plan: Int)
  /// An enum's `defined_only`: the value must be one of `numbers`.
  case definedEnum(element: FieldPathElement?, path: [FieldPathElement], numbers: Set<Int32>)
  /// An Any's `in` and `not_in`, read from its type URL.
  case any(
    element: FieldPathElement?, prefix: [FieldPathElement], inPath: [FieldPathElement],
    in: [String],
    notInPath: [FieldPathElement], notIn: [String])
  /// The items of a repeated field.
  case items(element: FieldPathElement?, prefix: [FieldPathElement], ValuePlan)
  /// The keys and values of a map field.
  case pairs(
    element: FieldPathElement?, prefix: [FieldPathElement], keyType: FieldType,
    valueType: FieldType,
    keys: ValuePlan, values: ValuePlan)
}

/// A rule of a value: its CEL program, or a native check of a standard rule that gives exactly the
/// violations of the program it replaces.
enum RuleCheck: Sendable {
  case cel(RuleProgram)
  case native(NativeRule)
}

/// A rule's CEL program, with the rule's ID, message and expression, and the path of the rule.
struct RuleProgram: Sendable {
  var program: Program
  var id: String
  var message: String
  var expression: String
  var path: [FieldPathElement]
  /// Whether the program may read `now`, which is bound only for programs that may.
  var readsNow: Bool
}
