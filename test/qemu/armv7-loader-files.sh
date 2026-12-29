#!/bin/sh
# Inside the armv7 build of test/qemu/armv7-loader.sh, after armv7-files.sh OUT: the
# same files, changed for a device behind a base layer (HANDOFF=uefi with BOOT_OFFSET,
# docs/boot-partition.md): the board, the tools and the agent in the base, and the
# start disks of the kernel sets (without boot modules: the device's tools add them).
#   armv7-loader-files.sh OUT
set -eu
O=$1 W=/w/loader; mkdir -p $W/base
SIG=5a0c3e7d
sed -i -e '/^HANDOFF=/d;/^TEST_DEV=/d;/^TEST_REBOOT_REASON=/d' $O/board.conf
printf 'HANDOFF=uefi\nBOOT_PART=PARTUUID=%s-01\nBOOT_OFFSET=8388608\n' $SIG >> $O/board.conf

tar -C $W/base -xf $O/base.tar
B=$W/base
cp /p/sbin/glassine-bootimg /p/sbin/glassine-loader-mark /p/sbin/glassine-deploy-accept /p/sbin/glassine-deploy \
    /p/sbin/glassine-splash-store /p/sbin/glassine-reboot-clean $B/usr/sbin/
chmod 755 $B/usr/sbin/glassine*
cp /p/build-boot-modules.sh $B/usr/lib/glassine-bootimg/
mkdir -p $B/usr/lib/glassine-bootimg/conf $B/etc/glassine
cp /p/conf/boot-modules $B/usr/lib/glassine-bootimg/conf/
# QEMU virt's disk bus, which Alpine's kernels have as a module (a device's kernel
# names its own here)
echo virtio_mmio >> $B/usr/lib/glassine-bootimg/conf/boot-modules
cp /p/test/bootpart/loader_model.py $B/usr/lib/glassine-bootimg/
cp $O/board.conf $B/etc/glassine-bootimg/board.conf
echo ACCEPT_AFTER=0 > $B/etc/glassine/deploy.conf
install -m 755 /p/test/qemu/armv7-loader-init.sh $B/sbin/init
tar -C $B --numeric-owner -cf $O/base.tar .

# the sets' start disks. u1 good; u2 can't run its /init (panic); u3 can't assemble
# the system; u4 and u7 as u1, other bytes; u5 and u6 as u1 until /qtest-hang is on
# userdata, then they hang (the guest sets it)
I=$O/initramfs-only.cpio.gz
pack() { (cd $1 && find . -type f | sed 's|^\./||' | cpio -o -H newc --quiet | gzip -9n); }
# named COMMIT12@ID, as the tools want them: 00000000000N@1
U=$O/00000000000
cat $I > ${U}1@1.cpio.gz
mkdir -p $W/u2; printf '#!/bin/none\n' > $W/u2/init; chmod 755 $W/u2/init
pack $W/u2 > $W/u2.cpio.gz; cat $I $W/u2.cpio.gz > ${U}2@1.cpio.gz
cat $I $O/c3-add.cpio.gz > ${U}3@1.cpio.gz
for n in 4 7; do
    mkdir -p $W/m$n; echo $n > $W/m$n/qtest-mark; pack $W/m$n > $W/m.cpio.gz; cat $I $W/m.cpio.gz > ${U}$n@1.cpio.gz
done
for n in 5 6; do
    d=$W/h$n; mkdir -p $d/lib/glassine-boot
    { sed 's/^gr_boot() {/gr_boot_real() {/' /p/lib/glassine-root.sh
      cat <<H
gr_boot() {     # test $n
    mkdir -p /qhang
    if mount -t ext4 -o ro /dev/vda4 /qhang; then
        if [ -e /qhang/qtest-hang ]; then echo "QTEST HANG" > /dev/console; while :; do sleep 1000; done; fi
        umount /qhang
    fi
    gr_boot_real "\$@"
}
H
    } > $d/lib/glassine-boot/glassine-root.sh
    pack $d > $W/h.cpio.gz; cat $I $W/h.cpio.gz > ${U}$n@1.cpio.gz
done

# two stand-ins for the recovery image (step g): a kernel of their own start and a
# memory image that says it is the recovery, with the command line, and restarts. The
# random file makes them so large that an update needs the previous kernel set's room
for n in 1 2; do
    r=$W/rec$n; mkdir -p $r/bin $r/proc $r/dev
    cp /bin/busybox.static $r/bin/busybox
    cat > $r/init <<'INIT'
#!/bin/busybox sh
/bin/busybox mount -t devtmpfs dev /dev
/bin/busybox mount -t proc proc /proc
exec > /dev/console 2>&1
/bin/busybox echo "QTEST RECOVERY $(/bin/busybox cat /proc/cmdline)"
/bin/busybox sleep 2
/bin/busybox reboot -f
INIT
    chmod 755 $r/init
    head -c 14680064 /dev/urandom > $r/pad
    # with the directories: pack() names files only
    (cd $r && find . | sed -n 's|^\./||p' | cpio -o -H newc --quiet | gzip -1n) > $O/rec$n.cpio.gz
done
