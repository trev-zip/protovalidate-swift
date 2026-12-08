import Foundation
import ProtoWire

@testable import ProtoValidate

/// The fixtures' FileDescriptorSet, which Fixtures/generate.sh makes of Fixtures/*.proto.
let fixtureDescriptorSet: [UInt8] = {
  let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
  let url = directory.appendingPathComponent("Fixtures/fixtures.binpb")
  guard let data = try? Data(contentsOf: url) else {
    fatalError("cannot read \(url.path)")
  }
  return Array(data)
}()

/// A validator of the fixtures' types, shared by the tests.
let fixtureValidator: Validator = {
  do {
    return try Validator(descriptorSet: fixtureDescriptorSet)
  } catch {
    fatalError("cannot read the fixtures' descriptors: \(error)")
  }
}()

/// The fixtures' descriptors.
var fixturePool: DescriptorPool { fixtureValidator.pool }

/// An encoded message, written field by field.
func encode(_ body: (inout WireWriter) -> Void) -> [UInt8] {
  var writer = WireWriter()
  body(&writer)
  return writer.bytes
}

/// A message of a fixture type, read from its encoding.
func message(_ type: String, _ bytes: [UInt8]) throws -> MessageValue {
  try MessageValue(pool: fixturePool, descriptor: fixturePool.message(type)!, bytes: bytes[...])
}

/// The violations of a message, or none if it is valid; other errors are thrown.
func violations(_ type: String, _ bytes: [UInt8]) throws -> [Violation] {
  do {
    try fixtureValidator.compile(type).validate(bytes)
    return []
  } catch let error as ValidationError {
    return error.violations
  }
}
