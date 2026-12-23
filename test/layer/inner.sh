#!/bin/sh
set -u
W=/w; mkdir -p $W/b && mount -t tmpfs -o size=1g tmpfs $W/b
cc -Wall -Wextra -Werror -O1 -g -o $W/layer /p/src/glassine-layer.c || { echo "FAIL does not build"; exit 1; }
truncate -s 300M $W/b/ud.img; mke2fs -q -F -t ext4 $W/b/ud.img
L=$(losetup -f); [ -b "$L" ] || mknod "$L" b 7 "${L#/dev/loop}"; losetup "$L" $W/b/ud.img
mkdir $W/ud && mount -t ext4 "$L" $W/ud || { echo "FAIL cannot mount"; exit 1; }
python3 -I /p/test/layer/layers.py $W/layer $W/ud; rc=$?
umount $W/ud; losetup -d "$L"; umount $W/b
exit $rc
