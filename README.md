# protovalidate-swift

[![check](https://trev.zip/llc/protovalidate-swift/actions/workflows/check.yaml/badge.svg?branch=main&logo=forgejo&logoColor=%23bac2de&label=check&labelColor=%23313244)](https://trev.zip/llc/protovalidate-swift/actions?workflow=check.yaml)
[![vulnerable](https://trev.zip/llc/protovalidate-swift/actions/workflows/vulnerable.yaml/badge.svg?branch=main&logo=forgejo&logoColor=%23bac2de&label=vulnerable&labelColor=%23313244)](https://trev.zip/llc/protovalidate-swift/actions?workflow=vulnerable.yaml)
[![nixpkgs](https://shields.trev.zip/endpoint?url=https%3A%2F%2Fnix-shield.trev.zip%2Fbadge%3Furl%3Dhttps%253A%252F%252Ftrev.zip%252Fllc%252Fprotovalidate-swift%252Fraw%252Fbranch%252Fmain%252Fflake.lock%26input%3Dnixpkgs&logoColor=%23bac2de&labelColor=%23313244&color=%235277C3)](https://nixos.org/)
[![swift](https://shields.trev.zip/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2Ftrev-zip%2Fprotovalidate-swift%2Fbadge%3Ftype%3Dswift-versions&logo=swift&logoColor=%23bac2de&label=swift&labelColor=%23313244)](https://swiftpackageindex.com/trev-zip/protovalidate-swift)
[![platforms](https://shields.trev.zip/endpoint?url=https%3A%2F%2Fswiftpackageindex.com%2Fapi%2Fpackages%2Ftrev-zip%2Fprotovalidate-swift%2Fbadge%3Ftype%3Dplatforms&logo=swift&logoColor=%23bac2de&label=platforms&labelColor=%23313244)](https://swiftpackageindex.com/trev-zip/protovalidate-swift)

[protovalidate](https://protovalidate.com) for Swift: checks protobuf messages against the `buf.validate` rules of their descriptors, and reports the rules they break, on [cel-swift](https://github.com/lustefaniak/cel-swift). It passes protovalidate's conformance suite, with exact violation messages and compilation errors told from runtime ones.

> [!NOTE]
> pre-1.0: the API may change between minor versions

```swift
.package(url: "https://trev.zip/llc/protovalidate-swift", from: "0.1.2")
```

```swift
import ProtoValidate

let validator = try Validator(descriptorSet: descriptorSet)  // FileDescriptorSet bytes
let users = try validator.compile("example.v1.User")         // compiled once, cached
do {
  try users.validate(encoded)
} catch let error as ValidationError {
  for violation in error.violations {
    print(violation.ruleID, violation.message)  // string.min_len, must be at least 1 characters
  }
}
```

Messages are checked in their encoded form, described by a `FileDescriptorSet` that includes `buf/validate/validate.proto` (`protoc --include_imports --descriptor_set_out`, or `buf build -o`), so any protobuf library's messages can be checked, and the library itself needs none.

`validate` throws one of three errors:

- `ValidationError`: the message breaks rules. Its violations carry what `buf.validate.Violation` carries: the field path, the rule path, the rule ID, the message, and whether the rule is on a map key. `Violation.encode(_:)` encodes them as a `buf.validate.Violations` message, for an error's details
- `CompilationError`: the rules cannot be compiled, such as a CEL expression that does not parse, or rules for another type of field. `compile` also throws it for a type the descriptor set does not have; other rules that cannot be compiled fail the messages that reach them
- `RuntimeError`: the rules cannot be evaluated, the message cannot be decoded, or a string it holds that must be valid UTF-8 is not

`CompiledType.hasRules` says whether a type has any rules, its own or those of the types it contains; without any, `validate` checks only that the message's strings are valid UTF-8 where they must be, and passes a message of a type that can hold no such string without reading it.

## design

- **runtime rules**: the rules are read from message descriptors at runtime, as protovalidate-go, -java and -python do, rather than generated. A message type's rules are compiled once, the first time it is seen, and reused for every message of that type. The standard rules are the CEL expressions in `validate.proto`'s predefined-rule options, read from the descriptors
- **native rules**: the common standard rules are checked natively, as protovalidate-go checks them: comparisons, `const`, `in` and `not_in` of numbers, bools, enums, strings and bytes, lengths and sizes, prefixes and substrings, the well-known string formats, and repeated and map sizes and uniqueness. A rule is checked natively only if its expression in the descriptors is the one the native check was written from, and gives the violations, messages included, that the expression gives. The rest stay CEL, with `rules` and `rule` folded into their expressions as constants when they are compiled, so that a `pattern` is compiled once and an invalid one fails compilation, and with the expressions that then always pass left out
- **encoded messages**: a message's fields are indexed in one pass over its bytes, and decoded only when a rule reads them. Strings that must be valid UTF-8, as proto3 strings and editions strings with `utf8_validation = VERIFY` must, are checked in one more pass before the rules run, whether or not a rule reads them: it goes into the messages, groups, map entries and known extensions that can hold such a string, without building values, and fails with a `RuntimeError` naming one that is not, as protobuf-go, protobuf-java and the C++ runtime refuse to parse it. Other malformed wire data fails only where it is read. A proto2 string is read with each invalid sequence replaced by U+FFFD, as protobuf reads it. `ProtoWire` is the wire format, read and written, and `DescriptorPool` decodes the `FileDescriptorSet` by hand, resolving proto2, proto3 and editions features, so the library does not depend on swift-protobuf
- **CEL**: expressions are type-checked and run by cel-swift's `CEL` and `CELExtensions`, with messages exposed through its public `TypeProvider` and `ObjectValue` protocols, and programs compiled with `optimize`, which compiles a constant pattern once: a custom rule's literal pattern, or a standard rule's once `rules` is folded in. `matches()` runs on cel-swift's port of Go's `regexp`: RE2 syntax, in time linear in the subject
- **concurrency**: a `Validator` and its `CompiledType`s are `Sendable`, and one validator checks messages from any number of tasks at once
- **portability**: no Foundation; the wall clock that `now` reads is `clock_gettime`. The platforms are macOS 15, iOS 18, tvOS 18, watchOS 11 and visionOS 2, for `Synchronization`'s `Mutex`, and Linux. CI tests it, conformance suite included, on x86_64 Linux with nixpkgs' Swift and on arm64 macOS with Apple's, and runs the tests in the iOS simulator; it builds the library for tvOS, watchOS and visionOS, but does not run it there
- **conformance**: tested against [protovalidate](https://github.com/bufbuild/protovalidate)'s conformance suite by `nix flake check`, which runs `protovalidate-conformance --strict_message --strict_error` against `protovalidate-conformance-swift`. This is the Swift twin of [protovalidate-erlang](https://trev.zip/llc/protovalidate-erlang), whose design it follows

## benchmarks

`nix run .#bench` times compiling and validating messages, and compiling and evaluating CEL expressions, beside protovalidate-go and cel-go, on the same messages and expressions as protovalidate-erlang's benchmarks: see [bench/README.md](bench/README.md)

## TrevRPC

[TrevRPC](https://trev.zip/llc/TrevRPC)'s Swift client is to use protovalidate-swift for request validation. cel-swift's releases so far require swift-protobuf `.upToNextMinor(from: "1.37.0")`, which SwiftPM resolves even when only the dependency-free `CEL` product is used, so it cannot share a package graph with TrevRPC's swift-protobuf 1.42. Until a cel-swift release requires it `from: "1.37.0"`, as [lustefaniak/cel-swift#10](https://github.com/lustefaniak/cel-swift/pull/10) does, protovalidate-swift depends on [a fork](https://trev.zip/forks/cel-swift) with that change, at the tag `Package.swift` names, which also declares the tvOS release that cel-swift needs to build there, and moves back to cel-swift once a release has both.

## License

MIT. The address and URI checks and the CEL functions are ported from protovalidate-go's, under its Apache-2.0 license, and keep its copyright headers.

## contributing

see [CONTRIBUTING.md](CONTRIBUTING.md) for requirements and getting started
