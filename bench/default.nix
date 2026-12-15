# The benchmarks of protovalidate-swift and cel-swift, beside protovalidate-go and cel-go on the
# same messages and expressions (see README.md): `bench' runs both and compares them.
{
  lib,
  protobuf,
  protoc-gen-go,
  runCommand,
  symlinkJoin,
  trev,
  writeShellApplication,
  protovalidate-swift,
  # protovalidate's source, for buf/validate/validate.proto
  protovalidateSrc,
}:
let
  validateProtos = "${protovalidateSrc}/proto/protovalidate";

  # The messages' Go code, which buf/validate's is protovalidate-go's dependency's, written to
  # go/gen of the benchmarks' directory, the argument. go/gen isn't in the repository, so the
  # update-go-deps app writes it too, as go mod tidy and gomod2nix read the packages' imports.
  generate = writeShellApplication {
    name = "protovalidate-bench-go-generate";
    runtimeInputs = [
      protobuf
      protoc-gen-go
    ];
    text = ''
      protoc -I "$1/proto" -I ${validateProtos} --go_out="$1/go" \
        --go_opt=module=trev.zip/llc/protovalidate-swift/bench \
        --go_opt='Mbench.proto=trev.zip/llc/protovalidate-swift/bench/gen/bench/v1;benchv1' \
        --go_opt=Mbuf/validate/validate.proto=buf.build/gen/go/bufbuild/protovalidate/protocolbuffers/go/buf/validate \
        "$1/proto/bench.proto"
    '';
  };

  # protovalidate-go and cel-go's side, which also writes the messages. Its dependencies are
  # go/gomod2nix.toml's, which the update-go-deps app writes.
  go = trev.libs.mkGoModule {
    pname = "protovalidate-bench-go";
    version = "0";

    src = lib.fileset.toSource {
      root = ./.;
      fileset = lib.fileset.unions [
        ./go
        ./proto
      ];
    };
    modRoot = "go";
    modules = ./go/gomod2nix.toml;

    postPatch = ''
      ${lib.getExe generate} .
    '';

    meta.mainProgram = "bench-go";
  };

  # What both sides read: the messages' encodings and the FileDescriptorSet Swift reads them with,
  # and the CEL expressions.
  data = runCommand "protovalidate-bench-data" { nativeBuildInputs = [ protobuf ]; } ''
    ${lib.getExe go} cases $out
    cp ${./cel.tsv} $out/cel.tsv
    protoc --include_imports --descriptor_set_out=$out/descriptors.binpb \
      -I ${./proto} -I ${validateProtos} bench.proto
  '';

  # protovalidate-swift and cel-swift's side: the package's protovalidate-bench-swift, built
  # without the -enable-testing its tests need, which would keep the optimizer from treating the
  # library's internals as internal.
  swift = protovalidate-swift.overrideAttrs {
    pname = "protovalidate-bench-swift";
    swiftpmFlags = [
      "--product"
      "protovalidate-bench-swift"
    ];
    doCheck = false;
    installPhase = ''
      runHook preInstall
      install -D -m 755 "$(swiftpmBinPath)/protovalidate-bench-swift" \
        "$out/bin/protovalidate-bench-swift"
      runHook postInstall
    '';
    meta.mainProgram = "protovalidate-bench-swift";
  };

  # The sides on the benchmarks' data, the Go side on one thread, with the options of
  # swift/main.swift and go/main.go's run.
  benchSwift = writeShellApplication {
    name = "bench-swift";
    text = ''
      exec ${lib.getExe swift} "$@" ${data}
    '';
  };
  benchGo = writeShellApplication {
    name = "bench-go";
    text = ''
      GOMAXPROCS=1 exec ${lib.getExe go} run "$@" ${data}
    '';
  };

  # Both sides, compared.
  bench = writeShellApplication {
    name = "bench";
    runtimeInputs = [
      benchSwift
      benchGo
    ];
    text = ''
      usage() {
        echo "usage: bench [-quick] [-filter RE]" >&2
        exit 2
      }
      args=()
      while [ $# -gt 0 ]; do
        case "$1" in
          -quick) args+=("$1"); shift ;;
          -filter) [ $# -ge 2 ] || usage; args+=("$1" "$2"); shift 2 ;;
          *) usage ;;
        esac
      done

      results=$(mktemp -d)
      trap 'rm -rf "$results"' EXIT
      bench-swift "''${args[@]}" > "$results/swift.tsv"
      bench-go "''${args[@]}" > "$results/go.tsv"
      ${lib.getExe go} compare "$results/swift.tsv" "$results/go.tsv"
    '';
  };
in
symlinkJoin {
  name = "protovalidate-bench";
  paths = [
    bench
    benchSwift
    benchGo
  ];
  passthru = {
    inherit
      data
      generate
      go
      swift
      ;
  };
  meta.mainProgram = "bench";
}
