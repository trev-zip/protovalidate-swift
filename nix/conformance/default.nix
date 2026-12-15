# protovalidate's conformance test harness, which runs the conformance executor
# (Sources/protovalidate-conformance-swift) against every test case.
{
  trev,
  protovalidateSrc,
}:
trev.libs.mkGoModule {
  pname = "protovalidate-conformance";
  version = "0-unstable";

  src = protovalidateSrc;
  modRoot = "tools";
  subPackages = [ "protovalidate-conformance" ];
  # The tools module's dependencies, which change when the protovalidate input's tools/go.mod
  # does: after updating the input, run `nix run .#update-go-deps`, as Renovate does.
  modules = ./gomod2nix.toml;
  # The repository is a Go workspace of the one module.
  env.GOWORK = "off";

  # The harness's own tests need its executor.
  doCheck = false;

  meta.mainProgram = "protovalidate-conformance";
}
