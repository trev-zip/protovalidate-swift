// swift-tools-version: 6.1
// protovalidate for Swift: checks protobuf messages, in their encoded form, against the
// buf.validate rules of their descriptors, on cel-swift. ProtoWire is the protobuf wire format the
// library and the conformance executor read and write, so that no protobuf library is needed.

import PackageDescription

let swiftSettings: [SwiftSetting] = [
  .enableUpcomingFeature("ExistentialAny"),
  .enableUpcomingFeature("InternalImportsByDefault"),
  .enableUpcomingFeature("MemberImportVisibility"),
]

let package = Package(
  name: "protovalidate-swift",
  // Synchronization's Mutex, which guards a validator's cache of compiled types, is available from
  // these releases; cel-swift needs macOS 13, iOS 16 and what matches them.
  platforms: [.macOS(.v15), .iOS(.v18), .tvOS(.v18), .watchOS(.v11), .visionOS(.v2)],
  products: [
    .library(name: "ProtoValidate", targets: ["ProtoValidate"])
  ],
  dependencies: [
    // Exact: cel-swift is pre-1.0. A fork of it, until a cel-swift release requires swift-protobuf
    // from 1.37.0 (lustefaniak/cel-swift#10): 0.1.1 requires .upToNextMinor(from: "1.37.0"), which
    // SwiftPM resolves even though only CEL and CELExtensions, which do not use swift-protobuf, are
    // linked, so packages that need a later swift-protobuf, such as TrevRPC, could not depend on
    // this library. 0.1.2-fork.2 is cel-swift's main, 0.1.1 and tooling changes, with that change
    // and with tvOS, watchOS and visionOS declared, as it doesn't build for tvOS otherwise.
    .package(url: "https://trev.zip/forks/cel-swift", exact: "0.1.2-fork.2")
  ],
  targets: [
    .target(
      name: "ProtoWire",
      swiftSettings: swiftSettings
    ),
    .target(
      name: "ProtoValidate",
      dependencies: [
        "ProtoWire",
        .product(name: "CEL", package: "cel-swift"),
        .product(name: "CELExtensions", package: "cel-swift"),
      ],
      swiftSettings: swiftSettings
    ),
    // The executor protovalidate's conformance harness (protovalidate-conformance) runs.
    .executableTarget(
      name: "protovalidate-conformance-swift",
      dependencies: ["ProtoValidate", "ProtoWire"],
      swiftSettings: swiftSettings
    ),
    // The Swift side of the benchmarks (bench/README.md), which `nix run .#bench` compares with
    // protovalidate-go and cel-go.
    .executableTarget(
      name: "protovalidate-bench-swift",
      dependencies: [
        "ProtoValidate",
        .product(name: "CEL", package: "cel-swift"),
      ],
      path: "bench/swift",
      swiftSettings: swiftSettings
    ),
    .testTarget(
      name: "ProtoValidateTests",
      dependencies: [
        "ProtoValidate",
        "ProtoWire",
        .product(name: "CEL", package: "cel-swift"),
      ],
      exclude: ["Fixtures"],
      swiftSettings: swiftSettings
    ),
  ]
)
