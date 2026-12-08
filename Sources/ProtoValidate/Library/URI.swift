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
// Ported from protovalidate-go internal/rules/uri.go and rules.go (IsURI, IsURIRef): URIs and URI
// references (RFC 3986, with RFC 6874's zone IDs), rule for rule, to accept exactly what it does,
// including where a rule that failed leaves the position. Strings are read as their UTF-8 bytes,
// as Go reads them.

/// A URI parser.
struct URI {
  let str: [UInt8]
  var index = 0
  var pctEncodedFound = false

  init(_ str: String) {
    self.str = Array(str.utf8)
  }

  /// Whether `val` is a URI, for example "https://example.com/foo/bar?baz=quux#frag".
  ///
  /// URI is defined in the internet standard RFC 3986. Zone Identifiers in IPv6 address literals
  /// are supported (RFC 6874).
  static func isURI(_ val: String) -> Bool {
    var uri = URI(val)
    return uri.uri()
  }

  /// Whether `val` is a URI Reference - a URI such as
  /// "https://example.com/foo/bar?baz=quux#frag", or a Relative Reference such as
  /// "./foo/bar?query".
  static func isURIRef(_ val: String) -> Bool {
    var uri = URI(val)
    return uri.uriReference()
  }

  /// Parses the rule:
  ///
  ///     URI = scheme ":" hier-part [ "?" query ] [ "#" fragment ]
  mutating func uri() -> Bool {
    let start = index
    if !(scheme() && take(":") && hierPart()) {
      index = start
      return false
    }
    if take("?") && !query() {
      return false
    }
    if take("#") && !fragment() {
      return false
    }
    if index != str.count {
      index = start
      return false
    }
    return true
  }

  /// Parses the rule:
  ///
  ///     URI-reference = URI / relative-ref
  mutating func uriReference() -> Bool {
    uri() || relativeRef()
  }

  /// Parses the rule:
  ///
  ///     hier-part = "//" authority path-abempty.
  ///               / path-absolute
  ///               / path-rootless
  ///               / path-empty
  mutating func hierPart() -> Bool {
    let start = index
    if takeDoubleSlash() && authority() && pathAbempty() {
      return true
    }
    index = start
    return pathAbsolute() || pathRootless() || pathEmpty()
  }

  /// Parses the rule:
  ///
  ///     relative-ref = relative-part [ "?" query ] [ "#" fragment ]
  mutating func relativeRef() -> Bool {
    let start = index
    if !relativePart() {
      return false
    }
    if take("?") && !query() {
      index = start
      return false
    }
    if take("#") && !fragment() {
      index = start
      return false
    }
    if index != str.count {
      index = start
      return false
    }
    return true
  }

  /// Parses the rule:
  ///
  ///     relative-part = "//" authority path-abempty
  ///                   / path-absolute
  ///                   / path-noscheme
  ///                   / path-empty
  mutating func relativePart() -> Bool {
    let start = index
    if takeDoubleSlash() && authority() && pathAbempty() {
      return true
    }
    index = start
    return pathAbsolute() || pathNoscheme() || pathEmpty()
  }

  /// Parses the rule:
  ///
  ///     scheme = ALPHA *( ALPHA / DIGIT / "+" / "-" / "." )
  ///
  /// Terminated by ":".
  mutating func scheme() -> Bool {
    let start = index
    if alpha() {
      while alpha() || digit() || take("+") || take("-") || take(".") {}
      if peek(":") {
        return true
      }
    }
    index = start
    return false
  }

  /// Parses the rule:
  ///
  ///     authority = [ userinfo "@" ] host [ ":" port ]
  ///
  /// Lead by double slash ("") and terminated by "/", "?", "#", or end of URI.
  mutating func authority() -> Bool {
    let start = index
    if userinfo() {
      if !take("@") {
        index = start
        return false
      }
    }
    if !host() {
      index = start
      return false
    }
    if take(":") {
      if !port() {
        index = start
        return false
      }
    }
    if !isAuthorityEnd() {
      index = start
      return false
    }
    return true
  }

