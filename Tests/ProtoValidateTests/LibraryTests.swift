import CEL
import ProtoWire
import Testing

@testable import ProtoValidate

/// protovalidate's CEL functions, through the environment rules' expressions run in.
@Suite struct LibraryTests {
  static let environment: Environment = {
    do {
      return try Environment(
        options: ProtoValidateLibrary.options(provider: PoolTypeProvider(pool: fixturePool)) + [
          .variable("test", .object("example.v1.Address"))
        ])
    } catch {
      fatalError("cannot make the environment: \(error)")
    }
  }()

  func evaluate(_ expression: String) throws -> Value {
    let program = try Self.environment.program(
      try Self.environment.compile(expression), options: [.optimize])
    let address = try message("example.v1.Address", encode { $0.writeStringField(1, "Oslo") })
    return try program.evaluate(["test": .object(address)]).value
  }

  // From protovalidate-go's cel/library_test.go.
  @Test(arguments: [
    ("0.0.isInf()", false),
    ("0.0.isNan()", false),
    ("(1.0/0.0).isInf()", true),
    ("(1.0/0.0).isInf(0)", true),
    ("(1.0/0.0).isInf(1)", true),
    ("(1.0/0.0).isInf(-1)", false),
    ("(-1.0/0.0).isInf()", true),
    ("(-1.0/0.0).isInf(0)", true),
    ("(-1.0/0.0).isInf(1)", false),
    ("(-1.0/0.0).isInf(-1)", true),
    ("(0.0/0.0).isNan()", true),
    ("(0.0/0.0).isInf()", false),
    ("(1.0/0.0).isNan()", false),
    ("[].unique()", true),
    ("[true].unique()", true),
    ("[true, false].unique()", true),
    ("[true, true].unique()", false),
    ("[1, 2, 3].unique()", true),
    ("[1, 2, 1].unique()", false),
    ("[1u, 2u, 3u].unique()", true),
    ("[1u, 2u, 2u].unique()", false),
    ("[1.0, 2.0, 3.0].unique()", true),
    ("[3.0,2.0,3.0].unique()", false),
    ("['abc', 'def'].unique()", true),
    ("['abc', 'abc'].unique()", false),
    ("[b'abc', b'123'].unique()", true),
    ("[b'123', b'123'].unique()", false),
    ("'1.2.3.0/24'.isIpPrefix()", true),
    ("'1.2.3.4/24'.isIpPrefix()", true),
    ("'1.2.3.0/24'.isIpPrefix(true)", true),
    ("'1.2.3.4/24'.isIpPrefix(true)", false),
    ("'fd7a:115c:a1e0:ab12:4843:cd96:626b:4000/118'.isIpPrefix()", true),
    ("'fd7a:115c:a1e0:ab12:4843:cd96:626b:430b/118'.isIpPrefix()", true),
    ("'fd7a:115c:a1e0:ab12:4843:cd96:626b:430b/118'.isIpPrefix(true)", false),
    ("'1.2.3.4'.isIpPrefix()", false),
    ("'fd7a:115c:a1e0:ab12:4843:cd96:626b:430b'.isIpPrefix()", false),
    ("'1.2.3.0/24'.isIpPrefix(4)", true),
    ("'1.2.3.4/24'.isIpPrefix(4)", true),
    ("'1.2.3.0/24'.isIpPrefix(4,true)", true),
    ("'1.2.3.4/24'.isIpPrefix(4,true)", false),
    ("'fd7a:115c:a1e0:ab12:4843:cd96:626b:4000/118'.isIpPrefix(4)", false),
    ("'fd7a:115c:a1e0:ab12:4843:cd96:626b:4000/118'.isIpPrefix(6)", true),
    ("'fd7a:115c:a1e0:ab12:4843:cd96:626b:430b/118'.isIpPrefix(6)", true),
    ("'fd7a:115c:a1e0:ab12:4843:cd96:626b:4000/118'.isIpPrefix(6,true)", true),
    ("'fd7a:115c:a1e0:ab12:4843:cd96:626b:430b/118'.isIpPrefix(6,true)", false),
    ("'1.2.3.0/24'.isIpPrefix(6)", false),
    ("'foo@example.com'.isEmail()", true),
    ("'<foo@example.com>'.isEmail()", false),
    ("'  foo@example.com'.isEmail()", false),
    ("'foo@example.com    '.isEmail()", false),
    ("getField(test, 'city') == 'Oslo'", true),
    ("b'abc'.contains(b'bc')", true),
    ("b'abc'.contains(b'cb')", false),
    ("b'abc'.startsWith(b'ab')", true),
    ("b'abc'.endsWith(b'bc')", true),
    ("b'abc'.endsWith(b'ab')", false),
    ("'example.com:8080'.isHostAndPort(true)", true),
    ("'example.com'.isHostAndPort(true)", false),
    ("'1.2.3.4'.isIp(4)", true),
    ("'::1'.isIp(4)", false),
    ("'https://example.com'.isUri()", true),
    ("'./relative'.isUriRef()", true),
    ("'foo.example.com'.isHostname()", true),
    ("[1.0, -0.0, 0.0].unique()", false),
    ("[0.0/0.0, 0.0/0.0].unique()", true),
  ])
  func evaluates(_ expression: String, _ expected: Bool) throws {
    #expect(try evaluate(expression) == .bool(expected))
  }

  @Test func getFieldOfAMissingFieldIsAnError() throws {
    #expect(throws: EvalError.self) { try evaluate("getField(test, 'nope') == ''") }
  }

