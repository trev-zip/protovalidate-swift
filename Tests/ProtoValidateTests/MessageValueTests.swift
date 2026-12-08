import CEL
import ProtoWire
import Testing

@testable import ProtoValidate

/// The CEL bridge: messages read from their encoding as CEL values.
@Suite struct MessageValueTests {
  @Test func decodesEveryScalarType() throws {
    let bytes = encode {
      $0.writeFixed64Field(1, (1.5 as Double).bitPattern)
      $0.writeFixed32Field(2, (2.5 as Float).bitPattern)
      $0.writeIntField(3, -3)
      $0.writeIntField(4, -4)
      $0.writeVarintField(5, 5)
      $0.writeVarintField(6, UInt64.max)
      $0.writeVarintField(7, zigZagEncode(-7))
      $0.writeVarintField(8, zigZagEncode(Int64.min))
      $0.writeFixed32Field(9, 9)
      $0.writeFixed64Field(10, 10)
      $0.writeFixed32Field(11, UInt32(bitPattern: -11))
      $0.writeFixed64Field(12, UInt64(bitPattern: -12))
      $0.writeBoolField(13, true)
      $0.writeStringField(14, "héllo")
      $0.writeBytesField(15, [0, 1, 2])
      $0.writeIntField(16, 2)
    }
    let m = try message("example.v1.Scalars", bytes)
    #expect(m.field("f_double") == .double(1.5))
    #expect(m.field("f_float") == .double(2.5))
    #expect(m.field("f_int32") == .int(-3))
    #expect(m.field("f_int64") == .int(-4))
    #expect(m.field("f_uint32") == .uint(5))
    #expect(m.field("f_uint64") == .uint(UInt64.max))
    #expect(m.field("f_sint32") == .int(-7))
    #expect(m.field("f_sint64") == .int(Int64.min))
    #expect(m.field("f_fixed32") == .uint(9))
    #expect(m.field("f_fixed64") == .uint(10))
    #expect(m.field("f_sfixed32") == .int(-11))
    #expect(m.field("f_sfixed64") == .int(-12))
    #expect(m.field("f_bool") == .bool(true))
    #expect(m.field("f_string") == .string("héllo"))
    #expect(m.field("f_bytes") == .bytes([0, 1, 2]))
    #expect(m.field("f_color") == .int(2))
  }

  @Test func readsStringsThatMustBeUTF8OnlyIfTheyAre() throws {
    let invalid: [UInt8] = [0x61, 0xff]
    let entry = encode {
      $0.writeIntField(1, 1)
      $0.writeBytesField(2, invalid)
    }
    let scalars = try message(
      "example.v1.Scalars",
      encode {
        $0.writeBytesField(14, invalid)
        $0.writeBytesField(21, invalid)
        $0.writeBytesField(22, entry)
      })
    for name in ["f_string", "r_string", "m_int64"] {
      #expect(scalars.field(name).isError)
    }
    let field = scalars.descriptor.fieldsByName["f_string"]!
    #expect(throws: WireError("string field example.v1.Scalars.f_string contains invalid UTF-8")) {
      try scalars.read(field)
    }
    // A field that cannot be decoded is set.
    #expect(scalars.isFieldSet("f_string") == .bool(true))

