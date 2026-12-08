import CEL
import ProtoWire
import Testing

@testable import ProtoValidate

/// Validation from end to end, on the fixtures' rules.
@Suite struct ValidatorTests {
  let validUser = encode {
    $0.writeStringField(1, "ana")
    $0.writeStringField(2, "ana@example.com")
    $0.writeStringField(3, "a")
    $0.writeBytesField(
      4,
      encode {
        $0.writeStringField(1, "k")
        $0.writeIntField(2, 1)
      })
    $0.writeBytesField(5, encode { $0.writeStringField(1, "Oslo") })
  }

  @Test func passesAValidMessage() throws {
    #expect(try violations("example.v1.User", validUser).isEmpty)
  }

  @Test func reportsFieldRulesWithTheirPaths() throws {
    let found = try violations("example.v1.User", encode { $0.writeStringField(2, "not an email") })
    #expect(found.map(\.ruleID) == ["string.min_len", "string.email"])
    let minLen = found[0]
    #expect(
      minLen.field == [FieldPathElement(fieldNumber: 1, fieldName: "name", fieldType: .string)])
    #expect(minLen.rule.map(\.fieldName) == ["string", "min_len"])
    #expect(minLen.rule.map(\.fieldNumber) == [14, 2])
    #expect(minLen.message == "must be at least 1 characters")
  }

  @Test func reportsMessageRules() throws {
    let found = try violations(
      "example.v1.User",
      encode {
        $0.writeStringField(1, "a@example.com")
        $0.writeStringField(2, "a@example.com")
      })
    #expect(found.map(\.ruleID) == ["user.name_not_email"])
    #expect(found[0].field.isEmpty)
    #expect(found[0].message == "name must not be the email")
  }

  @Test func reportsItemsAndMapValuesWithTheirSubscripts() throws {
    let found = try violations(
      "example.v1.User",
      encode {
        $0.writeStringField(1, "ana")
        $0.writeStringField(3, "ok")
        $0.writeStringField(3, "too long")
        $0.writeBytesField(
          4,
          encode {
            $0.writeStringField(1, "k")
            $0.writeIntField(2, -1)
          })
      })
    #expect(found.map(\.ruleID) == ["string.max_len", "int32.gte"])
    #expect(
      found[0].field == [
        FieldPathElement(
          fieldNumber: 3, fieldName: "tags", fieldType: .string, subscript: .index(1))
      ])
    #expect(found[0].rule.map(\.fieldName) == ["repeated", "items", "string", "max_len"])
    #expect(
      found[1].field == [
        FieldPathElement(
          fieldNumber: 4, fieldName: "scores", fieldType: .message, keyType: .string,
          valueType: .int32,
          subscript: .stringKey("k"))
      ])
    #expect(found[1].rule.map(\.fieldName) == ["map", "values", "int32", "gte"])
    #expect(!found[1].forKey)
  }

  @Test func reportsMapKeysForTheirKey() throws {
    let entry = encode {
      $0.writeIntField(1, -3)
      $0.writeBytesField(2, encode { $0.writeStringField(1, "x") })
    }
    let found = try violations(
      "example.v1.Choices",
      encode {
        $0.writeStringField(1, "t")
        $0.writeBytesField(6, entry)
      })
    #expect(found.map(\.ruleID) == ["int64.gt"])
    #expect(found[0].forKey)
    #expect(found[0].field.first?.subscript == .intKey(-3))
  }

  @Test func reportsNestedMessagesWithTheirPaths() throws {
    let found = try violations(
      "example.v1.User",
      encode {
        $0.writeStringField(1, "ana")
        $0.writeBytesField(5, [])
      })
    #expect(found.map(\.ruleID) == ["required"])
    #expect(found[0].field.map(\.fieldName) == ["address", "city"])
    #expect(found[0].message == "value is required")
  }

  @Test func checksOneofsEnumsAndAnys() throws {
    let otherAny = encode { $0.writeStringField(1, "type.googleapis.com/example.v1.User") }
    let found = try violations(
      "example.v1.Choices",
      encode {
        $0.writeIntField(3, 7)
        $0.writeBytesField(4, otherAny)
      })
    #expect(found.map(\.ruleID) == ["required", "enum.defined_only", "any.in"])
    #expect(found[0].field == [FieldPathElement(fieldName: "kind")])
    #expect(found[0].message == "exactly one field is required in oneof")
    #expect(found[2].rule.map(\.fieldName) == ["any", "in"])
  }

  @Test func failsStringsThatMustBeUTF8AndAreNot() throws {
    let compiled = try fixtureValidator.compile("example.v1.User")
    let name = encode { $0.writeBytesField(1, [0x61, 0xff]) }
    // The message's rule reads the name first.
    let error = #expect(throws: RuntimeError.self) { try compiled.validate(name) }
    #expect(
      error?.message
        == "error evaluating user.name_not_email: string field example.v1.User.name contains invalid UTF-8"
    )
    let key = encode {
      $0.writeStringField(1, "ana")
      $0.writeBytesField(
        4,
        encode {
          $0.writeBytesField(1, [0xff])
          $0.writeIntField(2, 1)
        })
    }
    #expect(
      throws: RuntimeError("string field example.v1.User.ScoresEntry.key contains invalid UTF-8")
    ) { try compiled.validate(key) }
    #expect(throws: RuntimeError.self) {
      try fixtureValidator.compile("example.v1.Edition").validate(
        encode { $0.writeBytesField(1, [0xff]) })
    }
  }

  @Test func checksStringsThatNeedNotBeUTF8WithInvalidUTF8Replaced() throws {
    // "a\u{FFFD}bc" is four characters, one more than max_len allows.
    let long: [UInt8] = [0x61, 0xff, 0x62, 0x63]
    let legacy = try violations("example.v1.LegacyRules", encode { $0.writeBytesField(1, long) })
    #expect(legacy.map(\.ruleID) == ["string.max_len"])
    let edition = try violations("example.v1.Edition", encode { $0.writeBytesField(2, long) })
    #expect(edition.map(\.ruleID) == ["string.max_len"])
    #expect(
      try violations("example.v1.LegacyRules", encode { $0.writeBytesField(1, [0xff]) }).isEmpty)
  }

  @Test func checksMessageOneofRules() throws {
    let both = try violations(
      "example.v1.MessageOneof",
      encode {
        $0.writeStringField(1, "a")
        $0.writeStringField(2, "b")
      })
    #expect(both.map(\.message) == ["only one of a, b can be set"])
    let neither = try violations("example.v1.MessageOneof", [])
    #expect(neither.map(\.message) == ["one of a, b must be set"])
    #expect(
      try violations("example.v1.MessageOneof", encode { $0.writeStringField(2, "b") }).isEmpty)
  }

  @Test func checksRulesThatBuildMessages() throws {
    func built(city: String, seconds: Int64) -> [UInt8] {
      encode {
        $0.writeBytesField(1, encode { $0.writeStringField(1, city) })
        $0.writeBytesField(2, encode { $0.writeIntField(1, seconds) })
      }
    }
    #expect(try violations("example.v1.Built", built(city: "Oslo", seconds: 4)).isEmpty)
    let found = try violations("example.v1.Built", built(city: "Bergen", seconds: 5))
    #expect(Set(found.map(\.ruleID)) == ["built.address", "built.timeout"])
  }

  @Test func readsNowOncePerValidation() throws {
    let future = encode { $0.writeIntField(1, 4_000_000_000) }
    let message = encode {
      $0.writeStringField(1, "t")
      $0.writeBytesField(7, future)
    }
    let compiled = try fixtureValidator.compile("example.v1.Choices")
    // Before the timestamp, it is not before now; after it, it is.
    let early = NowClock { CELTimestamp(secondsSinceEpoch: 1_000) }
    #expect(throws: ValidationError.self) { try compiled.validate(message[...], now: early) }
    let late = NowClock { CELTimestamp(secondsSinceEpoch: 5_000_000_000) }
    try compiled.validate(message[...], now: late)
  }

  @Test func keepsRulesThatCannotBeCompiledAsCompilationErrors() throws {
    let compiled = try fixtureValidator.compile("example.v1.BadRule")
    #expect(compiled.hasRules)
    #expect(throws: CompilationError.self) { try compiled.validate([]) }
  }

  @Test func refusesUnknownTypes() {
    #expect(throws: CompilationError.self) { try fixtureValidator.compile("example.v1.Missing") }
  }

  @Test func tellsWhetherATypeHasRules() throws {
    #expect(try fixtureValidator.compile("example.v1.User").hasRules)
    // Rules in a type it contains count.
    #expect(try fixtureValidator.compile("example.v1.Account").hasRules)
    #expect(!(try fixtureValidator.compile("example.v1.NoRules").hasRules))
    // Fields of types without rules, however deep, leave nothing to check.
    #expect(!(try fixtureValidator.compile("example.v1.Bundle").hasRules))
  }

  @Test func passesMessagesOfTypesWithoutRulesWithoutDecodingThem() throws {
    // Not a valid encoding, which a type with rules would refuse.
    try fixtureValidator.compile("example.v1.NoRules").validate([0xff])
    #expect(throws: RuntimeError.self) {
      try fixtureValidator.compile("example.v1.User").validate([0xff])
    }
  }

  @Test func cachesCompiledTypes() throws {
    let validator = try Validator(descriptorSet: fixtureDescriptorSet)
    let first = try validator.compile("example.v1.User")
    let second = try validator.compile("example.v1.User")
    #expect(first.plans.messages.count == second.plans.messages.count)
  }

  @Test func validatesFromManyTasksAtOnce() async throws {
    let compiled = try fixtureValidator.compile("example.v1.User")
    let valid = validUser
    let invalid = encode { $0.writeStringField(2, "not an email") }
    let wrong = await withTaskGroup(of: Int.self) { group in
      for task in 0..<8 {
        group.addTask {
          var wrong = 0
          for i in 0..<200 {
            do {
              try compiled.validate((i + task) % 2 == 0 ? valid : invalid)
              if (i + task) % 2 != 0 { wrong += 1 }
            } catch let error as ValidationError {
              if (i + task) % 2 == 0 || error.violations.count != 2 { wrong += 1 }
            } catch {
              wrong += 1
            }
          }
          return wrong
        }
      }
      return await group.reduce(0, +)
    }
    #expect(wrong == 0)
  }
}

