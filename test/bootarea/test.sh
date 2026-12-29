#!/bin/sh
# Host test of a device with a FAT area behind a base layer (inner.sh;
# docs/boot-partition.md, "A FAT area behind a base layer"): a file as the disk, with an
# MBR, behind a real loop device; `glassine-bootimg bootarea`, the kernel verbs and the
# loader's marks on the area, judged by test/bootpart/loader_model.py. Privileged (loop
# devices, mounts).
#   test.sh            exit 0 = all checks pass
set -eu
D=$(cd "$(dirname "$0")" && pwd)
P=$(cd "$D/../.." && pwd)
docker run --rm --privileged -v "$P":/p:ro alpine:3.22 sh -c 'apk add -q python3 dosfstools sfdisk >/dev/null 2>&1; sh /p/test/bootarea/inner.sh'