    let edition = try message(
      "example.v1.Edition",
      encode {
        $0.writeBytesField(1, invalid)
        $0.writeBytesField(2, invalid)
        $0.writeBytesField(3, encode { $0.writeBytesField(1, invalid) })
        $0.writeBytesField(4, encode { $0.writeBytesField(1, invalid) })
      })
    #expect(edition.field("verified").isError)
    #expect(edition.field("verified_map").isError)
    #expect(edition.field("unverified") == .string("a\u{FFFD}"))
    #expect(
      edition.field("unverified_map")
        == .map(OrderedMap([(.string("a\u{FFFD}"), .string(""))])))
  }

  @Test func readsProto2StringsWithInvalidUTF8Replaced() throws {
    let invalid: [UInt8] = [0x61, 0xff]
    let legacy = try message(
      "example.v1.Legacy",
      encode {
        $0.writeBytesField(2, invalid)
        $0.writeTag(6, .startGroup)
        $0.writeBytesField(7, invalid)
        $0.writeTag(6, .endGroup)
        $0.writeBytesField(100, invalid)
      })
    #expect(legacy.field("label") == .string("a\u{FFFD}"))
    #expect(legacy.field("example.v1.note") == .string("a\u{FFFD}"))
    guard case .object(let item) = legacy.field("item") else {
      Issue.record("the group is not a message")
      return
    }
    #expect(item.field("name") == .string("a\u{FFFD}"))
  }

  @Test func readsTheWellKnownTypesStringsOnlyIfTheyAreUTF8() throws {
    // The well-known types are proto3.
    let invalid: [UInt8] = [0x61, 0xff]
    let structValue = encode {
      $0.writeBytesField(
        1,
        encode {
          $0.writeBytesField(1, invalid)
          $0.writeBytesField(2, encode { $0.writeBoolField(4, true) })
        })
    }
    let m = try message(
      "example.v1.WellKnown",
      encode {
        $0.writeBytesField(4, encode { $0.writeBytesField(1, invalid) })
        $0.writeBytesField(5, encode { $0.writeBytesField(1, invalid) })
        $0.writeBytesField(6, structValue)
        $0.writeBytesField(7, encode { $0.writeBytesField(3, invalid) })
      })
    for name in ["string_value", "any", "struct", "value"] {
      #expect(m.field(name).isError)
    }
  }

  @Test func unsetFieldsAreTheirDefaults() throws {
    let m = try message("example.v1.Scalars", [])
    #expect(m.field("f_int32") == .int(0))
    #expect(m.field("f_string") == .string(""))
    #expect(m.field("f_uint64") == .uint(0))
    #expect(m.field("r_int32") == .list(ArrayList()))
    guard case .object(let address) = m.field("choice_address") else {
      Issue.record("an unset message field is not an empty message")
      return
    }
    #expect(address.isZeroValue)
    let legacy = try message("example.v1.Legacy", [])
    #expect(legacy.field("count") == .int(7))
    #expect(legacy.field("level") == .int(1))
  }

  @Test func testsPresenceAsHasDoes() throws {
    // An implicit field set to its zero is not set; an explicit one is.
    let bytes = encode {
      $0.writeIntField(3, 0)
      $0.writeIntField(17, 0)
    }
    let m = try message("example.v1.Scalars", bytes)
    #expect(m.isFieldSet("f_int32") == .bool(false))
    #expect(m.isFieldSet("f_optional") == .bool(true))
    #expect(m.isFieldSet("f_string") == .bool(false))
    #expect(m.isFieldSet("missing") == .error(EvalError("no such field 'missing'")))
  }

  @Test func readsPackedAndExpandedRepeatedFields() throws {
    var packed = WireWriter()
    packed.writeVarint(1)
    packed.writeVarint(UInt64(bitPattern: -2))
    let bytes = encode {
      $0.writeBytesField(18, packed.bytes)
      $0.writeIntField(18, 3)
      $0.writeVarintField(19, zigZagEncode(-5))
      $0.writeFixed64Field(20, (0.5 as Double).bitPattern)
      $0.writeStringField(21, "a")
      $0.writeStringField(21, "b")
    }
    let m = try message("example.v1.Scalars", bytes)
    #expect(m.field("r_int32") == .list(ArrayList([.int(1), .int(-2), .int(3)])))
    #expect(m.field("r_sint64") == .list(ArrayList([.int(-5)])))
    #expect(m.field("r_double") == .list(ArrayList([.double(0.5)])))
    #expect(m.field("r_string") == .list(ArrayList([.string("a"), .string("b")])))
  }

  @Test func readsMapsWithTheLastValueOfARepeatedKey() throws {
    let entry = { (key: Int64, value: String) in
      encode {
        $0.writeIntField(1, key)
        $0.writeStringField(2, value)
      }
    }
    let bytes = encode {
      $0.writeBytesField(22, entry(1, "one"))
      $0.writeBytesField(22, entry(2, "two"))
      $0.writeBytesField(22, entry(1, "uno"))
    }
    let m = try message("example.v1.Scalars", bytes)
    guard case .map(let map) = m.field("m_int64") else {
      Issue.record("m_int64 is not a map")
      return
    }
    #expect(map.count == 2)
    #expect(map.value(forKey: .int(1)) == .string("uno"))
    #expect(map.value(forKey: .int(2)) == .string("two"))
  }

  @Test func readsAMapEntryWithoutAValueAsTheValuesDefault() throws {
    let bytes = encode { $0.writeBytesField(23, encode { $0.writeBoolField(1, true) }) }
    let m = try message("example.v1.Scalars", bytes)
    guard case .map(let map) = m.field("m_bool"),
      case .object(let address)? = map.value(forKey: .bool(true))
    else {
      Issue.record("m_bool[true] is not a message")
      return
    }
    #expect(address.isZeroValue)
  }

  @Test func mergesAMessageThatAppearsMoreThanOnce() throws {
    let bytes = encode {
      $0.writeBytesField(25, encode { $0.writeStringField(1, "first") })
      $0.writeBytesField(25, encode { $0.writeStringField(1, "second") })
    }
    let m = try message("example.v1.Scalars", bytes)
    guard case .object(let address) = m.field("choice_address") else {
      Issue.record("choice_address is not a message")
      return
    }
    #expect(address.field("city") == .string("second"))
  }

  @Test func readsTheWellKnownTypesAsCELValues() throws {
    let any = encode {
      $0.writeStringField(1, "type.googleapis.com/example.v1.Address")
      $0.writeBytesField(2, encode { $0.writeStringField(1, "Oslo") })
    }
    let structValue = encode {
      $0.writeBytesField(
        1,
        encode {
          $0.writeStringField(1, "k")
          $0.writeBytesField(2, encode { $0.writeBoolField(4, true) })
        })
    }
    let bytes = encode {
      $0.writeBytesField(
        1,
        encode {
          $0.writeIntField(1, 10)
          $0.writeIntField(2, 5)
        })
      $0.writeBytesField(2, encode { $0.writeIntField(1, 3) })
      $0.writeBytesField(3, encode { $0.writeIntField(1, 42) })
      $0.writeBytesField(5, any)
      $0.writeBytesField(6, structValue)
      $0.writeBytesField(7, encode { $0.writeStringField(3, "json") })
      $0.writeBytesField(
        8,
        encode {
          $0.writeBytesField(1, encode { $0.writeFixed64Field(2, (1.0 as Double).bitPattern) })
        })
    }
    let m = try message("example.v1.WellKnown", bytes)
    #expect(m.field("timestamp") == .timestamp(CELTimestamp(secondsSinceEpoch: 10, nanoseconds: 5)))
    #expect(m.field("duration") == .duration(CELDuration(nanoseconds: 3_000_000_000)))
    #expect(m.field("int64_value") == .int(42))
    #expect(m.field("string_value") == .null)
    guard case .object(let address) = m.field("any") else {
      Issue.record("the Any is not unpacked")
      return
    }
    #expect(address.celType == .object("example.v1.Address"))
    #expect(address.field("city") == .string("Oslo"))
    #expect(m.field("struct") == .map(OrderedMap([(.string("k"), .bool(true))])))
    #expect(m.field("value") == .string("json"))
    #expect(m.field("list") == .list(ArrayList([.double(1)])))
  }

  @Test func unsetWellKnownTypesAreTheirZeroes() throws {
    let m = try message("example.v1.WellKnown", [])
    #expect(m.field("timestamp") == .timestamp(CELTimestamp(secondsSinceEpoch: 0)))
    #expect(m.field("int64_value") == .null)
    #expect(m.field("any") == .null)
    #expect(m.field("value") == .null)
    #expect(m.field("struct") == .map(OrderedMap()))
  }

  @Test func carriesTimestampNanosOutsideASecondIntoTheSeconds() throws {
    func timestamp(seconds: Int64, nanos: Int64) throws -> Value {
      let timestamp = encode {
        $0.writeIntField(1, seconds)
        $0.writeIntField(2, nanos)
      }
      return try message("example.v1.WellKnown", encode { $0.writeBytesField(1, timestamp) })
        .field("timestamp")
    }
    #expect(
      try timestamp(seconds: 1, nanos: -1)
        == .timestamp(CELTimestamp(secondsSinceEpoch: 0, nanoseconds: 999_999_999)))
    #expect(
      try timestamp(seconds: 1, nanos: 1_500_000_000)
        == .timestamp(CELTimestamp(secondsSinceEpoch: 2, nanoseconds: 500_000_000)))
    #expect(
      try timestamp(seconds: 0, nanos: -1_500_000_000)
        == .timestamp(CELTimestamp(secondsSinceEpoch: -2, nanoseconds: 500_000_000)))
    #expect(try timestamp(seconds: .max, nanos: 1_000_000_000).isError)
    #expect(try timestamp(seconds: .min, nanos: -1).isError)
  }

  @Test func anAnyOfAnUnknownTypeIsAnError() throws {
    let any = encode { $0.writeStringField(1, "type.googleapis.com/missing.Type") }
    let m = try message("example.v1.WellKnown", encode { $0.writeBytesField(5, any) })
    #expect(m.field("any").isError)
  }

  @Test func readsGroupsAndExtensions() throws {
    let bytes = encode {
      $0.writeTag(6, .startGroup)
      $0.writeStringField(7, "inside")
      $0.writeTag(6, .endGroup)
      $0.writeStringField(100, "extended")
    }
    let m = try message("example.v1.Legacy", bytes)
    guard case .object(let item) = m.field("item") else {
      Issue.record("the group is not a message")
      return
    }
    #expect(item.field("name") == .string("inside"))
    #expect(m.field("example.v1.note") == .string("extended"))
  }

  @Test func comparesMessagesByTheirFields() throws {
    let a = try message("example.v1.Address", encode { $0.writeStringField(1, "x") })
    let b = try message("example.v1.Address", encode { $0.writeStringField(1, "x") })
    let c = try message("example.v1.Address", encode { $0.writeStringField(1, "y") })
    let empty = try message("example.v1.Address", encode { $0.writeStringField(1, "") })
    #expect(a.isEqual(to: b))
    #expect(!a.isEqual(to: c))
    #expect(empty.isZeroValue)
    #expect(empty.isEqual(to: MessageValue(empty: a.descriptor, pool: fixturePool)))
  }

  @Test func evaluatesTypeCheckedExpressionsOverMessages() throws {
    let environment = try Environment(
      options: ProtoValidateLibrary.options(provider: PoolTypeProvider(pool: fixturePool)) + [
        .variable("this", .object("example.v1.Scalars"))
      ])
    let bytes = encode {
      $0.writeIntField(3, 5)
      $0.writeStringField(21, "a")
      $0.writeBytesField(25, encode { $0.writeStringField(1, "Oslo") })
    }
    let this = Value.object(try message("example.v1.Scalars", bytes))
    for (expression, expected) in [
      ("this.f_int32 + 1 == 6", true),
      ("has(this.choice_address) && this.choice_address.city == 'Oslo'", true),
      ("this.r_string.size() == 1", true),
      ("this.f_color == example.v1.Color.COLOR_UNSPECIFIED", true),
      ("has(this.choice_string)", false),
    ] {
      let program = try environment.program(
        try environment.compile(expression), options: [.optimize])
      #expect(try program.evaluate(["this": this]).value == .bool(expected), "\(expression)")
    }
    #expect(throws: CompileError.self) { try environment.compile("this.no_such_field == 1") }
  }
}
