#!/usr/bin/env bash
# Regenerates fixtures.binpb, the FileDescriptorSet of the fixture protos, which the fixtures check
# compares against. PROTOVALIDATE is protovalidate's source, for buf/validate/validate.proto (the
# dev shell sets it). Run from anywhere; pass the output path to write elsewhere.
set -euo pipefail
cd "$(dirname "$0")"
protoc --include_imports --descriptor_set_out="${1:-fixtures.binpb}" -I . \
  -I "$PROTOVALIDATE/proto/protovalidate" example.proto legacy.proto editions.proto native.proto variables.proto
