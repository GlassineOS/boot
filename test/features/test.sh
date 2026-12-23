#!/bin/sh
# Host test of lib/glassine-kernel-features and conf/kernel-features in an Alpine
# container (busybox sh and awk as on the device and in the build).
#   test.sh            exit 0 = all checks pass
set -eu
P=$(cd "$(dirname "$0")/../.." && pwd)
docker run --rm -v "$P":/p:ro alpine:3.22 sh /p/test/features/inner.sh
