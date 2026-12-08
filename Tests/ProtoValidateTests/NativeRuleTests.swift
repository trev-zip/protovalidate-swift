import CEL
import ProtoWire
import Testing

@testable import ProtoValidate

/// The standard rules checked natively, on the rules of Fixtures/native.proto: they must give
/// exactly what their CEL expressions give, compiled as they are, with nothing folded in.
@Suite struct NativeRuleTests {
  /// A message type of native.proto whose fields are all of one type, and messages of it with each
  /// of a set of values in all its fields.
  struct Messages: Sendable, CustomTestStringConvertible {
    var type: String
    var messages: [(label: String, bytes: [UInt8])]

    var testDescription: String { type }

    /// Messages with each value written to every field: a singular field holds it once, a wrapper
    /// field holds it in its wrapper, a repeated field twice, and a map field as a key and value.
    init<T>(
      _ type: String, _ values: [T], singular: ClosedRange<Int32>, wrapper: Int32? = nil,
      repeated: Int32? = nil, map: Int32? = nil,
      write: @escaping (inout WireWriter, Int32, T) -> Void
    ) {
      self.type = type
      messages = [("unset", [])]
      for value in values {
        let bytes = encode { writer in
          for number in singular {
            write(&writer, number, value)
          }
          if let wrapper {
            writer.writeMessageField(wrapper) { write(&$0, 1, value) }
          }
          if let repeated {
            write(&writer, repeated, value)
            write(&writer, repeated, value)
          }
          if let map {
            writer.writeMessageField(map) {
              write(&$0, 1, value)
              write(&$0, 2, value)
            }
          }
        }
        messages.append(("\(value)", bytes))
      }
    }
  }

  static let messages: [Messages] = [
    Messages(
      "native.v1.Int32s",
      [Int64(Int32.min), -11, -10, -1, 0, 1, 4, 5, 6, 9, 10, 11, Int64(Int32.max)],
      singular: 1...16, wrapper: 17, repeated: 18
    ) { $0.writeIntField($1, $2) },
    Messages(
      "native.v1.UInt64s", [0, 1, 4, 5, 6, 9, 10, 11, UInt64.max], singular: 1...7
    ) { $0.writeVarintField($1, $2) },
    Messages(
      "native.v1.SInt64s", [Int64.min, -11, -10, -6, -5, -4, 0, 9, 10, 11, Int64.max],
      singular: 1...5
    ) { $0.writeVarintField($1, zigZagEncode($2)) },
    Messages("native.v1.Doubles", doubles, singular: 1...19, wrapper: 20, repeated: 21) {
      $0.writeFixed64Field($1, $2.bitPattern)
    },
    Messages("native.v1.Floats", doubles.map(Float.init), singular: 1...6) {
      $0.writeFixed32Field($1, $2.bitPattern)
    },
    Messages("native.v1.Bools", [false, true], singular: 1...2, wrapper: 3) {
      $0.writeBoolField($1, $2)
    },
    Messages("native.v1.Strings", strings, singular: 1...33, wrapper: 34, repeated: 35, map: 36) {
      $0.writeStringField($1, $2)
    },
    Messages("native.v1.Bytes", bytes, singular: 1...14, repeated: 15) {
      $0.writeBytesField($1, $2)
    },
    Messages("native.v1.Enums", [-1, 0, 1, 2, 3], singular: 1...4, repeated: 5) {
      $0.writeIntField($1, $2)
    },
    Messages("native.v1.Mixed", ["", "a", "ab", "abc", "abcd", "AB", "ABCD"], singular: 1...1) {
      $0.writeStringField($1, $2)
    },
  ]

  static let doubles: [Double] = [
    -.infinity, -11, -0.5, -0.0, 0, 0.1, 1.5, 5, 9.75, 10, 11, .infinity, .nan,
    .greatestFiniteMagnitude, -.leastNonzeroMagnitude,
  ]

