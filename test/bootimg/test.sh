#!/bin/sh
# Host test of glassine-bootimg's state machine (inner.sh: the plain layout's
# install / reboot-test / promote / fail / deferred / retry / rollback;
# kernel.sh: the deployments layout; slots.sh: numbered partitions and a 32-bit
# zImage, specs/016) in an Alpine container (busybox sh as on
# the device): both slots are files, /proc/cmdline a file, the kernel a gzip
# with a "Linux version" string, health forced by GLASSINE_BI_HEALTH.
#   test.sh            exit 0 = all checks pass
set -eu
D=$(cd "$(dirname "$0")" && pwd)
P=$(cd "$D/../.." && pwd)
docker run --rm -v "$P":/p:ro alpine:3.22 sh -c 'apk add -q python3 xz lzop >/dev/null 2>&1; sh /p/test/bootimg/inner.sh; a=$?; echo "--- the deployments layout (kernel.sh)"; sh /p/test/bootimg/kernel.sh; b=$?
    echo "--- numbered partitions, a zImage (slots.sh)"
    # the device reads an lzo kernel with busybox lzop: the package'"'"'s tool only compresses
    sh /p/test/bootimg/slots.sh; c=$?; [ $a$b$c = 000 ]'
