// The executor of protovalidate's conformance tests: reads a
// buf.validate.conformance.harness.TestConformanceRequest from standard input and writes its
// TestConformanceResponse to standard output. The harness, protovalidate-conformance, runs it.

import ProtoValidate
import ProtoWire

#if canImport(Darwin)
  import Darwin
#elseif canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#endif

/// Every byte of standard input.
func readStandardInput() -> [UInt8] {
  var input: [UInt8] = []
  var buffer = [UInt8](repeating: 0, count: 65536)
  while true {
    let count = buffer.withUnsafeMutableBytes { read(0, $0.baseAddress, $0.count) }
    if count <= 0 {
      break
    }
    input.append(contentsOf: buffer[..<count])
  }
  return input
}

func writeAll(_ fd: Int32, _ bytes: [UInt8]) {
  bytes.withUnsafeBytes { buffer in
    var offset = 0
    while offset < buffer.count {
      let written = write(fd, buffer.baseAddress! + offset, buffer.count - offset)
      if written <= 0 {
        exit(1)
      }
      offset += written
    }
  }
}

/// A case: its name, and its message's type and encoding from the Any.
struct Case {
  var name: String
  var type: String
  var value: [UInt8]
}

/// The result of a case, as TestResult has it: success 1, validation_error 2, compilation_error 3,
/// runtime_error 4, unexpected_error 5.
enum Result {
  case success
  case validation([Violation])
  case compilation(String)
  case runtime(String)
  case unexpected(String)

  func write(to writer: inout WireWriter) {
    switch self {
    case .success: writer.writeBoolField(1, true)
    case .validation(let violations): writer.writeBytesField(2, Violation.encode(violations))
    case .compilation(let message): writer.writeStringField(3, message)
    case .runtime(let message): writer.writeStringField(4, message)
    case .unexpected(let message): writer.writeStringField(5, message)
    }
  }
}

/// TestConformanceRequest: fdset 2, cases 3 (map<string, Any>).
func readRequest(_ request: [UInt8]) throws -> (descriptorSet: [UInt8], cases: [Case]) {
  let bytes = request[...]
  var descriptorSet: [UInt8] = []
  var cases: [Case] = []
  for field in try WireReader.fields(bytes) {
    switch field.number {
    case 2:
      descriptorSet += try field.payload(in: bytes)
    case 3:
      cases.append(try readCase(try field.payload(in: bytes)))
    default:
      break
    }
  }
  return (descriptorSet, cases)
}

/// A map entry: key 1, value 2 (Any: type_url 1, value 2).
func readCase(_ entry: ArraySlice<UInt8>) throws -> Case {
  var name = ""
  var any: [UInt8] = []
  for field in try WireReader.fields(entry) {
    switch field.number {
    case 1: name = String(decoding: try field.payload(in: entry), as: UTF8.self)
    case 2: any += try field.payload(in: entry)
    default: break
    }
  }
  var url = ""
  var value: [UInt8] = []
  for field in try WireReader.fields(any[...]) {
    switch field.number {
    case 1: url = String(decoding: try field.payload(in: any[...]), as: UTF8.self)
    case 2: value += try field.payload(in: any[...])
    default: break
    }
  }
  let type =
    url.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? url
  return Case(name: name, type: type, value: value)
}

func run(_ validator: Validator, _ testCase: Case) -> Result {
  do {
    try validator.compile(testCase.type).validate(testCase.value)
    return .success
  } catch let error as ValidationError {
    return .validation(error.violations)
  } catch let error as CompilationError {
    return .compilation(error.message)
  } catch let error as RuntimeError {
    return .runtime(error.message)
  } catch {
    return .unexpected("\(error)")
  }
}

/// TestConformanceResponse: results 1 (map<string, TestResult>).
func respond(_ request: [UInt8]) -> [UInt8] {
  var writer = WireWriter()
  let results: [(String, Result)]
  do {
    let (descriptorSet, cases) = try readRequest(request)
    do {
      let validator = try Validator(descriptorSet: descriptorSet)
      results = cases.map { ($0.name, run(validator, $0)) }
    } catch {
      results = cases.map { ($0.name, .unexpected("\(error)")) }
    }
  } catch {
    writeAll(2, Array("cannot read the request: \(error)\n".utf8))
    exit(1)
  }
  for (name, result) in results {
    writer.writeMessageField(1) { entry in
      entry.writeStringField(1, name)
      entry.writeMessageField(2) { result.write(to: &$0) }
    }
  }
  return writer.bytes
}

writeAll(1, respond(readStandardInput()))