  static let strings = [
    "", "a", "ab", "abc", "abcd", "x", "abxc", "\u{e9}", "e\u{301}", "ab\u{e9}", "日本語", "a\u{0}c",
    "a@example.com", "not an email", "example.com", "-bad-.com", "127.0.0.1", "::1",
    "10.0.0.0/8", "10.0.0.1/8", "::/0", "2001:db8::/32", "https://example.com/a?b#c", "/relative",
    "example.com:80", "[::1]:443", "d9428888-122b-11e1-b85c-61cd3cbb3210",
    "d9428888-122b-11e1-b85c-61cd3cbb321", "D9428888122B11E1B85C61CD3CBB3210",
    "01ARZ3NDEKTSV4RRFFQ69G5FAV", "81ARZ3NDEKTSV4RRFFQ69G5FAV", "01ARZ3NDEKTSV4RRFFQ69G5FAI",
    "01arz3ndektsv4rrffq69g5fav",
  ]

  static let bytes: [[UInt8]] = [
    [], [1], [1, 2], [1, 2, 3], [1, 2, 3, 4], Array("abc".utf8), [0xff, 0xfe],
    [UInt8](repeating: 0xab, count: 16), [0, 0, 0, 0xff],
  ]

  /// What validating a message gives: its violations, or the error it fails with.
  enum Outcome: Equatable {
    case violations([Violation])
    case error(String)
  }

  func outcome(_ type: CompiledType, _ bytes: [UInt8]) -> Outcome {
    do {
      try type.validate(bytes)
      return .violations([])
    } catch let error as ValidationError {
      return .violations(error.violations)
    } catch {
      return .error("\(error)")
    }
  }

  @Test(arguments: messages)
  func giveWhatTheirExpressionsGive(_ messages: Messages) throws {
    let native = try fixtureValidator.compileUncached(messages.type)
    let cel = try fixtureValidator.compileUncached(messages.type, optimized: false)
    var failing = 0
    for (label, bytes) in messages.messages {
      let expected = outcome(cel, bytes)
      #expect(outcome(native, bytes) == expected, "\(label)")
      if expected != .violations([]) {
        failing += 1
      }
    }
    // The values break rules, so that the native checks are seen to fail as the expressions do.
    #expect(failing > 0)
  }

  @Test(arguments: messages.map(\.type).filter { $0 != "native.v1.Mixed" })
  func replaceEveryStandardRule(_ type: String) throws {
    let native = checks(try fixtureValidator.compileUncached(type).plans)
    #expect(native.cel == 0)
    #expect(native.native > 0)
    let cel = checks(try fixtureValidator.compileUncached(type, optimized: false).plans)
    #expect(cel.native == 0)
  }

  @Test func keepTheOrderOfRulesThatStayCEL() throws {
    let plans = try fixtureValidator.compileUncached("native.v1.Mixed").plans
    #expect(checks(plans) == (native: 2, cel: 2))
    let order = { (name: String) in
      try violations("native.v1.Mixed", encode { $0.writeStringField(1, name) }).map(\.ruleID)
    }
    #expect(try order("abc") == ["name.not_abc"])
    #expect(try order("A") == ["string.min_len", "string.pattern"])
    #expect(try order("ABCD") == ["string.max_len", "string.pattern"])
  }

