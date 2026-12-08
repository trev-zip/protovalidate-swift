# protovalidate's conformance test harness, which runs the conformance executor
# (Sources/protovalidate-conformance-swift) against every test case.
{
  buildGoModule,
  protovalidateSrc,
}:
buildGoModule {
  pname = "protovalidate-conformance";
  version = "0-unstable";

  src = protovalidateSrc;
  modRoot = "tools";
  subPackages = [ "protovalidate-conformance" ];
  vendorHash = "sha256-ozG2G4iRGT/kleNZLi0e84H8T7LPq/at+fxatUJr268=";
  # The repository is a Go workspace of the one module.
  env.GOWORK = "off";

  # The harness's own tests need its executor.
  doCheck = false;

  meta.mainProgram = "protovalidate-conformance";
}
