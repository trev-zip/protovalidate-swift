{
  description = "protovalidate for Swift";

  nixConfig = {
    extra-substituters = [
      "https://nix.trev.zip"
    ];
    extra-trusted-public-keys = [
      "trev:I39N/EsnHkvfmsbx8RUW+ia5dOzojTQNCTzKYij1chU="
    ];
  };

  inputs = {
    systems.url = "github:spotdemo4/systems";
    nixpkgs.url = "github:nixos/nixpkgs/nixpkgs-unstable";
    trevpkgs = {
      url = "github:spotdemo4/trevpkgs";
      inputs.systems.follows = "systems";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    # for the Go modules' dependencies: bench/go's and protovalidate's conformance harness's
    gomod2nix = {
      url = "github:nix-community/gomod2nix";
      inputs.nixpkgs.follows = "nixpkgs";
      inputs.flake-utils.inputs.systems.follows = "systems";
    };
    # protovalidate's conformance tests, which the conformance check runs
    protovalidate = {
      url = "github:bufbuild/protovalidate";
      flake = false;
    };
  };

  outputs =
    {
      self,
      trevpkgs,
      gomod2nix,
      protovalidate,
      ...
    }:
    trevpkgs.libs.mkFlake (
      system: pkgs: {

        # nix develop [#...]
        devShells = {
          default = pkgs.mkShell {
            shellHook = pkgs.trev.shellhook.ref;
            # Tests/ProtoValidateTests/Fixtures/generate.sh reads buf/validate/validate.proto from here
            env.PROTOVALIDATE = "${protovalidate}";
            packages = with pkgs; [
              # swift
              swift
              swiftpm
              swift-format

              # protobuf, for the test fixtures and the benchmarks
              protobuf
              buf

              # benchmarks
              go

              vscode-json-languageserver # json
              yaml-language-server # yaml
              tombi # toml
              oxfmt # format

              # nix
              nixd
              nixfmt

              # util
              treefmt
              trev.bumper
            ];
          };

          bump = pkgs.mkShell {
            packages = with pkgs; [
              trev.bumper
            ];
          };

          release = pkgs.mkShell {
            packages = with pkgs; [
              trev.flake-release
            ];
          };

          update = pkgs.mkShell {
            packages = with pkgs; [
              trev.renovate
            ];
          };

          vulnerable = pkgs.mkShell {
            packages = with pkgs; [
              flake-checker # nix
              zizmor # actions
            ];
          };
        };

        # nix run [#...]
        apps = pkgs.trev.libs.mkApps {
          # The Go modules' dependencies, after Renovate updates bench/go/go.mod or the protovalidate
          # input: bench/go's go.sum and gomod2nix.toml, and the conformance harness's
          # gomod2nix.toml, from the tools module of the protovalidate input in flake.lock.
          update-go-deps = {
            packages = with pkgs; [
              trev.go
              gomod2nix.packages.${system}.default
            ];
            script = ''
              export GOTOOLCHAIN=local
              tools=$(mktemp -d)
              # the messages' Go code, which isn't in the repository, but which go mod tidy and
              # gomod2nix read the imports of
              trap 'rm -rf bench/go/gen "$tools"' EXIT
              ${pkgs.lib.getExe self.packages.${system}.bench.generate} bench
              (
                cd bench/go
                go mod tidy
                gomod2nix generate --with-deps
              )

              # gomod2nix writes beside go.mod unless told otherwise, so the read-only module is copied
              cp -R ${protovalidate}/tools/. "$tools"
              chmod -R u+w "$tools"
              GOWORK=off gomod2nix generate --with-deps --dir "$tools" --outdir nix/conformance
            '';
          };
        };

        # nix build [#...]
        packages = {
          protovalidate-swift = pkgs.callPackage ./nix/package.nix { };
          protovalidate-conformance = pkgs.callPackage ./nix/conformance {
            protovalidateSrc = protovalidate;
          };
          # nix run .#bench: the benchmarks, beside protovalidate-go and cel-go's
          bench = pkgs.callPackage ./bench {
            inherit (self.packages.${system}) protovalidate-swift;
            protovalidateSrc = protovalidate;
          };
        };

        # nix fmt
        formatter = pkgs.treefmt.withConfig {
          configFile = ./treefmt.toml;
          runtimeInputs = with pkgs; [
            buf
            go
            nixfmt
            oxfmt
            swift-format
          ];
        };

        # nix flake check
        checks = pkgs.trev.libs.mkChecks {
          # The package builds and runs the tests.
          swift = self.packages.${system}.protovalidate-swift;

          bench = pkgs.trev.libs.callChecks ./bench { inherit self; };

          swift-format = {
            root = ./.;
            filter = file: file.hasExt "swift";
            packages = with pkgs; [
              swift-format
            ];
            script = ''
              swift-format lint --strict --parallel --recursive .
            '';
          };

          # protovalidate's conformance tests, with exact violation messages and compilation
          # errors told from runtime ones.
          conformance = {
            packages = [
              self.packages.${system}.protovalidate-conformance
              self.packages.${system}.protovalidate-swift
            ];
            script = ''
              protovalidate-conformance --strict_message --strict_error --timeout 600s \
                "$(command -v protovalidate-conformance-swift)"
            '';
          };

          # The tests' descriptors are what Tests/ProtoValidateTests/Fixtures/generate.sh makes of
          # their protos.
          fixtures = {
            root = ./Tests/ProtoValidateTests/Fixtures;
            packages = with pkgs; [
              protobuf
            ];
            script = ''
              PROTOVALIDATE=${protovalidate} bash generate.sh "$TMPDIR/fixtures.binpb"
              cmp fixtures.binpb "$TMPDIR/fixtures.binpb"
            '';
          };

          nix = {
            root = ./.;
            filter = file: file.hasExt "nix";
            packages = with pkgs; [
              nixfmt
            ];
            script = ''
              nixfmt --check "$file"
            '';
          };

          actions-fj = {
            root = ./.forgejo/workflows;
            filter = file: file.hasExt "yaml";
            packages = with pkgs; [
              forgejo-runner
              zizmor
            ];
            script = ''
              forgejo-runner validate --workflow --path "$file"
              zizmor --offline "$file"
            '';
          };

          renovate-fj = {
            root = ./.forgejo;
            files = ./.forgejo/renovate.jsonc;
            packages = with pkgs; [
              trev.renovate
            ];
            script = ''
              renovate-config-validator renovate.jsonc
            '';
          };

          config = {
            root = ./.;
            # gomod2nix writes the Go modules' dependencies.
            filter =
              file:
              file.hasExt "json"
              || file.hasExt "jsonc"
              || file.hasExt "yaml"
              || (file.hasExt "toml" && file.name != "gomod2nix.toml")
              || file.hasExt "md";
            packages = with pkgs; [
              oxfmt
            ];
            script = ''
              oxfmt --check
            '';
          };
        };
      }
    );
}
