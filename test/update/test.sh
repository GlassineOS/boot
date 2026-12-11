#!/bin/sh
# Host test of glassine-deploy update (specs/014-base-updates) and the periodic job: real btrfs
# send streams between a publisher pool and a device pool (loop devices), a local HTTP server with
# range support, a test minisign key made on the spot. Needs a privileged container and network
# (apk packages).
#   test.sh            exit 0 = all checks pass
set -eu
D=$(cd "$(dirname "$0")" && pwd)
P=$(cd "$D/../.." && pwd)
docker run --rm --privileged -v "$P":/p:ro alpine:3.22 sh -c 'apk add -q btrfs-progs e2fsprogs util-linux minisign jq curl python3 >/dev/null 2>&1; sh /p/test/update/inner.sh'
