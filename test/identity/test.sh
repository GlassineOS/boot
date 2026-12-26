#!/bin/sh
# Host test of partitions without names (inner.sh): finding them by identity
# (PARTUUID=, MBR and GPT) in lib/glassine-bootpart.sh, lib/glassine-device.sh
# and glassine-deploy's settings, and the lower bound of what may be written
# (board.conf WRITE_MIN_SECTOR), in an Alpine container (busybox sh as on the
# device): sysfs and /dev are stand-ins, the disks are files.
#   test.sh            exit 0 = all checks pass
set -eu
D=$(cd "$(dirname "$0")" && pwd)
P=$(cd "$D/../.." && pwd)
docker run --rm -v "$P":/p:ro alpine:3.22 sh -c 'apk add -q sfdisk sgdisk >/dev/null 2>&1; sh /p/test/identity/inner.sh'
