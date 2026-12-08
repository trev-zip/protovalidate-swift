// Copyright 2023-2026 Buf Technologies, Inc.
//
// Licensed under the Apache License, Version 2.0 (the "License");
// you may not use this file except in compliance with the License.
// You may obtain a copy of the License at
//
//      http://www.apache.org/licenses/LICENSE-2.0
//
// Unless required by applicable law or agreed to in writing, software
// distributed under the License is distributed on an "AS IS" BASIS,
// WITHOUT WARRANTIES OR CONDITIONS OF ANY KIND, either express or implied.
// See the License for the specific language governing permissions and
// limitations under the License.
//
// Ported from protovalidate-go internal/rules/rules.go, ipv4.go and ipv6.go: the network address
// checks of protovalidate's CEL functions (isHostname, isEmail, isIp, isIpPrefix, isHostAndPort).
// Strings are read as their UTF-8 bytes, as Go reads them.

/// The network address checks.
enum Net {
  /// Whether `val` is an email address, for example "foo@example.com".
  ///
  /// Conforms to the definition for a valid email address from the HTML standard
  /// (https://html.spec.whatwg.org/multipage/input.html#valid-e-mail-address), whose pattern
  /// protovalidate-go matches:
  ///
  ///     ^[a-zA-Z0-9.!#$%&'*+/=?^_`{|}~-]+@[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?
  ///     (?:\.[a-zA-Z0-9](?:[a-zA-Z0-9-]{0,61}[a-zA-Z0-9])?)*$
  static func isEmail(_ val: String) -> Bool {
    let s = Array(val.utf8)
    guard let at = s.firstIndex(of: UInt8(ascii: "@")), at > 0 else { return false }
    for c in s[..<at] where !isEmailLocal(c) {
      return false
    }
    // The domain: labels of 1 to 63 letters, digits and hyphens, neither starting nor ending with a
    // hyphen, separated by single dots.
    let domain = s[(at + 1)...]
    guard !domain.isEmpty else { return false }
    for label in domain.split(separator: UInt8(ascii: "."), omittingEmptySubsequences: false) {
      guard (1...63).contains(label.count), isAlnum(label.first!), isAlnum(label.last!) else {
        return false
      }
      for c in label where !isAlnum(c) && c != UInt8(ascii: "-") {
        return false
      }
    }
    return true
  }

  private static func isEmailLocal(_ c: UInt8) -> Bool {
    if isAlnum(c) { return true }
    return Array(".!#$%&'*+/=?^_`{|}~-".utf8).contains(c)
  }

  static func isAlnum(_ c: UInt8) -> Bool {
    (c >= 0x30 && c <= 0x39) || (c >= 0x41 && c <= 0x5a) || (c >= 0x61 && c <= 0x7a)
  }

  static func isDigit(_ c: UInt8) -> Bool {
    c >= 0x30 && c <= 0x39
  }

  /// Whether the string is an IPv4 or IPv6 address, optionally limited to a specific version.
  ///
  /// Version 0 means either 4 or 6. Passing a version other than 0, 4, or 6 always returns false.
  ///
  /// IPv4 addresses are expected in the dotted decimal format, for example "192.168.5.21". IPv6
  /// addresses are expected in their text representation, for example "::1", or
  /// "2001:0DB8:ABCD:0012::0".
  ///
  /// Both formats are well-defined in the internet standard RFC 3986. Zone identifiers for IPv6
  /// addresses (for example "fe80::a%en1") are supported.
  static func isIP(_ str: String, _ version: Int64) -> Bool {
    isIP(Array(str.utf8)[...], version)
  }

  static func isIP(_ str: ArraySlice<UInt8>, _ version: Int64) -> Bool {
    switch version {
    case 6:
      var ip = IPv6(str)
      return ip.address()
    case 4:
      var ip = IPv4(str)
      return ip.address()
    case 0:
      var v4 = IPv4(str)
      if v4.address() { return true }
      var v6 = IPv6(str)
      return v6.address()
    default:
      return false
    }
  }

