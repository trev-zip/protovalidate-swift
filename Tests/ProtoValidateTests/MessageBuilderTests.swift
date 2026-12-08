import CEL
import ProtoWire
import Testing

@testable import ProtoValidate

/// Message literals, such as `google.protobuf.Duration{seconds: 5}`, in the expressions of rules.
@Suite struct MessageBuilderTests {
  static let environment = makeEnvironment(fixturePool)

  static func makeEnvironment(_ pool: DescriptorPool) -> Environment {
    do {
      return try Environment(
        options: ProtoValidateLibrary.options(provider: PoolTypeProvider(pool: pool)) + [
          .variable("address", .object("example.v1.Address"))
        ])
    } catch {
      fatalError("cannot make the environment: \(error)")
    }
  }

  func evaluate(_ expression: String, in environment: Environment = environment) throws -> Value {
    let program = try environment.program(
      try environment.compile(expression), options: [.optimize])
    let address = try message("example.v1.Address", encode { $0.writeStringField(1, "Oslo") })
    return try program.evaluate(["address": .object(address)]).value
  }

  /// The message an expression builds.
  func build(_ expression: String) throws -> MessageValue {
    guard case .object(let object) = try evaluate(expression),
      let message = object as? MessageValue
    else {
      throw BuildError("\(expression) is not a message")
    }
    return message
  }

  @Test(arguments: [
    "example.v1.Address{city: 'Oslo'} == address",
    "example.v1.Address{city: 'Oslo'}.city == 'Oslo'",
    "example.v1.Address{} == example.v1.Address{city: ''}",
    "example.v1.Address{city: 'Bergen'} != address",
    "!has(example.v1.Scalars{f_int32: 0}.f_int32)",
    "has(example.v1.Scalars{f_optional: 0}.f_optional)",
    "has(example.v1.Scalars{choice_string: ''}.choice_string)",
    "!has(example.v1.Scalars{choice_address: null}.choice_address)",
    // A oneof's field set to null is unset, so it leaves the oneof to another.
    "example.v1.Scalars{choice_string: 'a', choice_address: null}.choice_string == 'a'",
    "example.v1.Scalars{choice_address: address}.choice_address.city == 'Oslo'",
    "example.v1.Scalars{r_int32: [1, 2]}.r_int32 == [1, 2]",
    "example.v1.Scalars{m_int64: {1: 'one'}}.m_int64[1] == 'one'",
    "example.v1.Scalars{m_bool: {true: address}}.m_bool[true] == address",
    "example.v1.Legacy{item: example.v1.Legacy.Item{name: 'x'}}.item.name == 'x'",
    "example.v1.Legacy{}.count == 7",
  ])
  func buildsMessagesOfTheDescriptorSet(_ expression: String) throws {
    #expect(try evaluate(expression) == .bool(true))
  }

  @Test func setsEveryKindOfField() throws {
    let m = try build(
      """
      example.v1.Scalars{f_double: 1.5, f_float: 2.5, f_int32: -3, f_int64: -4, f_uint32: 5u,
        f_uint64: 6u, f_sint32: -7, f_sint64: -8, f_fixed32: 9u, f_fixed64: 10u, f_sfixed32: -11,
        f_sfixed64: -12, f_bool: true, f_string: 's', f_bytes: b'b',
        f_color: example.v1.Color.COLOR_RED, r_sint64: [-1, 1], r_double: [0.5],
        r_string: ['a', 'b']}
      """)
    let expected: [(String, Value)] = [
      ("f_double", .double(1.5)), ("f_float", .double(2.5)), ("f_int32", .int(-3)),
      ("f_int64", .int(-4)), ("f_uint32", .uint(5)), ("f_uint64", .uint(6)),
      ("f_sint32", .int(-7)), ("f_sint64", .int(-8)), ("f_fixed32", .uint(9)),
      ("f_fixed64", .uint(10)), ("f_sfixed32", .int(-11)), ("f_sfixed64", .int(-12)),
      ("f_bool", .bool(true)), ("f_string", .string("s")), ("f_bytes", .bytes([0x62])),
      ("f_color", .int(1)), ("r_sint64", .list(ArrayList([.int(-1), .int(1)]))),
      ("r_double", .list(ArrayList([.double(0.5)]))),
      ("r_string", .list(ArrayList([.string("a"), .string("b")]))),
    ]
    for (name, value) in expected {
      #expect(celEqual(m.field(name), value), "\(name)")
    }
    #expect(m.unknownFields.isEmpty)
  }

