#!/bin/sh
# Inside the armv7 build of test/qemu/armv7.sh: armv7-files.sh OUT
set -eu
O=$1; mkdir -p $O
SIG=5a0c3e7d
W=/w; mkdir -p $W
# the board: conf/board.conf.example's form with this device's keys (specs/016)
cat > $O/board.conf <<CONF
ROOT_PART=PARTUUID=$SIG-03
ROOT_FSTYPE=btrfs
ROOT_LAYOUT=deployments
USERDATA_PART=PARTUUID=$SIG-04
USERDATA_PREFIX=media/glassine
DEVICE=reader
HANDOFF=bootpart-test
DEFAULT_DEV=/dev/disk/by-partuuid/$SIG-01
TEST_DEV=PARTUUID=$SIG-02
TEST_REBOOT_REASON=recovery
DEFAULT_ROLE_MATCH=''
PART_SIZE=67108864
WRITE_MIN_SECTOR=38912
CMDLINE="console=ttyAMA0 panic=5 rdinit=/init"
CMDLINE_MAX=149
CMDLINE_MAX_WORDS=12
PAGE_SIZE=2048
KERNEL_ADDR=0x80808000
RAMDISK_ADDR=0x84000000
SECOND_ADDR=0x81700000
TAGS_ADDR=0x80800100
OS_VERSION=0
CONF
sh /p/build-initramfs.sh $O/initramfs-only.cpio.gz

# the two kernels as module sets (docs/kernel-artifacts.md) and their boot modules,
# which the device's kernel would have built in
: > $W/mods.cpio.gz
for d in /lib/modules/*; do
    rel=${d##*/}
    case $rel in *-virt) img=/boot/vmlinuz-virt; echo $rel > $O/old ;; *-lts) img=/boot/vmlinuz-lts; echo $rel > $O/new ;; esac
    M=$O/modules/$rel; mkdir -p $O/modules
    cp -a /lib/modules/$rel $M; rm -f $M/build $M/source
    cp $img $M/zImage
    printf 'format=1\nrelease=%s\nimage=zImage\nprovides=btrfs overlayfs\n' $rel > $M/kernel.manifest
    sh /p/build-boot-modules.sh --module virtio_mmio $M $W/m.cpio.gz >/dev/null
    cat $W/m.cpio.gz >> $W/mods.cpio.gz
done
# three start disks: the good one; one whose /init can't run (the kernel panics);
# one whose system assembly fails (gr_boot replaced)
cat $O/initramfs-only.cpio.gz $W/mods.cpio.gz > $O/c1.cpio.gz
mkdir -p $W/c2; printf '#!/bin/none\n' > $W/c2/init; chmod 755 $W/c2/init
(cd $W/c2 && echo init | cpio -o -H newc --quiet | gzip -9n) > $O/c2.cpio.gz
mkdir -p $W/c3/lib/glassine-boot
{ cat /p/lib/glassine-root.sh; echo 'gr_boot() { return 1; }'; } > $W/c3/lib/glassine-boot/glassine-root.sh
(cd $W/c3 && find lib -type f | cpio -o -H newc --quiet | gzip -9n) > $O/c3-add.cpio.gz
cat $O/c1.cpio.gz $O/c3-add.cpio.gz > $O/c3.cpio.gz

# the base: this Alpine (busybox, python3), the tools where a device has them, and
# the check script as /sbin/init
B=$W/base; mkdir -p $B
tar -C / -cf - bin sbin etc usr lib var | tar -C $B -xf -
rm -rf $B/lib/modules $B/var/cache/apk/*
mkdir -p $B/proc $B/sys $B/dev $B/run $B/tmp $B/home $B/root $B/lib/modules $B/lib/firmware/updates \
    $B/usr/lib/glassine-boot $B/usr/lib/glassine-bootimg $B/etc/glassine-bootimg
cp /p/lib/*.sh $B/usr/lib/glassine-boot/
cp /p/lib/glassine-bootimg-pack $B/usr/lib/glassine-bootimg/
install -m 755 /p/sbin/glassine-bootimg $B/usr/sbin/
cp $O/board.conf $B/etc/glassine-bootimg/board.conf
rm -f $B/sbin/init; install -m 755 /p/test/qemu/armv7-init.sh $B/sbin/init
tar -C $B --numeric-owner -cf $O/base.tar .