  /// Whether the string is a valid IP with prefix length, optionally limited to a specific version
  /// (v4 or v6), and optionally requiring the host portion to be all zeros.
  ///
  /// An address prefix divides an IP address into a network portion, and a host portion. The
  /// prefix length specifies how many bits the network portion has. For example, the IPv6 prefix
  /// "2001:db8:abcd:0012::0/64" designates the left-most 64 bits as the network prefix.
  ///
  /// An address prefix may include a specific host address, for example
  /// "2001:db8:abcd:0012::1f/64". With strict = true, this is not permitted. The host portion
  /// must be all zeros, as in "2001:db8:abcd:0012::0/64".
  static func isIPPrefix(_ str: String, _ version: Int64, _ strict: Bool) -> Bool {
    let bytes = Array(str.utf8)[...]
    switch version {
    case 6:
      var ip = IPv6(bytes)
      return ip.addressPrefix() && (!strict || ip.isPrefixOnly())
    case 4:
      var ip = IPv4(bytes)
      return ip.addressPrefix() && (!strict || ip.isPrefixOnly())
    case 0:
      return isIPPrefix(str, 6, strict) || isIPPrefix(str, 4, strict)
    default:
      return false
    }
  }

  /// Whether the string is a valid hostname, for example "foo.example.com".
  ///
  /// A valid hostname follows the rules below:
  ///   - The name consists of one or more labels, separated by a dot (".").
  ///   - Each label can be 1 to 63 alphanumeric characters.
  ///   - A label can contain hyphens ("-"), but must not start or end with a hyphen.
  ///   - The right-most label must not be digits only.
  ///   - The name can have a trailing dot, for example "foo.example.com.".
  ///   - The name can be 253 characters at most, excluding the optional trailing dot.
  static func isHostname(_ val: String) -> Bool {
    isHostname(Array(val.utf8)[...])
  }

  static func isHostname(_ val: ArraySlice<UInt8>) -> Bool {
    var str = val
    if str.last == UInt8(ascii: ".") {
      str = str.dropLast()
    }
    // The 253-character limit excludes the optional trailing dot, so measure after stripping it.
    if str.count > 253 {
      return false
    }
    var allDigits = false
    // split hostname on '.' and validate each part
    for part in str.split(separator: UInt8(ascii: "."), omittingEmptySubsequences: false) {
      allDigits = true
      // if part is empty, longer than 63 chars, or starts/ends with '-', it is invalid
      let l = part.count
      if l == 0 || l > 63 || part.first == UInt8(ascii: "-") || part.last == UInt8(ascii: "-") {
        return false
      }
      for c in part {
        // if the character is not a-z, A-Z, 0-9, or '-', it is invalid
        if !isAlnum(c) && c != UInt8(ascii: "-") {
          return false
        }
        allDigits = allDigits && isDigit(c)
      }
    }
    // the last part cannot be all numbers
    return !allDigits
  }

  /// Whether the string is a valid host/port pair, for example "example.com:8080".
  ///
  /// If the argument portRequired is true, the port is required. If the argument is false, the
  /// port is optional.
  ///
  /// The host can be one of:
  ///   - An IPv4 address in dotted decimal format, for example "192.168.0.1".
  ///   - An IPv6 address enclosed in square brackets, for example "[::1]".
  ///   - A hostname, for example "example.com".
  ///
  /// The port is separated by a colon. It must be non-empty, with a decimal number in the range of
  /// 0-65535, inclusive.
  static func isHostAndPort(_ val: String, _ portRequired: Bool) -> Bool {
    let str = Array(val.utf8)
    if str.isEmpty {
      return false
    }
    let splitIdx = str.lastIndex(of: UInt8(ascii: ":")) ?? -1
    if str[0] == UInt8(ascii: "[") {
      let end = str.lastIndex(of: UInt8(ascii: "]")) ?? -1
      switch end + 1 {
      case str.count:  // no port
        return !portRequired && end >= 1 && isIP(str[1..<end], 6)
      case splitIdx:  // port
        return end >= 1 && isIP(str[1..<end], 6) && isPort(str[(splitIdx + 1)...])
      default:  // malformed
        return false
      }
    }
    if splitIdx < 0 {
      return !portRequired && (isHostname(str[...]) || isIP(str[...], 4))
    }
    let host = str[0..<splitIdx]
    let port = str[(splitIdx + 1)...]
    return (isHostname(host) || isIP(host, 4)) && isPort(port)
  }