  @Test func getFieldOfANonMessageIsAnError() throws {
    #expect(throws: EvalError.self) { try evaluate("getField(0, 'city') == ''") }
  }
}

@Suite struct NetTests {
  @Test(arguments: [
    ("example.com", true),
    ("example.com.", true),
    ("a-b.c", true),
    ("-a.c", false),
    ("a-.c", false),
    ("a..c", false),
    ("", false),
    ("123", false),
    ("a.123", false),
    ("123.a", true),
    ("ex_ample.com", false),
    (String(repeating: "a", count: 63) + ".com", true),
    (String(repeating: "a", count: 64) + ".com", false),
  ])
  func hostnames(_ host: String, _ valid: Bool) {
    #expect(Net.isHostname(host) == valid)
  }

  @Test func hostnamesAreAtMost253CharactersWithoutTheTrailingDot() {
    let label = String(repeating: "a", count: 61)
    let name = [label, label, label, label].joined(separator: ".") + ".a"  // 4 * 62 + 1 = 249
    #expect(Net.isHostname(name + "aaaa"))  // 253
    #expect(Net.isHostname(name + "aaaa."))
    #expect(!Net.isHostname(name + "aaaaa"))  // 254
  }

  @Test(arguments: [
    ("foo@example.com", true),
    ("foo.bar+baz@a-b.example", true),
    ("@example.com", false),
    ("foo@", false),
    ("foo@-example.com", false),
    ("foo@example-.com", false),
    ("foo@example..com", false),
    ("foo@bar@example.com", false),
    ("fö@example.com", false),
    ("foo@" + String(repeating: "a", count: 64), false),
  ])
  func emails(_ address: String, _ valid: Bool) {
    #expect(Net.isEmail(address) == valid)
  }

  @Test(arguments: [
    ("192.168.0.1", Int64(0), true),
    ("192.168.0.1", 4, true),
    ("192.168.0.1", 6, false),
    ("256.0.0.1", 0, false),
    ("01.0.0.1", 0, false),
    ("1.2.3", 0, false),
    ("::1", 0, true),
    ("::1", 6, true),
    ("2001:0DB8:ABCD:0012::0", 0, true),
    ("::ffff:192.1.56.10", 0, true),
    ("fe80::a%en1", 0, true),
    ("fe80::a%", 0, false),
    (":1::1", 0, false),
    ("1::1::1", 0, false),
    ("12345::1", 0, false),
    ("1:2:3:4:5:6:7:8", 0, true),
    ("1:2:3:4:5:6:7:8:9", 0, false),
    ("192.168.0.1", 5, false),
  ])
  func addresses(_ address: String, _ version: Int64, _ valid: Bool) {
    #expect(Net.isIP(address, version) == valid)
  }

  @Test(arguments: [
    ("192.168.1.0/24", Int64(0), false, true),
    ("192.168.1.1/24", 0, true, false),
    ("192.168.1.0/33", 0, false, false),
    ("192.168.1.0/024", 0, false, false),
    ("2001:db8::/32", 6, true, true),
    ("2001:db8::1/32", 6, true, false),
    ("2001:db8::/129", 6, false, false),
    ("fe80::1%en0/64", 6, false, false),
    ("::/0", 0, true, true),
  ])
  func prefixes(_ prefix: String, _ version: Int64, _ strict: Bool, _ valid: Bool) {
    #expect(Net.isIPPrefix(prefix, version, strict) == valid)
  }

  @Test(arguments: [
    ("example.com:8080", true, true),
    ("example.com", false, true),
    ("example.com", true, false),
    ("192.168.0.1:0", true, true),
    ("[::1]:443", true, true),
    ("[::1]", false, true),
    ("[::1]", true, false),
    ("[::1]x", false, false),
    ("example.com:65536", true, false),
    ("example.com:080", true, false),
    ("example.com:", true, false),
    ("", false, false),
  ])
  func hostsAndPorts(_ value: String, _ portRequired: Bool, _ valid: Bool) {
    #expect(Net.isHostAndPort(value, portRequired) == valid)
  }
}

@Suite struct URITests {
  @Test(arguments: [
    ("https://example.com/foo/bar?baz=quux#frag", true),
    ("https://user:pass@example.com:8080/", true),
    ("urn:isbn:0451450523", true),
    ("https://[::1]/", true),
    ("https://[fe80::a%25en1]/", true),
    ("https://[v1.fe80::a+en1]/", true),
    ("https://example.com/%E2%82%AC", true),
    ("https://%E2%82%AC.example/", true),
    ("https://%ff.example/", false),
    ("https://example.com/ space", false),
    ("./foo", false),
    ("1http://example.com", false),
    ("https://example.com:port/", false),
    ("https://exa%2", false),
  ])
  func uris(_ uri: String, _ valid: Bool) {
    #expect(URI.isURI(uri) == valid)
  }

  @Test(arguments: [
    ("./foo/bar?query", true),
    ("//example.com/path", true),
    ("", true),
    ("#frag", true),
    ("https://example.com", true),
    ("a:b:c", true),
    ("foo bar", false),
    ("%zz", false),
  ])
  func uriReferences(_ uri: String, _ valid: Bool) {
    #expect(URI.isURIRef(uri) == valid)
  }

  @Test func validUTF8IsToldFromInvalid() {
    #expect(isValidUTF8(Array("héllo".utf8)))
    #expect(!isValidUTF8([0xff]))
    #expect(!isValidUTF8([0xc3]))
  }
}
