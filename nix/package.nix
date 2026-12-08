# The Swift package: the ProtoValidate library, its tests, and the conformance executor, which is
# what the package installs. It builds the benchmarks' Swift side too, which ../bench/default.nix
# builds on its own and installs.
{
  lib,
  stdenv,
  fetchSwiftPMDeps,
  swift,
  swiftpm,
}:
stdenv.mkDerivation (finalAttrs: {
  pname = "protovalidate-swift";
  version = "0.1.0";

  src = lib.fileset.toSource {
    root = ../.;
    fileset = lib.fileset.unions [
      ../Package.swift
      ../Package.resolved
      ../Sources
      ../Tests
      ../bench/swift
    ];
  };

  nativeBuildInputs = [
    swift
    swiftpm
  ];

  swiftpmDeps = fetchSwiftPMDeps {
    inherit (finalAttrs) pname version src;
    hash = "sha256-jxYOJ8NVtahO5/6+tjSVzRMbNB/sopU3Pc5Y3rAd8hw=";
  };

  # So that swiftpmFlags reaches the SwiftPM hook as an array.
  __structuredAttrs = true;

  # The tests reach the library's internals, so the release build they share allows it.
  swiftpmFlags = [
    "-Xswiftc"
    "-enable-testing"
  ];

  doCheck = true;
  # swift-testing captures a backtrace for every thrown error, which crashes the test runner with
  # this toolchain on Linux.
  env.SWT_SWIFT_ERROR_BACKTRACING_ENABLED = "0";

  installPhase = ''
    runHook preInstall
    install -D -m 755 "$(swiftpmBinPath)/protovalidate-conformance-swift" \
      "$out/bin/protovalidate-conformance-swift"
    runHook postInstall
  '';

  meta = {
    mainProgram = "protovalidate-conformance-swift";
    description = "protovalidate for Swift: protobuf message validation with CEL rules";
    homepage = "https://trev.zip/llc/protovalidate-swift";
    license = lib.licenses.mit;
  };
})
