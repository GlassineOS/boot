# shellcheck shell=sh disable=SC2154  # S, F, OLD, W, PACKED: armv7-disk.sh's
# Sourced by armv7-disk.sh for test/qemu/armv7-loader.sh: what the loader's test puts
# on the system partition besides: the device trees, the two base images, and the
# record of the packed image in the old slot as the current kernel's (a device with
# numbered slots that has taken an update).
rm -f $S/boot/dtb/*
GOOD=reader@$(sha256sum /out/dtb/good.dtb | cut -c1-16) HANG=reader@$(sha256sum /out/dtb/hang.dtb | cut -c1-16)
cp /out/dtb/good.dtb $S/boot/dtb/$GOOD.dtb; cp /out/dtb/hang.dtb $S/boot/dtb/$HANG.dtb
mkdir -p $S/qtest $S/state/bootimg
cp /out/base1.img /out/base2.img $S/qtest/
ID=${PACKED#ID=}; ID=${ID%% *}
printf 'format=1\ncurrent=%s\ncurrent_img=%s\n' $OLD $ID > $S/state/kernel
printf 'format=1\nid=%s\nrelease=%s\ndtb=%s\ninitramfs=c1\n' $ID $OLD $GOOD > $S/state/bootimg/$ID.manifest
printf '%s %s\n' $GOOD $HANG > /out/dtb/names
