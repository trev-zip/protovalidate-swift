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
  // these releases; cel-swift needs macOS 13 and iOS 16.
  platforms: [.macOS(.v15), .iOS(.v18), .tvOS(.v18), .watchOS(.v11), .visionOS(.v2)],
  products: [
    .library(name: "ProtoValidate", targets: ["ProtoValidate"])
  ],
  dependencies: [
    // Exact: cel-swift is pre-1.0, and its swift-protobuf pin (.upToNextMinor(from: "1.37.0"))
    // is resolved even though only CEL and CELExtensions, which do not use it, are linked.
    .package(url: "https://github.com/lustefaniak/cel-swift", exact: "0.1.1")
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
