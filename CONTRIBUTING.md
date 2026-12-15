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

### apple platforms

the check workflow's `apple` job tests the package with Apple's toolchain on macOS and in the iOS simulator. to do the same on a Mac, outside the development shell so that `swift` is Apple's (the simulator needs Xcode, not just the Command Line Tools):

```sh
swift test
xcodebuild test -scheme protovalidate-swift-Package -destination 'platform=iOS Simulator,name=iPhone 17'
```

name any installed iPhone simulator (`xcrun simctl list devices available`). the conformance suite runs on macOS as below, with the harness from Nix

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

### benchmarks

[`bench`](bench/README.md) times protovalidate-swift and cel-swift beside protovalidate-go and cel-go. run them on the benchmark host, not on a shared machine:

```sh
nix run .#bench -- -quick   # a few short samples of each, to check that they run
```

`nix flake check` runs that quick run as `bench-run`, which fails if Swift and Go disagree on a result, and checks the Go and the protos' formatting as `bench-lint`. after changing `bench/go/go.mod` or updating the `protovalidate` input, whose conformance harness is a go module too, update `bench/go/go.sum` and the modules' `gomod2nix.toml` with `nix run .#update-go-deps`, as Renovate does. `bench/proto/bench.proto`, `bench/cel.tsv` and `bench/go/cases.go` are protovalidate-erlang's too: change them in both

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
