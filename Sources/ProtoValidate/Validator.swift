internal import CEL
internal import ProtoWire
internal import Synchronization

/// Checks protobuf messages, in their encoded form, against the `buf.validate` rules of their
/// descriptors.
///
/// Messages are described by a `FileDescriptorSet` that includes `buf/validate/validate.proto`
/// (`protoc --include_imports --descriptor_set_out`, or `buf build -o`), so any protobuf library's
/// messages can be checked. A message type's rules are compiled once, the first time it is seen,
/// and checking a message decodes only the fields its rules read.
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
  private let compiled = Mutex<[String: CompiledType]>([:])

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
    guard let descriptor = pool.message(typeName) else {
      throw CompilationError("unknown message type: \(typeName)")
    }
    let plans = Compiler(pool: pool, environments: environments).compile(descriptor)
    let type = CompiledType(typeName: typeName, descriptor: descriptor, plans: plans, pool: pool)
    return compiled.withLock { cache in
      if let raced = cache[typeName] {
        return raced
      }
      cache[typeName] = type
      return type
    }
  }

  /// Checks an encoded message of the type `typeName`, compiling its rules the first time.
  ///
  /// - Throws: ``ValidationError`` with the rules the message breaks, ``CompilationError`` if its
  ///   rules cannot be compiled, or ``RuntimeError`` if they cannot be evaluated or the message
  ///   cannot be decoded.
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

  /// Whether the type has any rules to check, its own or those of the types it contains. Without
  /// any, ``validate(_:)-(ArraySlice<UInt8>)`` passes every message without decoding it, so a caller
  /// can skip checking the type's messages altogether. A rule that cannot be compiled is a rule to
  /// check, as it fails the messages that reach it.
  public var hasRules: Bool {
    !plans.messages[0].isEmpty
  }

  /// Checks an encoded message of the type.
  ///
  /// - Throws: ``ValidationError`` with the rules the message breaks, ``CompilationError`` if its
  ///   rules cannot be compiled, or ``RuntimeError`` if they cannot be evaluated or the message
  ///   cannot be decoded.
  public func validate(_ encoded: [UInt8]) throws {
    try validate(encoded[...])
  }

  /// Checks an encoded message of the type.
  ///
  /// - Throws: ``ValidationError`` with the rules the message breaks, ``CompilationError`` if its
  ///   rules cannot be compiled, or ``RuntimeError`` if they cannot be evaluated or the message
  ///   cannot be decoded.
  public func validate(_ encoded: ArraySlice<UInt8>) throws {
    try validate(encoded, now: NowClock())
  }

  func validate(_ encoded: ArraySlice<UInt8>, now: NowClock) throws {
    guard hasRules else { return }
    let message: MessageValue
    do {
      message = try MessageValue(pool: pool, descriptor: descriptor, bytes: encoded)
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