  /// Whether the string is a valid port for isHostAndPort.
  private static func isPort(_ str: ArraySlice<UInt8>) -> Bool {
    if str.isEmpty {
      return false
    }
    for c in str where !isDigit(c) {
      return false
    }
    if str.count > 1 && str.first == UInt8(ascii: "0") {
      // bad leading 0
      return false
    }
    guard str.count <= 5 else { return false }
    var value = 0
    for c in str {
      value = value * 10 + Int(c - 0x30)
    }
    return value <= 65535
  }
}

/// An IPv4 address parser.
struct IPv4 {
  let str: ArraySlice<UInt8>
  var index: Int
  var octets: [UInt8] = []
  var prefixLen: Int64 = 0

  init(_ str: ArraySlice<UInt8>) {
    self.str = str
    index = str.startIndex
  }

  /// The 32-bit value of an address parsed through address() or addressPrefix(), or 0 if no
  /// address was parsed successfully.
  func getBits() -> UInt32 {
    guard octets.count == 4 else { return 0 }
    return UInt32(octets[0]) << 24 | UInt32(octets[1]) << 16 | UInt32(octets[2]) << 8
      | UInt32(octets[3])
  }

  /// Whether all bits to the right of the prefix-length are all zeros. Behavior is undefined if
  /// addressPrefix() has not been called before, or has returned false.
  func isPrefixOnly() -> Bool {
    let bits = getBits()
    let mask: UInt32 = prefixLen == 32 ? 0xffff_ffff : ~(0xffff_ffff >> UInt32(prefixLen))
    return bits == bits & mask
  }

  /// Parses an IPv4 Address in dotted decimal notation.
  mutating func address() -> Bool {
    addressPart() && index == str.endIndex
  }

  /// Parses an IPv4 Address prefix.
  mutating func addressPrefix() -> Bool {
    addressPart() && take(UInt8(ascii: "/")) && prefixLength() && index == str.endIndex
  }

  /// Parses the length of the prefix and stores the value in prefixLen.
  mutating func prefixLength() -> Bool {
    let start = index
    while digit() {
      if index - start > 2 {
        // max prefix-length is 32 bits, so anything more than 2 digits is invalid
        return false
      }
    }
    let s = str[start..<index]
    if s.isEmpty {
      // too short
      return false
    }
    if s.count > 1 && s.first == UInt8(ascii: "0") {
      // bad leading 0
      return false
    }
    let value = decimal(s)
    if value > 32 {
      // max 32 bits
      return false
    }
    prefixLen = value
    return true
  }

  /// Parses str from the current index to determine an address part.
  mutating func addressPart() -> Bool {
    let start = index
    if decOctet() && take(UInt8(ascii: ".")) && decOctet() && take(UInt8(ascii: ".")) && decOctet()
      && take(UInt8(ascii: ".")) && decOctet()
    {
      return true
    }
    index = start
    return false
  }

  /// Parses str from the current index to determine a decimal octet.
  mutating func decOctet() -> Bool {
    let start = index
    while digit() {
      if index - start > 3 {
        // decimal octet can be three characters at most
        return false
      }
    }
    let s = str[start..<index]
    if s.isEmpty {
      // too short
      return false
    }
    if s.count > 1 && s.first == UInt8(ascii: "0") {
      // bad leading 0
      return false
    }
    let value = decimal(s)
    if value > 255 {
      return false
    }
    octets.append(UInt8(value))
    return true
  }

  /// Parses the rule:
  ///
  ///     DIGIT = %x30-39  ; 0-9
  mutating func digit() -> Bool {
    guard index < str.endIndex, Net.isDigit(str[index]) else { return false }
    index += 1
    return true
  }

  /// Reports whether the current position in the string is the character char.
  mutating func take(_ char: UInt8) -> Bool {
    guard index < str.endIndex, str[index] == char else { return false }
    index += 1
    return true
  }
}