  /// Reports whether the current position is the end of the authority.
  ///
  ///     The authority component [...] is terminated by the next slash ("/"), question mark
  ///     ("?"), or number sign ("#") character, or by the end of the URI.
  func isAuthorityEnd() -> Bool {
    index >= str.count || str[index] == UInt8(ascii: "?") || str[index] == UInt8(ascii: "#")
      || str[index] == UInt8(ascii: "/")
  }

  /// Parses the rule:
  ///
  ///     userinfo = *( unreserved / pct-encoded / sub-delims / ":" )
  ///
  /// Terminated by "@" in authority.
  mutating func userinfo() -> Bool {
    let start = index
    while true {
      if unreserved() || pctEncoded() || subDelims() || take(":") {
        continue
      }
      if index < str.count && str[index] == UInt8(ascii: "@") {
        return true
      }
      index = start
      return false
    }
  }

  /// Verifies that the percent-encoded bytes of a host decode to valid UTF-8.
  func checkHostPctEncoded(_ s: ArraySlice<UInt8>) -> Bool {
    var escaped: [UInt8] = []
    escaped.reserveCapacity(s.count)
    var i = s.startIndex
    while i < s.endIndex {
      if s[i] == UInt8(ascii: "%") {
        escaped.append(hexValue(s[i + 1]) << 4 | hexValue(s[i + 2]))
        i += 3
      } else {
        escaped.append(s[i])
        i += 1
      }
    }
    return isValidUTF8(escaped)
  }

  /// Parses the rule:
  ///
  ///     host = IP-literal / IPv4address / reg-name.
  mutating func host() -> Bool {
    let start = index
    pctEncodedFound = false
    // Note: IPv4address is a subset of reg-name
    if (peek("[") && ipLiteral()) || regName() {
      if pctEncodedFound {
        let rawHost = str[start..<index]
        // RFC 3986:
        // > URI producing applications must not use percent-encoding in host
        // > unless it is used to represent a UTF-8 character sequence.
        if !checkHostPctEncoded(rawHost) {
          return false
        }
      }
      return true
    }
    return false
  }

  /// Parses the rule:
  ///
  ///     port = *DIGIT
  ///
  /// Terminated by end of authority.
  mutating func port() -> Bool {
    let start = index
    while digit() {}
    if isAuthorityEnd() {
      return true
    }
    index = start
    return false
  }

  /// Parses the rule from RFC 6874:
  ///
  ///     IP-literal = "[" ( IPv6address / IPv6addrz / IPvFuture  ) "]"
  mutating func ipLiteral() -> Bool {
    let start = index
    if take("[") {
      let currIdx = index
      if ipv6Address() && take("]") {
        return true
      }
      index = currIdx
      if ipv6addrz() && take("]") {
        return true
      }
      index = currIdx
      if ipvFuture() && take("]") {
        return true
      }
    }
    index = start
    return false
  }

  /// Parses the rule "IPv6address".
  ///
  /// Relies on the implementation of isIP.
  mutating func ipv6Address() -> Bool {
    let start = index
    while hexdig() || take(":") {}
    if Net.isIP(str[start..<index], 6) {
      return true
    }
    index = start
    return false
  }

  /// Parses the rule from RFC 6874:
  ///
  ///     IPv6addrz = IPv6address "%25" ZoneID
  mutating func ipv6addrz() -> Bool {
    let start = index
    if ipv6Address() && take("%") && take("2") && take("5") && zoneID() {
      return true
    }
    index = start
    return false
  }

  /// Parses the rule from RFC 6874:
  ///
  ///     ZoneID = 1*( unreserved / pct-encoded )
  mutating func zoneID() -> Bool {
    let start = index
    while unreserved() || pctEncoded() {}
    if index - start > 0 {
      return true
    }
    index = start
    return false
  }

