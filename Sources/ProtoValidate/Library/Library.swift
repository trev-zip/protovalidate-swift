// Copyright 2023-2026 Buf Technologies, Inc.
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//      http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.
//
// Ported from protovalidate-go cel/library.go: the functions protovalidate adds to rules'
// expressions beyond the CEL specification's standard definitions.

internal import CEL
internal import CELExtensions

/// The CEL environment of rules' expressions: the standard library, the strings extension,
/// cross-type numeric comparisons, `now`, and protovalidate's functions: `unique`, `getField`,
/// `isNan`, `isInf`, `isHostname`, `isEmail`, `isIp`, `isIpPrefix`, `isUri`, `isUriRef`,
/// `isHostAndPort`, and `contains`, `startsWith` and `endsWith` on bytes too.
enum ProtoValidateLibrary {
  /// The options of the environment, whose message types `provider` resolves.
  static func options(provider: PoolTypeProvider) -> [Environment.Option] {
    [
      .typeProvider(provider),
      .crossTypeNumericComparisons(true),
      .library(.strings),
      .variable("now", .timestamp),
      .function(
        "unique",
        uniqueOverload(.bool), uniqueOverload(.int), uniqueOverload(.uint), uniqueOverload(.double),
        uniqueOverload(.string), uniqueOverload(.bytes)),
      .function(
        "getField",
        .overload(
          "get_field_any_string", argumentTypes: [.dyn, .string], resultType: .dyn,
          .binaryBinding(getField))),
      .function(
        "isNan",
        .memberOverload(
          "double_is_nan_bool", argumentTypes: [.double], resultType: .bool,
          .unaryBinding { value in
            guard case .double(let d) = value else { return noSuchOverload }
            return .bool(d.isNaN)
          })),
      .function(
        "isInf",
        .memberOverload(
          "double_is_inf_bool", argumentTypes: [.double], resultType: .bool,
          .unaryBinding { value in
            guard case .double(let d) = value else { return noSuchOverload }
            return .bool(d.isInfinite)
          }),
        .memberOverload(
          "double_int_is_inf_bool", argumentTypes: [.double, .int], resultType: .bool,
          .binaryBinding { value, sign in
            guard case .double(let d) = value, case .int(let s) = sign else {
              return noSuchOverload
            }
            return .bool(isInf(d, s))
          })),
      .function(
        "isHostname",
        .memberOverload(
          "string_is_hostname_bool", argumentTypes: [.string], resultType: .bool,
          .unaryBinding { stringPredicate($0, Net.isHostname) })),
      .function(
        "isEmail",
        .memberOverload(
          "string_is_email_bool", argumentTypes: [.string], resultType: .bool,
          .unaryBinding { stringPredicate($0, Net.isEmail) })),
      .function(
        "isIp",
        .memberOverload(
          "string_is_ip_bool", argumentTypes: [.string], resultType: .bool,
          .unaryBinding { stringPredicate($0) { Net.isIP($0, 0) } }),
        .memberOverload(
          "string_int_is_ip_bool", argumentTypes: [.string, .int], resultType: .bool,
          .binaryBinding { value, version in
            guard case .string(let s) = value, case .int(let v) = version else {
              return .bool(false)
            }
            return .bool(Net.isIP(s, v))
          })),
      .function(
        "isIpPrefix",
        .memberOverload(
          "string_is_ip_prefix_bool", argumentTypes: [.string], resultType: .bool,
          .unaryBinding { stringPredicate($0) { Net.isIPPrefix($0, 0, false) } }),
        .memberOverload(
          "string_int_is_ip_prefix_bool", argumentTypes: [.string, .int], resultType: .bool,
          .binaryBinding { value, version in
            guard case .string(let s) = value, case .int(let v) = version else {
              return .bool(false)
            }
            return .bool(Net.isIPPrefix(s, v, false))
          }),
        .memberOverload(
          "string_bool_is_ip_prefix_bool", argumentTypes: [.string, .bool], resultType: .bool,
          .binaryBinding { value, strict in
            guard case .string(let s) = value, case .bool(let b) = strict else {
              return .bool(false)
            }
            return .bool(Net.isIPPrefix(s, 0, b))
          }),
        .memberOverload(
          "string_int_bool_is_ip_prefix_bool", argumentTypes: [.string, .int, .bool],
          resultType: .bool,
          .functionBinding { args in
            guard args.count == 3, case .string(let s) = args[0], case .int(let v) = args[1],
              case .bool(let b) = args[2]
            else { return .bool(false) }
            return .bool(Net.isIPPrefix(s, v, b))
          })),
      .function(
        "isUri",
        .memberOverload(
          "string_is_uri_bool", argumentTypes: [.string], resultType: .bool,
          .unaryBinding { stringPredicate($0, URI.isURI) })),
      .function(
        "isUriRef",
        .memberOverload(
          "string_is_uri_ref_bool", argumentTypes: [.string], resultType: .bool,
          .unaryBinding { stringPredicate($0, URI.isURIRef) })),
      .function(
        "isHostAndPort",
        .memberOverload(
          "string_bool_is_host_and_port_bool", argumentTypes: [.string, .bool], resultType: .bool,
          .binaryBinding { value, portRequired in
            guard case .string(let s) = value, case .bool(let p) = portRequired else {
              return .bool(false)
            }
            return .bool(Net.isHostAndPort(s, p))
          })),
      .function(
        "contains",
        .memberOverload(
          "contains_bytes", argumentTypes: [.bytes, .bytes], resultType: .bool,
          .binaryBinding { bytesPredicate($0, $1, containsBytes) })),
      .function(
        "startsWith",
        .memberOverload(
          "starts_with_bytes", argumentTypes: [.bytes, .bytes], resultType: .bool,
          .binaryBinding { bytesPredicate($0, $1) { $0.starts(with: $1) } })),
      .function(
        "endsWith",
        .memberOverload(
          "ends_with_bytes", argumentTypes: [.bytes, .bytes], resultType: .bool,
          .binaryBinding { bytesPredicate($0, $1) { $0.reversed().starts(with: $1.reversed()) } })),
    ]
  }

