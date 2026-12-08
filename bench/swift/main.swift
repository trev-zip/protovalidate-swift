// The Swift side of the benchmarks (see bench/README.md): protovalidate-swift on the messages the
// Go side writes (`bench cases DIR`), and cel-swift on the expressions of `DIR/cel.tsv`, timed as
// the Go side times protovalidate-go and cel-go, with its results in the same form.
//
//     protovalidate-bench-swift [-quick] [-filter RE] DIR
//
// It writes a line per benchmark: its name, `swift`, the median and fastest times per operation in
// nanoseconds, and what it checks, such as the number of violations.

import CEL
import ProtoValidate

#if canImport(Glibc)
  import Glibc
#elseif canImport(Musl)
  import Musl
#elseif canImport(Darwin)
  import Darwin
#endif

/// A failure that stops the benchmarks, with what to say.
struct BenchError: Error {
  var message: String

  init(_ message: String) {
    self.message = message
  }
}

/// How long each sample runs, and how many are taken.
struct Sampling {
  var sample: Duration
  var samples: Int
}

/// What a benchmarked function gives, so that its work is not optimized away.
@inline(never)
@_optimize(none)
func blackHole<T>(_ value: T) {}

struct Runner {
  var sampling = Sampling(sample: .milliseconds(20), samples: 25)
  var filter: Regex<AnyRegexOutput>

  /// Measures `body` as the benchmark `name`, which checks `check`, if the filter matches it, and
  /// writes its median and fastest times.
  func bench(_ name: String, _ check: String, _ body: () throws -> Void) rethrows {
    guard name.contains(filter) else { return }
    printError("\(name) (swift)")
    let (median, fastest) = try measure(body)
    writeAll(1, "\(name)\tswift\t\(format(median))\t\(format(fastest))\t\(check)\n")
  }

  /// The median and fastest of the sampling's times per call of `body`, in nanoseconds, with each
  /// sample calling it as many times as fill its time.
  func measure(_ body: () throws -> Void) rethrows -> (Double, Double) {
    var iterations = 1
    while true {
      let elapsed = try time(body, iterations)
      if elapsed >= sampling.sample / 4 {
        iterations = max(1, Int(Double(iterations) * (sampling.sample / elapsed)))
        break
      }
      iterations *= 2
    }
    var perCall: [Double] = []
    for _ in 0..<sampling.samples {
      perCall.append(nanoseconds(try time(body, iterations)) / Double(iterations))
    }
    perCall.sort()
    let n = perCall.count
    let median = n % 2 == 1 ? perCall[n / 2] : (perCall[n / 2 - 1] + perCall[n / 2]) / 2
    return (median, perCall[0])
  }

  func time(_ body: () throws -> Void, _ iterations: Int) rethrows -> Duration {
    let clock = ContinuousClock()
    let start = clock.now
    for _ in 0..<iterations {
      try body()
    }
    return clock.now - start
  }
}

// MARK: protovalidate

extension Runner {
  /// Making a validator, compiling each message type's rules, and validating each case from its
  /// encoding. Compiling a type is timed without the validator's cache of compiled types, with the
  /// CEL environments its rules need already made.
  func protovalidate(_ dir: String) throws {
    let descriptors = try read(dir, "descriptors.binpb")
    try bench("new", "ok") { blackHole(try Validator(descriptorSet: descriptors)) }

    let validator = try Validator(descriptorSet: descriptors)
    var compiled: Set<String> = []
    for line in try lines(dir, "cases.tsv") {
      let fields = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
      guard fields.count == 3 else {
        throw BenchError("cases.tsv: malformed line \(line)")
      }
      let (name, typeName, validity) = (fields[0], fields[1], fields[2])
      if compiled.insert(typeName).inserted {
        try bench("compile/\(typeName)", "ok") {
          blackHole(try validator.compileUncached(typeName))
        }
      }

      let encoded = try read(dir, "\(name).binpb")
      let type = try validator.compile(typeName)
      let check = try validationCheck(name) { try type.validate(encoded) }
      guard (check == "ok") == (validity == "valid") else {
        throw BenchError("\(name): expected it to be \(validity), got \(check)")
      }
      bench("validate/\(name)", check) {
        do {
          try type.validate(encoded)
        } catch {
          blackHole(error)
        }
      }
    }
  }

  /// "ok" for a message `validate` passes, and "violations=N" for one with N violations.
  func validationCheck(_ name: String, _ validate: () throws -> Void) throws -> String {
    do {
      try validate()
      return "ok"
    } catch let error as ValidationError {
      return "violations=\(error.violations.count)"
    } catch {
      throw BenchError("\(name): \(error)")
    }
  }
}

// MARK: CEL