  /// Parses the rule:
  ///
  ///     IPvFuture  = "v" 1*HEXDIG "." 1*( unreserved / sub-delims / ":" )
  mutating func ipvFuture() -> Bool {
    let start = index
    if take("v") && hexdig() {
      while hexdig() {}
      if take(".") {
        var counter = 0
        while unreserved() || subDelims() || take(":") {
          counter += 1
        }
        if counter >= 1 {
          return true
        }
      }
    }
    index = start
    return false
  }

  /// Parses the rule:
  ///
  ///     reg-name = *( unreserved / pct-encoded / sub-delims )
  ///
  /// Terminates on start of port (":") or end of authority.
  mutating func regName() -> Bool {
    let start = index
    while true {
      if unreserved() || pctEncoded() || subDelims() {
        continue
      }
      if isAuthorityEnd() {
        // End of authority
        return true
      }
      if str[index] == UInt8(ascii: ":") {
        return true
      }
      index = start
      return false
    }
  }

  /// Reports whether the current position is the end of the path.
  ///
  ///     The path is terminated by the first question mark ("?") or number sign ("#")
  ///     character, or by the end of the URI.
  func isPathEnd() -> Bool {
    index >= str.count || str[index] == UInt8(ascii: "?") || str[index] == UInt8(ascii: "#")
  }

  /// Parses the rule:
  ///
  ///     path-abempty = *( "/" segment )
  ///
  /// Terminated by end of path: "?", "#", or end of URI.
  mutating func pathAbempty() -> Bool {
    let start = index
    while take("/") && segment() {}
    if isPathEnd() {
      return true
    }
    index = start
    return false
  }

  /// Parses the rule:
  ///
  ///     path-absolute = "/" [ segment-nz *( "/" segment ) ]
  ///
  /// Terminated by end of path: "?", "#", or end of URI.
  mutating func pathAbsolute() -> Bool {
    let start = index
    if take("/") {
      if segmentNz() {
        while take("/") && segment() {}
      }
      if isPathEnd() {
        return true
      }
    }
    index = start
    return false
  }

  /// Parses the rule:
  ///
  ///     path-noscheme = segment-nz-nc *( "/" segment )
  ///
  /// Terminated by end of path: "?", "#", or end of URI.
  mutating func pathNoscheme() -> Bool {
    let start = index
    if segmentNzNc() {
      while take("/") && segment() {}
      if isPathEnd() {
        return true
      }
    }
    index = start
    return false
  }

  /// Parses the rule:
  ///
  ///     path-rootless = segment-nz *( "/" segment )
  ///
  /// Terminated by end of path: "?", "#", or end of URI.
  mutating func pathRootless() -> Bool {
    let start = index
    if segmentNz() {
      while take("/") && segment() {}
      if isPathEnd() {
        return true
      }
    }
    index = start
    return false
  }

  /// Parses the rule:
  ///
  ///     path-empty = 0<pchar>
  ///
  /// Terminated by end of path: "?", "#", or end of URI.
  func pathEmpty() -> Bool {
    isPathEnd()
  }

  /// Parses the rule:
  ///
  ///     segment = *pchar
  mutating func segment() -> Bool {
    while pchar() {}
    return true
  }

  /// Parses the rule:
  ///
  ///     segment-nz = 1*pchar
  mutating func segmentNz() -> Bool {
    let start = index
    if pchar() {
      return segment()
    }
    index = start
    return false
  }

  /// Parses the rule:
  ///
  ///     segment-nz-nc = 1*( unreserved / pct-encoded / sub-delims / "@" )
  ///                   ; non-zero-length segment without any colon ":"
  mutating func segmentNzNc() -> Bool {
    let start = index
    while unreserved() || pctEncoded() || subDelims() || take("@") {}
    if index - start > 0 {
      return true
    }
    index = start
    return false
  }

