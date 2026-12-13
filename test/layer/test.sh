#!/bin/sh
# Host test of glassine-layer: random changes made through a real overlay, step by
# step with a merge after each, must show the same tree as the same changes in one
# upper; what share links; what usage counts. Needs a privileged container.
#   test.sh            exit 0 = all checks pass
set -eu
D=$(cd "$(dirname "$0")" && pwd)
P=$(cd "$D/../.." && pwd)
docker run --rm --privileged -v "$P":/p:ro alpine:3.22 sh -c 'apk add -q build-base e2fsprogs util-linux attr libcap-utils python3 coreutils >/dev/null 2>&1; sh /p/test/layer/inner.sh'