  @Test func buildsTheExtremesOfEachRange() throws {
    let m = try build(
      """
      example.v1.Scalars{f_int32: -2147483648, f_sint32: -2147483648, f_sfixed32: 2147483647,
        f_uint32: 4294967295u, f_fixed32: 4294967295u, f_int64: -9223372036854775808,
        f_sint64: -9223372036854775808, f_uint64: 18446744073709551615u}
      """)
    #expect(m.field("f_int32") == .int(-2_147_483_648))
    #expect(m.field("f_sint32") == .int(-2_147_483_648))
    #expect(m.field("f_sfixed32") == .int(2_147_483_647))
    #expect(m.field("f_uint32") == .uint(4_294_967_295))
    #expect(m.field("f_fixed32") == .uint(4_294_967_295))
    #expect(m.field("f_int64") == .int(.min))
    #expect(m.field("f_sint64") == .int(.min))
    #expect(m.field("f_uint64") == .uint(.max))
  }

  @Test(arguments: [
    "google.protobuf.Duration{seconds: 5, nanos: 1} == duration('5.000000001s')",
    "google.protobuf.Duration{seconds: -1, nanos: -500000000} == duration('-1.5s')",
    "google.protobuf.Duration{} == duration('0s')",
    "google.protobuf.Timestamp{seconds: 1} == timestamp('1970-01-01T00:00:01Z')",
    // Nanos outside a second carry into the seconds.
    "google.protobuf.Timestamp{seconds: 1, nanos: -1} == timestamp('1970-01-01T00:00:00.999999999Z')",
    "google.protobuf.Timestamp{seconds: 1, nanos: 1500000000} == timestamp('1970-01-01T00:00:02.5Z')",
    "google.protobuf.Timestamp{nanos: -1500000000} == timestamp('1969-12-31T23:59:58.5Z')",
    // Seconds beyond CEL's range are kept, not trapped on.
    "google.protobuf.Timestamp{seconds: 9223372036854775807} > timestamp('9999-12-31T23:59:59Z')",
    "google.protobuf.Int32Value{value: 7} == 7",
    "google.protobuf.Int64Value{value: -7} == -7",
    "google.protobuf.UInt32Value{value: 7u} == 7u",
    "google.protobuf.UInt64Value{value: 7u} == 7u",
    "google.protobuf.FloatValue{value: 1.5} == 1.5",
    "google.protobuf.DoubleValue{value: 1.5} == 1.5",
    "google.protobuf.BoolValue{value: true}",
    "google.protobuf.StringValue{} == ''",
    "google.protobuf.BytesValue{value: b'a'} == b'a'",
    "google.protobuf.Struct{fields: {'a': 1, 'b': [true, null]}} == {'a': 1.0, 'b': [true, null]}",
    "google.protobuf.ListValue{values: ['x', 2]} == ['x', 2.0]",
    "google.protobuf.Value{string_value: 'x'} == 'x'",
    "google.protobuf.Value{number_value: 1.0} == 1.0",
    "google.protobuf.Value{} == null",
    "google.protobuf.Any{type_url: 'type.googleapis.com/example.v1.Address', value: b'\\x0a\\x04Oslo'} == address",
    // Fields of the well-known types are set to their CEL values.
    "example.v1.WellKnown{timestamp: timestamp('2024-01-01T00:00:00.5Z')}.timestamp == timestamp('2024-01-01T00:00:00.5Z')",
    "example.v1.WellKnown{duration: duration('-1.5s')}.duration == duration('-1.5s')",
    "example.v1.WellKnown{int64_value: 5}.int64_value == 5",
    "!has(example.v1.WellKnown{int64_value: null}.int64_value)",
    "example.v1.WellKnown{string_value: 's'}.string_value == 's'",
    "example.v1.WellKnown{any: address}.any == address",
    "example.v1.WellKnown{any: 5}.any == 5",
    "example.v1.WellKnown{any: duration('2s')}.any == duration('2s')",
    "example.v1.WellKnown{any: {'k': [1]}}.any == {'k': [1.0]}",
    "!has(example.v1.WellKnown{any: null}.any)",
    "example.v1.WellKnown{struct: {'k': 'v'}}.struct == {'k': 'v'}",
    "example.v1.WellKnown{value: [1, 'two']}.value == [1.0, 'two']",
    "has(example.v1.WellKnown{value: null}.value)",
    // An integer that a double cannot hold exactly is a string, as cel-go converts it.
    "example.v1.WellKnown{value: 9007199254740993}.value == '9007199254740993'",
    "example.v1.WellKnown{list: [true]}.list == [true]",
  ])
  func buildsTheWellKnownTypesAsTheirCELValues(_ expression: String) throws {
    #expect(try evaluate(expression) == .bool(true))
  }