  static let noSuchOverload = Value.error(EvalError("no such overload"))

  /// `list.unique()` for lists of `type`.
  private static func uniqueOverload(_ type: CELType) -> FunctionDecl.Option {
    .memberOverload(
      "\(type)_unique_bool", argumentTypes: [.list(type)], resultType: .bool,
      .unaryBinding { value in
        guard case .list(let list) = value else { return noSuchOverload }
        return isUnique(list)
      })
  }

  /// Whether a list's elements are all different. NaN differs even from itself, and 0.0 equals
  /// -0.0, as in protovalidate-go.
  static func isUnique(_ list: any ListValue) -> Value {
    let count = list.count
    if count <= 1 {
      return .bool(true)
    }
    var keys = Set<MapKey>()
    var doubles = Set<UInt64>()
    var bytes = Set<[UInt8]>()
    // A list's elements are of one type, so one set holds them all.
    switch list.element(at: 0) {
    case .double: doubles.reserveCapacity(count)
    case .bytes: bytes.reserveCapacity(count)
    default: keys.reserveCapacity(count)
    }
    for i in 0..<count {
      let element = list.element(at: i)
      let inserted: Bool
      switch element {
      case .double(let d):
        if d.isNaN { continue }
        inserted = doubles.insert((d == 0 ? 0 : d).bitPattern).inserted
      case .bytes(let b):
        inserted = bytes.insert(b).inserted
      default:
        guard let key = MapKey(element) else {
          return .error(EvalError("unique: unsupported element type \(element.runtimeTypeName)"))
        }
        inserted = keys.insert(key).inserted
      }
      if !inserted {
        return .bool(false)
      }
    }
    return .bool(true)
  }

  /// A message's field, or a map's value, by name.
  private static func getField(_ object: Value, _ name: Value) -> Value {
    guard case .string(let fieldName) = name else { return noSuchOverload }
    switch object {
    case .object(let message):
      return message.field(fieldName)
    case .map(let map):
      return map.value(forKey: .string(fieldName)) ?? .error(EvalError("no such key: \(fieldName)"))
    default:
      return .error(EvalError("unsupported conversion from \(object.runtimeTypeName)"))
    }
  }

  /// `math.IsInf(d, sign)`: infinite of either sign, or of the sign's sign.
  static func isInf(_ d: Double, _ sign: Int64) -> Bool {
    if sign > 0 { return d == .infinity }
    if sign < 0 { return d == -.infinity }
    return d.isInfinite
  }

  private static func stringPredicate(_ value: Value, _ predicate: (String) -> Bool) -> Value {
    guard case .string(let s) = value else { return .bool(false) }
    return .bool(predicate(s))
  }

  private static func bytesPredicate(
    _ value: Value, _ other: Value, _ predicate: ([UInt8], [UInt8]) -> Bool
  ) -> Value {
    guard case .bytes(let a) = value, case .bytes(let b) = other else { return noSuchOverload }
    return .bool(predicate(a, b))
  }

  /// Whether `part` occurs in `bytes`.
  static func containsBytes(_ bytes: [UInt8], _ part: [UInt8]) -> Bool {
    if part.isEmpty { return true }
    guard part.count <= bytes.count else { return false }
    for start in 0...(bytes.count - part.count)
    where bytes[start..<(start + part.count)].elementsEqual(part) {
      return true
    }
    return false
  }
}
