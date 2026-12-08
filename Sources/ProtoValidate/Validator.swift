internal import CEL
internal import ProtoWire
internal import Synchronization

/// Checks protobuf messages, in their encoded form, against the `buf.validate` rules of their
/// descriptors.
///
/// Messages are described by a `FileDescriptorSet` that includes `buf/validate/validate.proto`
/// (`protoc --include_imports --descriptor_set_out`, or `buf build -o`), so any protobuf library's
/// messages can be checked. A message type's rules are compiled once, the first time it is seen,
/// and checking a message decodes only the fields its rules read. Every string a message holds that
/// must be valid UTF-8 is checked for it all the same, as protobuf checks it when it parses.
///
/// ```swift
/// let validator = try Validator(descriptorSet: bytes)
/// let users = try validator.compile("example.v1.User")
/// try users.validate(encoded)  // throws ValidationError, CompilationError or RuntimeError
/// ```
///
/// A validator and its compiled types are `Sendable`: one validator can check messages from any
/// number of tasks at once.
public final class Validator: Sendable {
  let pool: DescriptorPool
  let environments: EnvironmentCache
  let compiled = Mutex<[String: CompiledType]>([:])

  /// A validator of the types in an encoded `FileDescriptorSet`.
  public convenience init(descriptorSet: [UInt8]) throws(DescriptorSetError) {
    try self.init(descriptorSet: descriptorSet[...])
  }

  /// A validator of the types in an encoded `FileDescriptorSet`.
  public init(descriptorSet: ArraySlice<UInt8>) throws(DescriptorSetError) {
    pool = try DescriptorPool(descriptorSet: descriptorSet)
    environments = try EnvironmentCache(provider: PoolTypeProvider(pool: pool))
  }

  /// The compiled rules of the message type `typeName`, such as `example.v1.User`, and of the types
  /// it contains, compiled the first time they are asked for.
  ///
  /// Rules that cannot be compiled, such as a CEL expression that does not parse, do not fail
  /// compilation: they fail the messages that reach them with a ``CompilationError``.
  ///
  /// - Throws: ``CompilationError`` if the descriptor set has no such message type.
  public func compile(_ typeName: String) throws(CompilationError) -> CompiledType {
    if let cached = compiled.withLock({ $0[typeName] }) {
      return cached
    }
    let type = try compileUncached(typeName)
    return compiled.withLock { cache in
      if let raced = cache[typeName] {
        return raced
      }
      cache[typeName] = type
      return type
    }
  }

  /// The compiled rules of the message type `typeName`, compiled again rather than taken from the
  /// cache, and not added to it: what the benchmarks time as compiling a type. The CEL environments
  /// the rules are checked in are still the validator's, made once for each set of variables.
  ///
  /// Unless `optimized`, every rule is compiled as its CEL expression, with nothing checked
  /// natively or folded in, and every variable bound: what the tests check the optimized rules
  /// against.
  package func compileUncached(_ typeName: String, optimized: Bool = true)
    throws(CompilationError)
    -> CompiledType
  {
    guard let descriptor = pool.message(typeName) else {
      throw CompilationError("unknown message type: \(typeName)")
    }
    let plans = Compiler(pool: pool, environments: environments, optimized: optimized)
      .compile(descriptor)
    return CompiledType(
      typeName: typeName, descriptor: descriptor, plans: plans, pool: pool,
      utf8Node: pool.utf8Plan.types[typeName])
  }

  /// Checks an encoded message of the type `typeName`, compiling its rules the first time.
  ///
  /// - Throws: ``ValidationError`` with the rules the message breaks, ``CompilationError`` if its
  ///   rules cannot be compiled, or ``RuntimeError`` if they cannot be evaluated, the message
  ///   cannot be decoded, or a string it holds that must be valid UTF-8 is not.
  public func validate(_ typeName: String, _ encoded: [UInt8]) throws {
    try compile(typeName).validate(encoded)
  }
}

/// The compiled rules of a message type.
public struct CompiledType: Sendable {
  /// The message type's full name.
  public let typeName: String
  let descriptor: MessageDescriptor
  let plans: Plans
  let pool: DescriptorPool
  /// The type's node in the pool's ``UTF8Plan``, if its messages can hold a string that must be
  /// valid UTF-8, as proto3 strings and editions strings with `utf8_validation = VERIFY` must.
  let utf8Node: Int?