@Suite struct ViolationTests {
  @Test func encodesAsBufValidateViolations() throws {
    let violation = Violation(
      field: [
        FieldPathElement(
          fieldNumber: 4, fieldName: "scores", fieldType: .message, keyType: .string,
          valueType: .int32,
          subscript: .stringKey("k"))
      ],
      rule: [FieldPathElement(fieldNumber: 19, fieldName: "map", fieldType: .message)],
      ruleID: "int32.gte", message: "too small", forKey: true)
    let bytes = Violation.encode([violation])[...]
    let outer = try WireReader.fields(bytes)
    #expect(outer.map(\.number) == [1])
    let encoded = try outer[0].payload(in: bytes)
    #expect(Array(encoded) == violation.encoded)
    let fields = try WireReader.fields(encoded)
    #expect(fields.map(\.number) == [5, 6, 2, 3, 4])
    let path = try fields[0].payload(in: encoded)
    let element = try WireReader.fields(path)[0].payload(in: path)
    let elementFields = try WireReader.fields(element)
    #expect(elementFields.map(\.number) == [1, 2, 3, 4, 5, 10])
    #expect(try elementFields[2].varint(in: element) == 11)
    #expect(Array(try elementFields[5].payload(in: element)) == Array("k".utf8))
  }

  @Test func leavesOutWhatIsUnset() {
    let violation = Violation(
      field: [FieldPathElement(fieldName: "kind")], ruleID: "required", message: "m")
    let bytes = violation.encoded[...]
    let fields = (try? WireReader.fields(bytes)) ?? []
    #expect(fields.map(\.number) == [5, 2, 3])
    let path = try? fields[0].payload(in: bytes)
    let element = path.flatMap { try? WireReader.fields($0)[0].payload(in: $0) }
    #expect(element.flatMap { try? WireReader.fields($0).map(\.number) } == [2])
  }

  @Test func printsPathsAsProtovalidateDoes() {
    let violation = Violation(
      field: [
        FieldPathElement(
          fieldNumber: 1, fieldName: "items", fieldType: .message, subscript: .index(2)),
        FieldPathElement(
          fieldNumber: 2, fieldName: "labels", fieldType: .message, subscript: .stringKey("a")),
        FieldPathElement(fieldNumber: 3, fieldName: "name", fieldType: .string),
      ], ruleID: "x", message: "bad")
    #expect(violation.description == "items[2].labels[\"a\"].name: bad")
  }
}
