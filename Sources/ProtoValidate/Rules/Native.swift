internal import CEL

/// A standard rule checked natively rather than as CEL, with the ID, message and rule path of the
/// CEL rule it replaces. It fails exactly when that rule's expression gives a violation, and its
/// message is the one the expression gives, which depends only on the rules' values.
struct NativeRule: Sendable {
  var check: NativeCheck
  var id: String
  var message: String
  var path: [FieldPathElement]

  /// Whether `value` breaks the rule.
  func fails(_ value: Value) throws(EvaluationFailure) -> Bool {
    guard let failed = check.fails(value) else {
      throw .runtime("error evaluating \(id): no such overload")
    }
    switch failed {
    case .success(let failed):
      return failed
    case .failure(let error):
      throw .runtime("error evaluating \(id): \(error.message)")
    }
  }
}

/// What a native rule checks. Each case fails when its value is not as the rule says.
enum NativeCheck: Sendable {
  /// `const`: fails unless the value equals this one.
  case notEqual(Value)
  /// `in`: fails unless the value is one of these.
  case notIn([Value])
  /// `not_in`: fails if the value is one of these.
  case isIn([Value])
  /// `lt`, `lte`, `gt` and `gte`, alone or together.
  case range(NumericRange)
  /// `finite`: fails on NaN and infinities.
  case notFinite
  /// Lengths, sizes and counts: fails when the size is not the bound (`exact`), or is below (`min`)
  /// or above (`max`) it.
  case size(SizeMeasure, SizeBound, UInt64)
  /// `prefix`: fails unless a string's UTF-8, or bytes, start with these bytes.
  case lacksPrefix([UInt8])
  /// `suffix`: fails unless a string's UTF-8, or bytes, end with these bytes.
  case lacksSuffix([UInt8])
  /// `contains`: fails unless a string's UTF-8, or bytes, contain these bytes.
  case lacksPart([UInt8])
  /// `not_contains`: fails if a string's UTF-8 contains these bytes.
  case hasPart([UInt8])
  /// The `_empty` rules of well-known formats: fails on an empty string or empty bytes.
  case empty
  /// A well-known string format: fails on a string not in it, except an empty one when
  /// `emptyPasses`.
  case notFormat(StringFormat, emptyPasses: Bool)
  /// The IP and UUID rules of bytes: fails on bytes of a size other than these, except empty ones.
  case notSize([Int])
  /// `repeated.unique`: fails on a list with an element twice.
  case notUnique

  /// Whether `value` fails the check, an error if checking it fails, or `nil` if the check does
  /// not apply to a value of its type.
  func fails(_ value: Value) -> Result<Bool, EvalError>? {
    switch self {
    case .notEqual(let expected):
      return .success(value != expected)
    case .notIn(let values):
      return .success(!values.contains(value))
    case .isIn(let values):
      return .success(values.contains(value))
    case .range(let range):
      return range.fails(value).map(Result.success)
    case .notFinite:
      guard case .double(let d) = value else { return nil }
      return .success(!d.isFinite)
    case .size(let measure, let bound, let limit):
      guard let size = measure.size(of: value) else { return nil }
      switch bound {
      case .exact: return .success(size != limit)
      case .min: return .success(size < limit)
      case .max: return .success(size > limit)
      }
    case .lacksPrefix(let prefix):
      return withBytes(value) { $0.starts(with: prefix) }.map { .success(!$0) }
    case .lacksSuffix(let suffix):
      return withBytes(value) { $0.reversed().starts(with: suffix.reversed()) }.map {
        .success(!$0)
      }
    case .lacksPart(let part):
      return withBytes(value) { NativeCheck.contains($0, part) }.map { .success(!$0) }
    case .hasPart(let part):
      return withBytes(value) { NativeCheck.contains($0, part) }.map(Result.success)
    case .empty:
      return withBytes(value) { $0.isEmpty }.map(Result.success)
    case .notFormat(let format, let emptyPasses):
      guard case .string(let s) = value else { return nil }
      if emptyPasses && s.utf8.isEmpty {
        return .success(false)
      }
      return .success(!format.matches(s))
    case .notSize(let sizes):
      guard case .bytes(let bytes) = value else { return nil }
      return .success(!bytes.isEmpty && !sizes.contains(bytes.count))
    case .notUnique:
      guard case .list(let list) = value else { return nil }
      switch ProtoValidateLibrary.isUnique(list) {
      case .bool(let unique): return .success(!unique)
      case .error(let error): return .failure(error)
      default: return nil
      }
    }
  }

  /// `body` of a string's UTF-8 or of bytes, or `nil` for other values.
  private func withBytes<R>(_ value: Value, _ body: (UnsafeBufferPointer<UInt8>) -> R) -> R? {
    switch value {
    case .string(var s): s.withUTF8(body)
    case .bytes(let b): b.withUnsafeBufferPointer(body)
    default: nil
    }
  }

  /// Whether `part` occurs in `bytes`.
  private static func contains(_ bytes: UnsafeBufferPointer<UInt8>, _ part: [UInt8]) -> Bool {
    guard let first = part.first else { return true }
    guard part.count <= bytes.count else { return false }
    for start in 0...(bytes.count - part.count)
    where bytes[start] == first
      && UnsafeBufferPointer(rebasing: bytes[start..<(start + part.count)]).elementsEqual(part)
    {
      return true
    }
    return false
  }
}