  /// Whether the type has any rules to check, its own or those of the types it contains. A rule
  /// that cannot be compiled is a rule to check, as it fails the messages that reach it.
  ///
  /// Without any, ``validate(_:)-(ArraySlice<UInt8>)`` checks only that the strings a message holds
  /// that must be valid UTF-8 are, as protobuf checks them when it parses, and passes a message of
  /// a type that can hold none without reading it. A caller that has parsed a message with such a
  /// parser can skip checking the messages of a type without rules.
  public var hasRules: Bool {
    !plans.messages[0].isEmpty
  }

  /// Checks an encoded message of the type.
  ///
  /// Every string the message holds that must be valid UTF-8 is checked, whether or not a rule
  /// reads it, so the message fails as protobuf fails to parse it. Other malformed wire data fails
  /// only where it is read.
  ///
  /// - Throws: ``ValidationError`` with the rules the message breaks, ``CompilationError`` if its
  ///   rules cannot be compiled, or ``RuntimeError`` if they cannot be evaluated, the message
  ///   cannot be decoded, or a string it holds that must be valid UTF-8 is not.
  public func validate(_ encoded: [UInt8]) throws {
    try validate(encoded[...])
  }

  /// Checks an encoded message of the type.
  ///
  /// Every string the message holds that must be valid UTF-8 is checked, whether or not a rule
  /// reads it, so the message fails as protobuf fails to parse it. Other malformed wire data fails
  /// only where it is read.
  ///
  /// - Throws: ``ValidationError`` with the rules the message breaks, ``CompilationError`` if its
  ///   rules cannot be compiled, or ``RuntimeError`` if they cannot be evaluated, the message
  ///   cannot be decoded, or a string it holds that must be valid UTF-8 is not.
  public func validate(_ encoded: ArraySlice<UInt8>) throws {
    try validate(encoded, now: NowClock())
  }

  func validate(_ encoded: ArraySlice<UInt8>, now: NowClock) throws {
    let check = UTF8Check(plan: pool.utf8Plan)
    guard hasRules else {
      guard let utf8Node else { return }
      do {
        try check.check(encoded, node: utf8Node)
      } catch {
        throw RuntimeError(error.message)
      }
      return
    }
    let message: MessageValue
    do {
      message = try MessageValue(pool: pool, descriptor: descriptor, bytes: encoded)
      // Before the rules, as a parser refuses the message before it can be validated.
      if let utf8Node {
        try check.check(message, node: utf8Node)
      }
    } catch {
      throw RuntimeError(error.message)
    }
    var violations: [Violation] = []
    do {
      try Evaluator(plans: plans, pool: pool, now: now).message(0, message, into: &violations)
    } catch .compilation(let message) {
      throw CompilationError(message)
    } catch .runtime(let message) {
      throw RuntimeError(message)
    }
    if !violations.isEmpty {
      throw ValidationError(violations: violations)
    }
  }
}

/// A message that breaks rules.
public struct ValidationError: Error, Sendable, Hashable, CustomStringConvertible {
  /// The rules it breaks.
  public var violations: [Violation]

  /// Creates an error.
  public init(violations: [Violation]) {
    self.violations = violations
  }

  public var description: String {
    "validation error:" + violations.map { "\n - \($0)" }.joined()
  }
}

/// Rules that cannot be compiled, such as a CEL expression that does not parse or does not give a
/// bool or a string, or rules for the wrong type of field.
public struct CompilationError: Error, Sendable, Hashable, CustomStringConvertible {
  /// What is wrong with them.
  public var message: String

  /// Creates an error.
  public init(_ message: String) {
    self.message = message
  }

  public var description: String { "compilation error: \(message)" }
}

/// Rules that cannot be evaluated, such as an expression that fails, or a message that cannot be
/// decoded.
public struct RuntimeError: Error, Sendable, Hashable, CustomStringConvertible {
  /// What went wrong.
  public var message: String

  /// Creates an error.
  public init(_ message: String) {
    self.message = message
  }

  public var description: String { "runtime error: \(message)" }
}
