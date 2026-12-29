#!/bin/sh
# The disk of test/qemu/armv7.sh and armv7-loader.sh (which sets QTEST_STARTS, its
# start disks, and QTEST_DISK_HOOK, sourced before the file systems are made), without loop devices: btrfs from a directory
# (mkfs.btrfs --rootdir with subvolumes), ext4 the same way (mke2fs -d), both
# copied into an MBR image.
set -eu
apk add -q btrfs-progs e2fsprogs sfdisk tar coreutils python3 >/dev/null
F=/out/files; SIG=5a0c3e7d; OLD=$(cat $F/old); NEW=$(cat $F/new)
W=/w; S=$W/sys U=$W/ud; mkdir -p $S/bases/b1 $S/modules $S/state $S/boot/dtb $S/boot/initramfs
tar -C $S/bases/b1 --numeric-owner -xf $F/base.tar
for r in $OLD $NEW; do cp -a $F/modules/$r $S/modules/$r; done
echo dtb > $S/boot/dtb/reader@aaaa.dtb
for c in ${QTEST_STARTS:-c1 c2 c3}; do
    cp $F/$c.cpio.gz $S/boot/initramfs/$c.cpio.gz
    printf 'format=1\ncommit=%s\nneeds=btrfs\n' $c > $S/boot/initramfs/$c.manifest
done
echo version=1 > $S/state/format
printf 'current=d1\nprevious=\ncandidate=\ntries=0\nstaged=\n' > $S/state/deploy
printf 'format=1\ncurrent=%s\n' $OLD > $S/state/kernel
mkdir -p $U/media/glassine/deployments/d1/build $U/media/glassine/deployments/d1/switch $U/media/glassine/deployments/d1/work
printf 'base=b1\nkind=install\ncreated=qtest\n' > $U/media/glassine/deployments/d1/meta
# the installer's default slot: the old kernel and the good start disk
PACKED=$(python3 /p/lib/glassine-bootimg-pack $F/board.conf $F/modules/$OLD/zImage $S/boot/dtb/reader@aaaa.dtb \
    $S/boot/initramfs/c1.cpio.gz $W/boot.img --expect-release $OLD)
echo "$PACKED"
# shellcheck source=/dev/null
[ -z "${QTEST_DISK_HOOK:-}" ] || . "$QTEST_DISK_HOOK"
truncate -s 700M $W/sys.img
# the partition below is larger: with --rootdir the file system records more than -b
mkfs.btrfs -q -L system --rootdir $S --subvol ro:bases/b1 --subvol ro:modules/$OLD --subvol ro:modules/$NEW -b 700M $W/sys.img
mke2fs -q -F -t ext4 -b 4096 -L userdata -d $U $W/ud.img 200M
rm -f /out/disk.img; truncate -s 2400M /out/disk.img
printf 'label: dos\nlabel-id: 0x%s\nstart=38912, size=131072\nstart=169984, size=131072\nstart=301056, size=4194304\nstart=4495360, size=409600\n' $SIG |
    sfdisk -q /out/disk.img
put() { dd if=$1 of=/out/disk.img bs=512 seek=$2 conv=notrunc,sparse status=none; }
put $W/boot.img 38912; put $W/sys.img 301056; put $W/ud.img 4495360
rm -f $F/base.tar