/// The value of at most a few decimal digits.
private func decimal(_ digits: ArraySlice<UInt8>) -> Int64 {
  var value: Int64 = 0
  for c in digits {
    value = value * 10 + Int64(c - 0x30)
  }
  return value
}

/// An IPv6 address parser.
struct IPv6 {
  let str: ArraySlice<UInt8>
  var index: Int
  /// 16-bit pieces found.
  var pieces: [UInt16] = []
  /// Number of 16-bit pieces found when double colon was found.
  var doubleColonAt = -1
  var doubleColonSeen = false
  /// Dotted notation for right-most 32 bits.
  var dottedRaw: ArraySlice<UInt8> = []
  /// Dotted notation successfully parsed as IPv4.
  var dottedAddr: IPv4?
  var zoneIDFound = false
  /// 0 - 128.
  var prefixLen: Int64 = 0

  init(_ str: ArraySlice<UInt8>) {
    self.str = str
    index = str.startIndex
  }

  /// The 128-bit value of an address parsed through address() or addressPrefix(), as a 2-tuple of
  /// 64-bit values, or [0, 0] if no address was parsed successfully.
  func getBits() -> (UInt64, UInt64) {
    var p16 = pieces
    // handle dotted decimal, add to p16
    if let dottedAddr {
      let dotted32 = dottedAddr.getBits()  // right-most 32 bits
      p16.append(UInt16(dotted32 >> 16))
      p16.append(UInt16(truncatingIfNeeded: dotted32))
    }
    // handle double colon, fill pieces with 0
    if doubleColonSeen {
      while p16.count < 8 {
        p16.insert(0, at: doubleColonAt)
      }
    }
    guard p16.count == 8 else { return (0, 0) }
    return (
      UInt64(p16[0]) << 48 | UInt64(p16[1]) << 32 | UInt64(p16[2]) << 16 | UInt64(p16[3]),
      UInt64(p16[4]) << 48 | UInt64(p16[5]) << 32 | UInt64(p16[6]) << 16 | UInt64(p16[7])
    )
  }

  /// Whether all bits to the right of the prefix-length are all zeros. Behavior is undefined if
  /// addressPrefix() has not been called before, or has returned false.
  func isPrefixOnly() -> Bool {
    // For each 64-bit piece of the address, require that values to the right of the prefix are
    // zero
    let (high, low) = getBits()
    for (idx, p64) in [high, low].enumerated() {
      let size = prefixLen - 64 * Int64(idx)
      let mask: UInt64
      if size >= 64 {
        mask = 0xffff_ffff_ffff_ffff
      } else if size < 0 {
        mask = 0
      } else {
        mask = ~(0xffff_ffff_ffff_ffff >> UInt64(size))
      }
      if p64 != p64 & mask {
        return false
      }
    }
    return true
  }

  /// Parses an IPv6 Address following RFC 4291, with optional zone id following RFC 4007.
  mutating func address() -> Bool {
    addressPart() && index == str.endIndex
  }

  /// Parses an IPv6 Address Prefix following RFC 4291. Zone id is not permitted.
  mutating func addressPrefix() -> Bool {
    addressPart() && !zoneIDFound && take(UInt8(ascii: "/")) && prefixLength()
      && index == str.endIndex
  }

  /// Parses the length of the prefix and stores the value in prefixLen.
  mutating func prefixLength() -> Bool {
    let start = index
    while digit() {
      if index - start > 3 {
        return false
      }
    }
    let s = str[start..<index]
    if s.isEmpty {
      // too short
      return false
    }
    if s.count > 1 && s.first == UInt8(ascii: "0") {
      // bad leading 0
      return false
    }
    let value = decimal(s)
    if value > 128 {
      // max 128 bits
      return false
    }
    prefixLen = value
    return true
  }