extension Runner {
  /// Compiling (parsing, checking and planning) and evaluating cel.tsv's expressions, with the
  /// variables its comment declares, planned with the options protovalidate-swift plans rules'
  /// expressions with.
  func cel(_ dir: String) throws {
    let environment = try Environment(
      .variables([
        "name": .string,
        "email": .string,
        "age": .int,
        "score": .double,
        "tags": .list(.string),
        "scores": .map(key: .string, value: .int),
      ]))
    let activation = CEL.Variables([
      "name": Value("alice-example"),
      "email": Value("alice@example.com"),
      "age": Value(42),
      "score": Value(87.5),
      "tags": Value(["a", "b", "c", "d", "e"].map { Value($0) }),
      "scores": Value(["math": Value(90), "art": Value(75), "history": Value(82)]),
    ])
    func compile(_ expression: String) throws -> Program {
      try environment.program(environment.compile(expression), options: [.optimize])
    }
    for line in try lines(dir, "cel.tsv") {
      guard let tab = line.firstIndex(of: "\t") else {
        throw BenchError("cel.tsv: malformed line \(line)")
      }
      let name = String(line[..<tab])
      let expression = String(line[line.index(after: tab)...])
      let program: Program
      let check: String
      do {
        program = try compile(expression)
        check = try celCheck(program.evaluate(activation).value)
      } catch let error as BenchError {
        throw BenchError("\(name): \(error.message)")
      } catch {
        throw BenchError("\(name): \(error)")
      }
      try bench("cel_compile/\(name)", "ok") { blackHole(try compile(expression)) }
      try bench("cel_eval/\(name)", check) { blackHole(try program.evaluate(activation)) }
    }
  }

  /// A result as the Go side writes it: as Go formats it, and strings quoted.
  func celCheck(_ value: Value) throws -> String {
    switch value {
    case .bool(let b): return b ? "true" : "false"
    case .int(let i): return String(i)
    case .uint(let u): return String(u)
    case .string(let s): return quote(s)
    default: throw BenchError("unexpected result \(value)")
    }
  }

  /// A string quoted as Go's strconv.Quote quotes the printable ASCII cel.tsv's results are.
  func quote(_ s: String) -> String {
    var quoted = "\""
    for c in s {
      if c == "\"" || c == "\\" {
        quoted.append("\\")
      }
      quoted.append(c)
    }
    return quoted + "\""
  }
}

// MARK: Formatting and files

func nanoseconds(_ duration: Duration) -> Double {
  let (seconds, attoseconds) = duration.components
  return Double(seconds) * 1e9 + Double(attoseconds) / 1e9
}

/// Nanoseconds to one decimal place, as the Go side writes them.
func format(_ ns: Double) -> String {
  let tenths = Int64((ns * 10).rounded())
  return "\(tenths / 10).\(tenths % 10)"
}

func printError(_ message: String) {
  writeAll(2, message + "\n")
}

/// Writes all of `text` to the file descriptor `fd`, unbuffered, so that standard output and
/// standard error stay in order.
func writeAll(_ fd: Int32, _ text: String) {
  var text = text
  text.withUTF8 { buffer in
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

func read(_ dir: String, _ name: String) throws -> [UInt8] {
  let path = dir + "/" + name
  guard let file = fopen(path, "rb") else {
    throw BenchError("\(path): cannot open it")
  }
  defer { fclose(file) }
  var data: [UInt8] = []
  var buffer = [UInt8](repeating: 0, count: 65536)
  while true {
    let count = buffer.withUnsafeMutableBytes { fread($0.baseAddress, 1, $0.count, file) }
    if count == 0 {
      break
    }
    data.append(contentsOf: buffer[..<count])
  }
  if ferror(file) != 0 {
    throw BenchError("\(path): cannot read it")
  }
  return data
}

/// A file's lines, but for empty ones and comments.
func lines(_ dir: String, _ name: String) throws -> [String] {
  String(decoding: try read(dir, name), as: UTF8.self)
    .split(separator: "\n")
    .filter { !$0.hasPrefix("#") }
    .map(String.init)
}

// MARK: Main

func main() throws {
  let usage = "usage: protovalidate-bench-swift [-quick] [-filter RE] DIR"
  var arguments = CommandLine.arguments.dropFirst()
  var quick = false
  var filter = ""
  var dir: String?
  while let argument = arguments.popFirst() {
    switch argument {
    case "-quick":
      quick = true
    case "-filter":
      guard let value = arguments.popFirst() else { throw BenchError(usage) }
      filter = value
    case _ where dir == nil && !argument.hasPrefix("-"):
      dir = argument
    default:
      throw BenchError(usage)
    }
  }
  guard let dir else { throw BenchError(usage) }
  let regex: Regex<AnyRegexOutput>
  do {
    regex = try Regex(filter)
  } catch {
    throw BenchError("invalid filter: \(filter)")
  }
  var runner = Runner(filter: regex)
  if quick {
    runner.sampling = Sampling(sample: .milliseconds(1), samples: 3)
  }
  try runner.protovalidate(dir)
  try runner.cel(dir)
}

do {
  try main()
} catch let error as BenchError {
  printError("bench: \(error.message)")
  exit(1)
} catch {
  printError("bench: \(error)")
  exit(1)
}
