# bench

benchmarks of protovalidate-swift and [cel-swift](https://github.com/lustefaniak/cel-swift), beside [protovalidate-go](https://github.com/bufbuild/protovalidate-go) and [cel-go](https://github.com/google/cel-go) on the same messages and expressions as [protovalidate-erlang's](https://trev.zip/llc/protovalidate-erlang/src/branch/main/bench), so that the three compare directly

```sh
nix run .#bench                    # both sides, compared in a Markdown table
nix run .#bench -- -quick          # a few short samples of each, to check that they run
nix run .#bench -- -filter validate/
```

on the benchmark host, copy the build there (with `--no-check-sigs` when it was built locally rather than substituted) and run it on a core of its own:

```sh
bench=$(nix build --no-link --print-out-paths .#bench)
nix copy -s --no-check-sigs --to ssh-ng://bench "$bench"
ssh bench "bench-run -- $bench/bin/bench"
```

## what is measured

- `new`: a validator (`Validator(descriptorSet:)`, `protovalidate.New()`). Swift's decodes the `FileDescriptorSet` of `bench.proto` and the protos it imports, `validate.proto` among them, and makes the CEL environment; protovalidate-go takes no descriptors, reading Go's global registry as it needs types, so its time is only making its CEL environment, and the two are not like for like. protovalidate-erlang's `new` decodes the descriptors, as Swift's does
- `compile/TYPE`: compiling a message type's rules. A validator caches the types it compiles, so Swift times `compileUncached`, which compiles a type as `compile` does the first time, without the cache; the CEL environments the rules are checked in, which a validator makes once for each set of variables, are already made. protovalidate-go compiles a type's rules when a validator is made with it, or first sees it, so its time is making a validator with the type (`WithMessageDescriptors`) less making one without, clamped at zero
- `validate/CASE`: validating a message, valid or not, of a shape of rules ([`proto/bench.proto`](proto/bench.proto)): standard rules on scalars, nested messages, repeated and map fields, custom CEL rules, well-known string formats, and no rules. `validate/no_rules` is what `validate` costs a type without rules, which `hasRules` tells a caller it can skip: it checks only that the message's strings are valid UTF-8. Swift validates the encoded message, decoding what the rules read; Go is timed validating the decoded message (`Go`), decoding and validating it (`Go, decoding`, which the ratio compares with), and validating it with the standard rules evaluated as CEL rather than natively (`Go, CEL rules`, `WithDisableNativeRules`). Both check the common standard rules natively, and the rest as CEL
- `cel_compile/NAME`, `cel_eval/NAME`: parsing, checking and planning, then evaluating, the expressions of [`cel.tsv`](cel.tsv). cel-swift plans them with `optimize`, as protovalidate-swift plans rules' expressions, which compiles a constant pattern once; cel-go plans them without its optimizations

each side runs on one thread (the Go side with `GOMAXPROCS=1`). a benchmark is calibrated to 20 ms samples, of which it takes 25, and its median time per operation is shown. the comparison fails, marking the result with `!`, when the sides disagree on what they check (whether a message is valid and how many violations it has, or what an expression gives), each of Go's three ways of validating checked against Swift's, or when Swift has no result for a benchmark Go ran. the messages are what Go makes of [`go/cases.go`](go/cases.go), which both sides read from their encodings

## the sides

`bench-swift` and `bench-go` run one side each, writing a line per benchmark: its name, the implementation, the median and fastest times in nanoseconds, and what it checks

```sh
bench-swift -filter 'validate/scalars'
```

to see where Swift's time goes, run `bench-swift` with a filter under `perf record -g` on the benchmark host

## files

- [`proto/bench.proto`](proto/bench.proto): the messages and their rules
- [`go/cases.go`](go/cases.go): the messages validated, valid or not
- [`cel.tsv`](cel.tsv): the CEL expressions, and the variables they're evaluated with
- [`swift/main.swift`](swift/main.swift): the Swift side, the package's `protovalidate-bench-swift` target
- [`go`](go): the Go side, which writes the messages and compares the results
- [`default.nix`](default.nix): the `bench` package. its Go module's dependencies are `go/gomod2nix.toml`'s: after changing `go/go.mod`, update `go/go.sum` and `go/gomod2nix.toml` with `nix run .#update-go-deps`, as Renovate does

`proto/bench.proto`, `cel.tsv` and `go/cases.go` are protovalidate-erlang's: change them there too, so that the results still compare