  /// Rules whose values mean they cannot fail are left out: natively, and once `rules` and `rule`
  /// are folded into a rule that stays CEL. Compiled as they are, they are all kept.
  @Test(arguments: [true, false])
  func leaveOutRulesThatCannotFail(_ optimized: Bool) throws {
    for (type, field) in [
      ("native.v1.Doubles", "finite_off"), ("native.v1.Strings", "email_off"),
      ("native.v1.Bytes", "ip_off"), ("native.v1.Strings", "min_len_zero"),
      ("variables.v1.Variables", "gt_now_off"),
    ] {
      let plans = try fixtureValidator.compileUncached(type, optimized: optimized).plans
      #expect(
        plans.messages[0].fields.contains { $0.field.name == field } != optimized,
        "\(type).\(field)")
    }
  }

  @Test func formatMessagesAsTheirExpressionsDo() throws {
    let found = try violations(
      "native.v1.Doubles",
      encode {
        $0.writeFixed64Field(12, (5.0).bitPattern)
        $0.writeFixed64Field(13, Double.nan.bitPattern)
        $0.writeFixed64Field(18, (2.5).bitPattern)
      })
    let messages = Dictionary(
      found.map { ($0.field.first?.fieldName ?? "", $0.message) }, uniquingKeysWith: { a, _ in a })
    #expect(
      messages["gte_lte_exclusive"]
        == "must be greater than or equal to 9.75 or less than or equal to -0.5")
    #expect(messages["const"] == "must equal 0.1")
    #expect(messages["in"] == "must be in list [-0, 1.5, Infinity]")
    // `gt` NaN with `lt` 10 is neither a range nor an exclusive one, so it checks nothing.
    #expect(messages["nan_bound"] == nil)
  }

  /// How many of a type's rules are native checks and CEL programs.
  func checks(_ plans: Plans) -> (native: Int, cel: Int) {
    var native = 0
    var cel = 0
    func visit(_ value: ValuePlan) {
      for evaluation in value.rules + value.nested {
        switch evaluation {
        case .rules(_, _, let checks):
          for check in checks {
            if case .native = check { native += 1 } else { cel += 1 }
          }
        case .items(_, _, let items):
          visit(items)
        case .pairs(_, _, _, _, let keys, let values):
          visit(keys)
          visit(values)
        default:
          break
        }
      }
    }
    for message in plans.messages {
      cel += message.cel.count
      for field in message.fields {
        visit(field.value)
      }
    }
    return (native, cel)
  }
}

/// Folding `rules` and `rule` into the expressions of standard rules that stay CEL.
@Suite struct FoldingTests {
  @Test func compilesAPatternOnceSoThatAnInvalidOneFailsCompilation() throws {
    #expect(throws: CompilationError.self) {
      try fixtureValidator.compile("native.v1.BadPattern").validate(
        encode { $0.writeStringField(1, "a") })
    }
  }

  /// `now` and `rules`, read in macros, whose expressions cannot be printed, and out of them, and
  /// an extension read through `rules`: optimized, each program binds what it reads.
  @Test(arguments: [true, false])
  func bindsNowAndRulesForTheProgramsThatReadThem(_ optimized: Bool) throws {
    let type = try fixtureValidator.compileUncached("variables.v1.Variables", optimized: optimized)
    let past = encode { $0.writeIntField(1, 1_000) }
    let future = encode { $0.writeIntField(1, 4_000_000_000) }
    func ruleIDs(items: [[UInt8]], name: String, ltNow: [UInt8]) throws -> [String] {
      let message = encode { writer in
        for item in items {
          writer.writeBytesField(1, item)
        }
        writer.writeStringField(2, name)
        writer.writeBytesField(3, ltNow)
      }
      do {
        try type.validate(
          message[...], now: NowClock { CELTimestamp(secondsSinceEpoch: 2_000_000_000) })
        return []
      } catch let error as ValidationError {
        return error.violations.map(\.ruleID)
      }
    }
    #expect(try ruleIDs(items: [past], name: "x", ltNow: past) == [])
    #expect(
      try ruleIDs(items: [past, future], name: "abx", ltNow: future) == [
        "items.past", "string.not_banned_prefix", "timestamp.lt_now",
      ])
    #expect(
      try ruleIDs(items: [future], name: "cd", ltNow: past) == [
        "items.past", "items.some_past", "string.banned",
      ])
  }

  @Test(arguments: [
    ("rules.lt > this", "rules", true), ("this > rule", "rule", true),
    ("this > rules.lt", "rule", false), ("now < this", "now", true),
    ("this.nowhere", "now", false), ("snow", "now", false), ("<unprintable>", "now", true),
  ])
  func bindsTheVariablesAnExpressionMentions(_ text: String, _ name: String, _ mentioned: Bool) {
    #expect(Compiler.mentions(text, name) == mentioned)
  }
}