  @Test(arguments: [
    "example.v1.Scalars{f_int32: 2147483648}",
    "example.v1.Scalars{f_sfixed32: -2147483649}",
    "example.v1.Scalars{f_uint32: 4294967296u}",
    "example.v1.Scalars{f_color: 2147483648}",
    "example.v1.Scalars{f_int32: dyn('a')}",
    "example.v1.Scalars{r_int32: dyn([1, 'a'])}",
    "example.v1.Scalars{m_bool: dyn({true: null})}",
    "example.v1.Scalars{choice_string: 'a', choice_address: address}",
    "google.protobuf.Int32Value{value: 2147483648}",
    "google.protobuf.Duration{seconds: 9223372036854775807}",
    "google.protobuf.Timestamp{seconds: 9223372036854775807, nanos: 1000000000}",
    "google.protobuf.Struct{fields: dyn({1: 'a'})}",
    "google.protobuf.Value{list_value: dyn([b'x'])}",
    "google.protobuf.Any{type_url: 'type.googleapis.com/missing.Type'}",
    "example.v1.WellKnown{any: type(1)}",
    "example.v1.WellKnown{duration: dyn(1)}",
  ])
  func failsOnValuesTheFieldsCannotHold(_ expression: String) throws {
    #expect(throws: EvalError.self, "\(expression)") { _ = try evaluate(expression) }
  }

  @Test(arguments: [
    "example.v1.Address{town: 'x'}",
    "example.v1.Address{city: 1}",
    "example.v1.Scalars{r_int32: ['a']}",
    "example.v1.Scalars{m_int64: {'a': 'b'}}",
    "google.protobuf.Duration{secs: 1}",
    "google.protobuf.Duration{seconds: 'x'}",
    "google.protobuf.Int32Value{value: 'x'}",
    "example.v1.WellKnown{duration: 1}",
    "example.v1.Nope{}",
  ])
  func reportsUnknownFieldsAndWrongTypesWhenChecking(_ expression: String) {
    #expect(throws: CompileError.self, "\(expression)") {
      _ = try Self.environment.compile(expression)
    }
  }

  @Test(arguments: [
    "google.protobuf.Int32Value{value: 1} == 1",
    "google.protobuf.Struct{fields: {'a': google.protobuf.Value{bool_value: true}}} == {'a': true}",
    "google.protobuf.ListValue{values: [1]} == [1.0]",
    "google.protobuf.Any{type_url: 'type.googleapis.com/google.protobuf.StringValue', value: b'\\x0a\\x01x'} == 'x'",
    "google.protobuf.Timestamp{seconds: 1} == timestamp('1970-01-01T00:00:01Z')",
  ])
  func buildsWellKnownTypesMissingFromTheDescriptorSet(_ expression: String) throws {
    // A proto3 file with just `package t; message M {}`.
    let set = encode {
      $0.writeMessageField(1) { file in
        file.writeStringField(1, "t.proto")
        file.writeStringField(2, "t")
        file.writeMessageField(4) { $0.writeStringField(1, "M") }
        file.writeStringField(12, "proto3")
      }
    }
    let pool = try DescriptorPool(descriptorSet: set[...])
    #expect(try evaluate(expression, in: Self.makeEnvironment(pool)) == .bool(true))
  }
}