  /// Stores the dotted notation for right-most 32 bits in dottedRaw / dottedAddr if found.
  mutating func addressPart() -> Bool {
    while index < str.endIndex {
      // dotted notation for right-most 32 bits, e.g. 0:0:0:0:0:ffff:192.1.56.10
      if (doubleColonSeen || pieces.count == 6) && dotted() {
        var dotted = IPv4(dottedRaw)
        if dotted.address() {
          dottedAddr = dotted
          return true
        }
        return false
      }
      switch h16() {
      case .error:
        return false
      case .found:
        continue
      case .none:
        break
      }
      if take(UInt8(ascii: ":")) {
        if take(UInt8(ascii: ":")) {
          if doubleColonSeen {
            return false
          }
          doubleColonSeen = true
          doubleColonAt = pieces.count
          if take(UInt8(ascii: ":")) {
            return false
          }
        } else if index == str.startIndex + 1 || index == str.endIndex {
          // invalid - string cannot start or end on single colon
          return false
        }
        continue
      }
      if str[index] == UInt8(ascii: "%") && !zoneID() {
        return false
      }
      break
    }
    if doubleColonSeen {
      return pieces.count < 8
    }
    return pieces.count == 8
  }

  /// Parses the rule from RFC 6874:
  ///
  ///     ZoneID = 1*( unreserved / pct-encoded )
  ///
  /// There is no definition for the character set allowed in the zone identifier. RFC 4007 permits
  /// basically any non-null string.
  mutating func zoneID() -> Bool {
    let start = index
    if take(UInt8(ascii: "%")) {
      if str.endIndex - index > 0 {
        // permit any non-null string
        index = str.endIndex
        zoneIDFound = true
        return true
      }
    }
    index = start
    zoneIDFound = false
    return false
  }

  /// Parses the rule:
  ///
  ///     1*3DIGIT "." 1*3DIGIT "." 1*3DIGIT "." 1*3DIGIT
  ///
  /// Stores match in dottedRaw.
  mutating func dotted() -> Bool {
    let start = index
    dottedRaw = []
    while digit() || take(UInt8(ascii: ".")) {
      // Consume '*( DIGIT "." )'
    }
    if index - start >= 7 {
      dottedRaw = str[start..<index]
      return true
    }
    index = start
    return false
  }

  enum H16 {
    case found, none, error
  }

  /// Parses the rule:
  ///
  ///     h16 = 1*4HEXDIG
  ///
  /// If 1-4 hex digits are found, the parsed 16-bit unsigned integer is stored in pieces. If more
  /// than 4 hex digits are found, it is an error.
  mutating func h16() -> H16 {
    let start = index
    while hexdig() {
      if index - start > 4 {
        // too long: a string of more than four valid hex digits is invalid in ipv6 addresses.
        return .error
      }
    }
    let s = str[start..<index]
    if s.isEmpty {
      // too short: no hex digits at the current position, which is not an error.
      return .none
    }
    var value: UInt16 = 0
    for c in s {
      value = value << 4 | UInt16(hexValue(c))
    }
    pieces.append(value)
    return .found
  }

  /// Parses the rule:
  ///
  ///     HEXDIG =  DIGIT / "A" / "B" / "C" / "D" / "E" / "F"
  mutating func hexdig() -> Bool {
    guard index < str.endIndex, isHexDigit(str[index]) else { return false }
    index += 1
    return true
  }

  /// Parses the rule:
  ///
  ///     DIGIT = %x30-39  ; 0-9
  mutating func digit() -> Bool {
    guard index < str.endIndex, Net.isDigit(str[index]) else { return false }
    index += 1
    return true
  }

  /// Reports whether the current position in the string is the character char.
  mutating func take(_ char: UInt8) -> Bool {
    guard index < str.endIndex, str[index] == char else { return false }
    index += 1
    return true
  }
}

func isHexDigit(_ c: UInt8) -> Bool {
  Net.isDigit(c) || (c >= 0x61 && c <= 0x66) || (c >= 0x41 && c <= 0x46)
}

func hexValue(_ c: UInt8) -> UInt8 {
  switch c {
  case 0x30...0x39: c - 0x30
  case 0x61...0x66: c - 0x61 + 10
  case 0x41...0x46: c - 0x41 + 10
  default: 0
  }
}