  /// Parses the rule:
  ///
  ///     pchar = unreserved / pct-encoded / sub-delims / ":" / "@"
  mutating func pchar() -> Bool {
    unreserved() || pctEncoded() || subDelims() || take(":") || take("@")
  }

  /// Parses the rule:
  ///
  ///     query = *( pchar / "/" / "?" )
  ///
  /// Terminated by "#" or end of URI.
  mutating func query() -> Bool {
    let start = index
    while true {
      if pchar() || take("/") || take("?") {
        continue
      }
      if index == str.count || str[index] == UInt8(ascii: "#") {
        return true
      }
      index = start
      return false
    }
  }

  /// Parses the rule:
  ///
  ///     fragment = *( pchar / "/" / "?" )
  ///
  /// Terminated by end of URI.
  mutating func fragment() -> Bool {
    let start = index
    while true {
      if pchar() || take("/") || take("?") {
        continue
      }
      if index == str.count {
        return true
      }
      index = start
      return false
    }
  }

  /// Parses the rule:
  ///
  ///     pct-encoded = "%" HEXDIG HEXDIG
  ///
  /// Sets `pctEncodedFound` to true if a valid triplet was found.
  mutating func pctEncoded() -> Bool {
    let start = index
    if take("%") && hexdig() && hexdig() {
      pctEncodedFound = true
      return true
    }
    index = start
    return false
  }

  /// Parses the rule:
  ///
  ///     unreserved = ALPHA / DIGIT / "-" / "." / "_" / "~"
  mutating func unreserved() -> Bool {
    alpha() || digit() || take("-") || take("_") || take(".") || take("~")
  }

  /// Parses the rule:
  ///
  ///     sub-delims  = "!" / "$" / "&" / "'" / "(" / ")"
  ///                 / "*" / "+" / "," / ";" / "="
  mutating func subDelims() -> Bool {
    take("!") || take("$") || take("&") || take("'") || take("(") || take(")") || take("*")
      || take("+") || take(",") || take(";") || take("=")
  }

  /// Parses the rule:
  ///
  ///     ALPHA =  %x41-5A / %x61-7A ; A-Z / a-z
  mutating func alpha() -> Bool {
    guard index < str.count else { return false }
    let c = str[index]
    guard (c >= 0x41 && c <= 0x5a) || (c >= 0x61 && c <= 0x7a) else { return false }
    index += 1
    return true
  }

  /// Parses the rule:
  ///
  ///     DIGIT = %x30-39  ; 0-9
  mutating func digit() -> Bool {
    guard index < str.count, Net.isDigit(str[index]) else { return false }
    index += 1
    return true
  }

  /// Parses the rule:
  ///
  ///     HEXDIG =  DIGIT / "A" / "B" / "C" / "D" / "E" / "F"
  mutating func hexdig() -> Bool {
    guard index < str.count, isHexDigit(str[index]) else { return false }
    index += 1
    return true
  }

  /// Reports whether the current position in the string is the character char.
  mutating func take(_ char: Unicode.Scalar) -> Bool {
    guard index < str.count, str[index] == UInt8(ascii: char) else { return false }
    index += 1
    return true
  }

  mutating func takeDoubleSlash() -> Bool {
    let first = take("/")
    return first && take("/")
  }

  /// Reports whether the current position in the string is the character char, without
  /// consuming it.
  func peek(_ char: Unicode.Scalar) -> Bool {
    index < str.count && str[index] == UInt8(ascii: char)
  }
}

/// Whether bytes are valid UTF-8, as Go's `utf8.Valid` tells.
func isValidUTF8(_ bytes: [UInt8]) -> Bool {
  var iterator = bytes.makeIterator()
  var decoder = UTF8()
  while true {
    switch decoder.decode(&iterator) {
    case .scalarValue: continue
    case .emptyInput: return true
    case .error: return false
    }
  }
}