/// What a size rule measures.
enum SizeMeasure: Sendable {
  /// A string's code points, as CEL's `size` counts them.
  case characters
  /// A string's UTF-8 bytes.
  case utf8
  /// The bytes of bytes, the elements of a list or the entries of a map.
  case count

  func size(of value: Value) -> UInt64? {
    switch (self, value) {
    case (.characters, .string(let s)): UInt64(s.unicodeScalars.count)
    case (.utf8, .string(let s)): UInt64(s.utf8.count)
    case (.count, .bytes(let b)): UInt64(b.count)
    case (.count, .list(let l)): UInt64(l.count)
    case (.count, .map(let m)): UInt64(m.count)
    default: nil
    }
  }
}

/// How a size compares with a size rule's bound.
enum SizeBound: Sendable {
  case exact, min, max
}

/// The numeric rules `lt`, `lte`, `gt` and `gte`: one of their expressions, which fails as `shape`
/// says, with the value of the rule `gt` or `gte` as `lower` and of `lt` or `lte` as `upper` (a
/// bound the shape does not read is either one). NaN fails them all, as the float and double
/// expressions say; ints and uints cannot be NaN.
struct NumericRange: Sendable {
  enum Shape: Sendable {
    case lt, lte, gt, gte
    case gtLt, gtLtExclusive, gtLte, gtLteExclusive
    case gteLt, gteLtExclusive, gteLte, gteLteExclusive
  }

  var shape: Shape
  var lower: Value
  var upper: Value

  /// Whether `value` fails, or `nil` if it is not of the rules' type.
  func fails(_ value: Value) -> Bool? {
    switch (value, lower, upper) {
    case (.int(let x), .int(let l), .int(let u)):
      return fails(x, l, u)
    case (.uint(let x), .uint(let l), .uint(let u)):
      return fails(x, l, u)
    case (.double(let x), .double(let l), .double(let u)):
      return x.isNaN || fails(x, l, u)
    default:
      return nil
    }
  }

  private func fails<T: Comparable>(_ x: T, _ l: T, _ u: T) -> Bool {
    switch shape {
    case .lt: x >= u
    case .lte: x > u
    case .gt: x <= l
    case .gte: x < l
    case .gtLt: x >= u || x <= l
    case .gtLtExclusive: u <= x && x <= l
    case .gtLte: x > u || x <= l
    case .gtLteExclusive: u < x && x <= l
    case .gteLt: x >= u || x < l
    case .gteLtExclusive: u <= x && x < l
    case .gteLte: x > u || x < l
    case .gteLteExclusive: u < x && x < l
    }
  }
}

/// The well-known string formats checked natively.
enum StringFormat: Sendable {
  case email, hostname, uri, uriRef, address, uuid, tuuid, ulid
  case ip(version: Int64)
  case ipPrefix(version: Int64, strict: Bool)
  case hostAndPort

  func matches(_ s: String) -> Bool {
    switch self {
    case .email: Net.isEmail(s)
    case .hostname: Net.isHostname(s)
    case .uri: URI.isURI(s)
    case .uriRef: URI.isURIRef(s)
    case .address: Net.isHostname(s) || Net.isIP(s, 0)
    case .ip(let version): Net.isIP(s, version)
    case .ipPrefix(let version, let strict): Net.isIPPrefix(s, version, strict)
    case .hostAndPort: Net.isHostAndPort(s, true)
    case .uuid: StringFormat.isUUID(s)
    case .tuuid: s.utf8.count == 32 && s.utf8.allSatisfy(StringFormat.isHex)
    case .ulid: StringFormat.isULID(s)
    }
  }

  /// `^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$`
  private static func isUUID(_ s: String) -> Bool {
    guard s.utf8.count == 36 else { return false }
    for (i, c) in s.utf8.enumerated() {
      let valid = i == 8 || i == 13 || i == 18 || i == 23 ? c == UInt8(ascii: "-") : isHex(c)
      if !valid { return false }
    }
    return true
  }

  /// `^[0-7][0-9A-HJKMNP-TV-Za-hjkmnp-tv-z]{25}$`
  private static func isULID(_ s: String) -> Bool {
    guard s.utf8.count == 26 else { return false }
    for (i, c) in s.utf8.enumerated() {
      if i == 0 {
        guard (UInt8(ascii: "0")...UInt8(ascii: "7")).contains(c) else { return false }
        continue
      }
      let lower = c | 0x20
      let valid =
        (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(c)
        || ((UInt8(ascii: "a")...UInt8(ascii: "z")).contains(lower)
          && ![UInt8(ascii: "i"), UInt8(ascii: "l"), UInt8(ascii: "o"), UInt8(ascii: "u")].contains(
            lower))
      if !valid { return false }
    }
    return true
  }

  private static func isHex(_ c: UInt8) -> Bool {
    (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(c)
      || (UInt8(ascii: "a")...UInt8(ascii: "f")).contains(c)
      || (UInt8(ascii: "A")...UInt8(ascii: "F")).contains(c)
  }
}
