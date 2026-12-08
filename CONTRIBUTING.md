# contributing

## requirements

- [nix](https://nixos.org/)

## getting started

```sh
nix develop
```

with [direnv](https://direnv.net/):

```sh
direnv allow
```

### format

```sh
nix fmt
```

### test

```sh
SWT_SWIFT_ERROR_BACKTRACING_ENABLED=0 swift test
```

swift-testing captures a backtrace for every thrown error, which crashes the test runner with the nixpkgs toolchain on Linux, hence the variable.

### conformance

protovalidate's conformance suite, against the executor built from this checkout:

```sh
swift build -c release --product protovalidate-conformance-swift
nix run .#protovalidate-conformance -- --strict_message --strict_error .build/release/protovalidate-conformance-swift
```

### fixtures

the tests read `Tests/ProtoValidateTests/Fixtures/fixtures.binpb`, the descriptors of the protos beside it. after changing them:

```sh
Tests/ProtoValidateTests/Fixtures/generate.sh
```

### check

```sh
nix flake check
```

### release

with [bumper](https://trev.zip/llc/bumper):

```sh
bumper
```

releases are automatically created for [significant](https://www.conventionalcommits.org/en/v1.0.0/#summary) changes
