import ProtoWire
import Testing

@Suite struct WireTests {
  @Test(arguments: [0, 1, 127, 128, 300, 16_384, UInt64(UInt32.max), UInt64.max])
  func varintsRoundTrip(_ value: UInt64) throws {
    var writer = WireWriter()
    writer.writeVarint(value)
    var reader = WireReader(writer.bytes[...])
    #expect(try reader.readVarint() == value)
    #expect(reader.isAtEnd)
  }

  @Test func negativeIntsTakeTenBytes() {
    var writer = WireWriter()
    writer.writeIntField(1, -1)
    #expect(writer.bytes.count == 11)
  }

  @Test(arguments: [0, 1, -1, 2, -2, Int64.max, Int64.min])
  func zigZagRoundTrips(_ value: Int64) {
    #expect(zigZagDecode(zigZagEncode(value)) == value)
  }

  @Test func zigZagEncodesSmallMagnitudesSmall() {
    #expect(zigZagEncode(-1) == 1)
    #expect(zigZagEncode(1) == 2)
  }

  @Test func readsFieldsAndTheirRanges() throws {
    var writer = WireWriter()
    writer.writeVarintField(1, 150)
    writer.writeStringField(2, "hi")
    writer.writeFixed32Field(3, 7)
    writer.writeFixed64Field(4, 9)
    let bytes = writer.bytes[...]
    let fields = try WireReader.fields(bytes)
    #expect(fields.map(\.number) == [1, 2, 3, 4])
    #expect(try fields[0].varint(in: bytes) == 150)
    #expect(Array(try fields[1].payload(in: bytes)) == Array("hi".utf8))
    #expect(try fields[2].fixed32(in: bytes) == 7)
    #expect(try fields[3].fixed64(in: bytes) == 9)
  }

  @Test func readsSlicesInTheirOwnIndices() throws {
    var writer = WireWriter()
    writer.writeStringField(1, "outer")
    writer.writeMessageField(2) { $0.writeVarintField(3, 5) }
    let bytes = writer.bytes[...]
    let nested = try WireReader.fields(bytes)[1].payload(in: bytes)
    #expect(nested.startIndex > 0)
    let inner = try WireReader.fields(nested)
    #expect(inner.count == 1)
    #expect(try inner[0].varint(in: nested) == 5)
  }

  @Test func skipsGroupsWithNestedGroups() throws {
    var writer = WireWriter()
    writer.writeTag(1, .startGroup)
    writer.writeTag(2, .startGroup)
    writer.writeVarintField(3, 1)
    writer.writeTag(2, .endGroup)
    writer.writeVarintField(4, 2)
    writer.writeTag(1, .endGroup)
    writer.writeVarintField(5, 3)
    let bytes = writer.bytes[...]
    let fields = try WireReader.fields(bytes)
    #expect(fields.map(\.number) == [1, 5])
    #expect(fields[0].wireType == .startGroup)
    let contents = try WireReader.fields(try fields[0].payload(in: bytes))
    #expect(contents.map(\.number) == [2, 4])
  }

  @Test func skipsDeeplyNestedGroupsWithoutRecursion() throws {
    // Field 1's start and end group tags, nested deeper than the call stack could recurse.
    let depth = 200_000
    let nested = [UInt8](repeating: 0x0B, count: depth) + [UInt8](repeating: 0x0C, count: depth)
    let fields = try WireReader.fields(nested[...])
    #expect(fields.count == 1)
    #expect(fields[0].range == 1..<(2 * depth - 1))
    let unclosed = [UInt8](repeating: 0x0B, count: depth)
    #expect(throws: WireError("truncated message")) { try WireReader.fields(unclosed[...]) }
    #expect(throws: WireError("mismatched end group tag")) {
      try WireReader.fields([0x0B, 0x13, 0x0C, 0x14][...])
    }
  }

  @Test func rejectsTruncatedInput() {
    #expect(throws: WireError.self) { try WireReader.fields([0x0a, 0x05, 0x61][...]) }
    #expect(throws: WireError.self) { try WireReader.fields([0x08, 0x80][...]) }
    #expect(throws: WireError.self) { try WireReader.fields([0x0d, 0x01, 0x02][...]) }
  }

  @Test func rejectsMismatchedEndGroups() {
    var writer = WireWriter()
    writer.writeTag(1, .startGroup)
    writer.writeTag(2, .endGroup)
    #expect(throws: WireError.self) { try WireReader.fields(writer.bytes[...]) }
  }

  @Test func rejectsFieldNumberZeroAndBadWireTypes() {
    #expect(throws: WireError.self) { try WireReader.fields([0x00, 0x01][...]) }
    #expect(throws: WireError.self) { try WireReader.fields([0x0e, 0x01][...]) }
  }

  @Test func rejectsOverlongVarints() {
    let bytes: [UInt8] = Array(repeating: 0xff, count: 9) + [0x02]
    var reader = WireReader(bytes[...])
    #expect(throws: WireError.self) { try reader.readVarint() }
  }
}
