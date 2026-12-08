import CEL
import ProtoWire
import Testing

@testable import ProtoValidate

@Suite struct DescriptorTests {
  @Test func readsMessagesFieldsAndOneofs() throws {
    let scalars = try #require(fixturePool.message("example.v1.Scalars"))
    #expect(scalars.fields.count == 25)
    let choice = try #require(scalars.oneofs.first { $0.name == "choice" })
    #expect(choice.fieldNames == ["choice_string", "choice_address"])
    #expect(!choice.isSynthetic)
    let optional = try #require(scalars.oneofs.first { $0.fieldNames == ["f_optional"] })
    #expect(optional.isSynthetic)
  }

  @Test func resolvesPresenceAsProtocDoes() throws {
    let scalars = try #require(fixturePool.message("example.v1.Scalars"))
    let field = { (name: String) in scalars.fieldsByName[name]! }
    // proto3: scalars are implicit, unless optional or in a oneof; messages are explicit.
    #expect(!field("f_int32").hasPresence)
    #expect(field("f_optional").hasPresence)
    #expect(field("choice_string").hasPresence)
    #expect(field("choice_address").hasPresence)
    #expect(!field("r_int32").hasPresence)
    let legacy = try #require(fixturePool.message("example.v1.Legacy"))
    // proto2: every singular field is explicit.
    #expect(legacy.fieldsByName["count"]!.hasPresence)
  }

  @Test func resolvesUTF8ValidationAsProtocDoes() throws {
    // proto3 strings must be valid UTF-8; proto2 strings need not be.
    let scalars = try #require(fixturePool.message("example.v1.Scalars"))
    #expect(scalars.fieldsByName["f_string"]!.validatesUTF8)
    #expect(scalars.fieldsByName["r_string"]!.validatesUTF8)
    #expect(!scalars.fieldsByName["f_bytes"]!.validatesUTF8)
    let legacy = try #require(fixturePool.message("example.v1.Legacy"))
    #expect(!legacy.fieldsByName["label"]!.validatesUTF8)
    // Editions strings must be, unless their utf8_validation is NONE, which protoc gives a map
    // field's key and value too.
    let edition = try #require(fixturePool.message("example.v1.Edition"))
    #expect(edition.fieldsByName["verified"]!.validatesUTF8)
    #expect(!edition.fieldsByName["unverified"]!.validatesUTF8)
    for (name, validates) in [("verified_map", true), ("unverified_map", false)] {
      guard case .map(let key, let value) = edition.fieldsByName[name]!.kind else {
        Issue.record("\(name) is not a map")
        continue
      }
      #expect(key.validatesUTF8 == validates)
      #expect(value.validatesUTF8 == validates)
    }
  }

  @Test func findsTheTypesThatCanHoldStringsThatMustBeUTF8() throws {
    let holding = Set(fixturePool.utf8Plan.types.keys)
    // In their own fields, a map, a group, an extension, or a type they contain, however deep.
    for name in [
      "example.v1.User", "example.v1.Scalars", "example.v1.Edition", "example.v1.Leaf",
      "example.v1.Container", "example.v1.Checked", "example.v1.Bundle", "example.v1.WellKnown",
      "google.protobuf.Any", "google.protobuf.Value", "google.protobuf.ListValue",
    ] {
      #expect(holding.contains(name), "\(name)")
    }
    // proto2 strings, and types without strings.
    for name in [
      "example.v1.Legacy", "example.v1.LegacyRules", "google.protobuf.Timestamp",
      "google.protobuf.Int64Value",
    ] {
      #expect(!holding.contains(name), "\(name)")
    }
  }

  @Test func resolvesMapsToTheirEntries() throws {
    let scalars = try #require(fixturePool.message("example.v1.Scalars"))
    guard case .map(let key, let value) = scalars.fieldsByName["m_bool"]!.kind else {
      Issue.record("m_bool is not a map")
      return
    }
    #expect(key.type == .bool)
    #expect(value.messageType == "example.v1.Address")
    #expect(scalars.fieldsByName["m_bool"]!.type == .message)
    #expect(fixturePool.message("example.v1.Scalars.MBoolEntry")!.isMapEntry)
  }

  @Test func readsProto2DefaultsAndClosedEnums() throws {
    let legacy = try #require(fixturePool.message("example.v1.Legacy"))
    #expect(legacy.fieldsByName["count"]!.defaultValue == .int(7))
    #expect(legacy.fieldsByName["label"]!.defaultValue == .string("none"))
    #expect(legacy.fieldsByName["raw"]!.defaultValue == .bytes([0x61, 0x01, 0x5c, 0x62]))
    #expect(legacy.fieldsByName["ratio"]!.defaultValue == .double(.infinity))
    // An unset closed enum is its first value.
    #expect(legacy.fieldsByName["level"]!.defaultValue == .int(1))
    #expect(fixturePool.enums["example.v1.Level"]!.isClosed)
    #expect(!fixturePool.enums["example.v1.Color"]!.isClosed)
  }

  @Test func typesGroupsAsGroups() throws {
    let legacy = try #require(fixturePool.message("example.v1.Legacy"))
    let item = legacy.fieldsByName["item"]!
    #expect(item.type == .group)
    #expect(item.messageType == "example.v1.Legacy.Item")
  }

  @Test func readsExtensionsByExtendee() throws {
    let extensions = try #require(fixturePool.extensions["example.v1.Legacy"])
    #expect(extensions.map(\.fullName) == ["example.v1.note"])
    #expect(extensions[0].pathName == "[example.v1.note]")
    let legacy = try #require(fixturePool.message("example.v1.Legacy"))
    #expect(fixturePool.fieldOrExtension(legacy, "example.v1.note")?.number == 100)
  }

  @Test func readsTheRulesExtensionsOfValidateProto() throws {
    let fieldRules = try #require(fixturePool.message("buf.validate.FieldRules"))
    #expect(fieldRules.fieldsByName["string"]?.messageType == "buf.validate.StringRules")
    // StringRules' predefined rules sit in its fields' options.
    let stringRules = try #require(fixturePool.message("buf.validate.StringRules"))
    #expect(!stringRules.fieldsByName["min_len"]!.options.isEmpty)
  }

  @Test func rejectsMalformedDescriptorSets() {
    #expect(throws: DescriptorSetError.self) { try Validator(descriptorSet: [0x0a, 0x05, 0x01]) }
  }

  @Test func rejectsFieldsOfUnknownTypes() {
    // A file with a message whose field is of a type the set does not have.
    let field = encode {
      $0.writeStringField(1, "f")
      $0.writeIntField(3, 1)
      $0.writeIntField(4, 1)
      $0.writeIntField(5, 11)
      $0.writeStringField(6, ".missing.Type")
    }
    let message = encode {
      $0.writeStringField(1, "M")
      $0.writeBytesField(2, field)
    }
    let file = encode {
      $0.writeStringField(1, "m.proto")
      $0.writeBytesField(4, message)
    }
    let set = encode { $0.writeBytesField(1, file) }
    #expect(throws: DescriptorSetError.self) { try Validator(descriptorSet: set) }
  }
}
