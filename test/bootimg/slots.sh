#!/bin/sh
# Host test of glassine-bootimg on a board with numbered partitions and a 32-bit
# kernel (specs/016): the deployments layout, HANDOFF=bootpart-test, slots named
# by identity or by number in a sysfs stand-in, a zImage with the device tree
# appended, the bootloader's command-line limits and the protected start of the
# disk. The slots are files; see kernel.sh for the trial's state machine itself.
set -u
W=/s; SYS=$W/sys; K=$SYS/state/kernel; BI=$SYS/state/bootimg; SB=$W/sysblock; D=$W/dev
mkdir -p $SYS/state $SYS/modules $SYS/boot/dtb $SYS/boot/initramfs $W/run $SB $D
B=/p/sbin/glassine-bootimg
# `lzop` is busybox's, as on a device; the package's /usr/bin/lzop only compresses here
mkdir -p $W/bin; ln -s /bin/lzop $W/bin/lzop; export PATH=$W/bin:$PATH
. /p/lib/glassine-state.sh
export GLASSINE_BI_SYSTEM=$SYS GLASSINE_BI_LIB=/p/lib GLASSINE_DEPLOY_CONF=$W/none GLASSINE_BI_BOARD=$W/board.conf \
    GLASSINE_BI_CMDLINE=$W/cmdline GLASSINE_BI_PACK=/p/lib/glassine-bootimg-pack GLASSINE_BI_LOG=$W/log GLASSINE_BI_TMP=$W/run \
    GLASSINE_BI_NOREBOOT=1 GLASSINE_BI_SYSBLOCK=$SB GLASSINE_BI_DEVDIR=$D GLASSINE_BI_DEVICE_SEED=$W/seed GLASSINE_BI_HEALTH=true \
    GLASSINE_BI_MOUNTS=$W/mounts GLASSINE_BI_RUN_DIR=$W/rundir GLASSINE_BI_UNAME=7.1.0-new
fails=0
ok() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi; }
kv() { gs_kv $K "$1"; }
boot() { echo "console=ttymxc0,115200 panic=10 rdinit=/init glassine.img=$1" > $W/cmdline; }
bset() { sed -i "/^$1=/d" $W/board.conf; echo "$1=$2" >> $W/board.conf; }
holds() { [ "$(head -c "$(gs_kv $BI/$2.manifest size)" "$1" | sha256sum | cut -d' ' -f1)" = "$(gs_kv $BI/$2.manifest sha256)" ]; }
sums() { cat $D/mmcblk0p1 $D/mmcblk0p2 | sha256sum; }

# the eMMC: four numbered partitions, the slots first, from sector 38912
SIG=5a0c3e7d; SLOT=1048576
mkdir -p $SB/devices/mmcblk0
printf 'DEVNAME=mmcblk0\nDEVTYPE=disk\n' > $SB/devices/mmcblk0/uevent; ln -s devices/mmcblk0 $SB/mmcblk0
part() {    # part N START
    mkdir -p $SB/devices/mmcblk0/mmcblk0p$1
    printf 'DEVNAME=mmcblk0p%s\nPARTN=%s\nPARTUUID=%s-0%s\n' $1 $1 $SIG $1 > $SB/devices/mmcblk0/mmcblk0p$1/uevent
    echo $2 > $SB/devices/mmcblk0/mmcblk0p$1/start
    ln -sfn devices/mmcblk0/mmcblk0p$1 $SB/mmcblk0p$1
}
part 1 38912; part 2 40960; part 3 43008; part 4 47104
head -c $SLOT /dev/zero > $D/mmcblk0p1; head -c $SLOT /dev/zero > $D/mmcblk0p2; : > $D/mmcblk0; : > $D/mmcblk0p3

# zimage OUT REL [gzip|xz|lzo] [cut]: a 32-bit ARM zImage as the kernel builds it: the
# magic at 0x24, a decompressor that holds a stray gzip magic, the compressed
# kernel, its size and more code after it. lzo is made by the lzop package's tool
# and read back by busybox's, as on a device.
zimage() {
    printf 'kernel code \0 Linux version %%s (%%s) format string\n Linux version %s (builder@host) #1 SMP\n' "$2" > $W/vmlinux
    head -c 20000 /dev/urandom >> $W/vmlinux
    case ${3:-gzip} in
    gzip) gzip -9n < $W/vmlinux > $W/piggy ;;
    xz) xz --check=crc32 --arm --lzma2=,dict=32MiB < $W/vmlinux > $W/piggy ;;
    lzo) /usr/bin/lzop -9 < $W/vmlinux > $W/piggy ;;
    esac
    [ "${4:-}" != cut ] || { head -c 10000 $W/piggy > $W/piggy.c; mv $W/piggy.c $W/piggy; }
    { head -c 36 /dev/zero; printf '\030\050\157\001'; head -c 24 /dev/zero; printf 'code\037\213\010code'
      cat $W/piggy; printf '\040\116\000\000'; head -c 512 /dev/urandom; } > $1
}
mkrel() {   # mkrel REL [gzip|xz|lzo]
    mkdir -p $SYS/modules/$1
    zimage $SYS/modules/$1/zImage $1 ${2:-gzip}
    printf 'format=1\nrelease=%s\nimage=zImage\nprovides=btrfs overlayfs\n' $1 > $SYS/modules/$1/kernel.manifest
}
echo dtb > $SYS/boot/dtb/reader@aaaa.dtb
echo initramfs > $SYS/boot/initramfs/c1.cpio.gz; printf 'format=1\ncommit=c1\nneeds=btrfs\n' > $SYS/boot/initramfs/c1.manifest
echo version=1 > $SYS/state/format
printf 'current=d1\n' > $SYS/state/deploy
cat > $W/board.conf <<CONF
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
PART_SIZE=$SLOT
WRITE_MIN_SECTOR=38912
CMDLINE="console=ttymxc0,115200 panic=10 rdinit=/init"
CMDLINE_MAX=149
CMDLINE_MAX_WORDS=12
PAGE_SIZE=2048
KERNEL_ADDR=0x80808000
RAMDISK_ADDR=0x84000000
SECOND_ADDR=0x81700000
TAGS_ADDR=0x80800100
OS_VERSION=0
CONF
cp $W/board.conf $W/board.good
mkrel 7.1.0-old; mkrel 7.1.0-new; mkrel 7.1.0-xz xz; mkrel 7.1.0-lzo lzo
printf 'current=7.1.0-old\n' > $K
# the installer's default slot
OLD=$(python3 /p/lib/glassine-bootimg-pack $W/board.conf $SYS/modules/7.1.0-old/zImage $SYS/boot/dtb/reader@aaaa.dtb \
    $SYS/boot/initramfs/c1.cpio.gz $W/old.img | sed -n 's/.*ID=\([0-9a-f]*\).*/\1/p')
dd if=$W/old.img of=$D/mmcblk0p1 conv=notrunc 2>/dev/null
boot $OLD
S0=$(sums)
holds_old() { head -c "$(stat -c %s $W/old.img)" $D/mmcblk0p1 | cmp -s - $W/old.img; }
ins() { $B install "$1" --dtb reader@aaaa --initramfs c1 >$W/out 2>$W/err; }
# refused REL TEXT: the install refused with TEXT, neither slot nor state changed
refused() { cp $K $W/k0; _s=$(sums); ! ins "$1" && grep -q "$2" $W/err && cmp -s $K $W/k0 && [ "$(sums)" = "$_s" ]; }

# --- the kernel ------------------------------------------------------------------
for r in 7.1.0-old:gzip 7.1.0-xz:xz 7.1.0-lzo:lzo; do
    ok "the release of a ${r#*:} zImage read" "[ \"\$(python3 /p/lib/glassine-bootimg-pack --release $SYS/modules/${r%:*}/zImage)\" = ${r%:*} ]"
done
for c in gzip xz lzo; do
    zimage $W/cut 7.1.0-cut $c cut
    ok "a $c zImage whose payload is cut: no release read" "! python3 /p/lib/glassine-bootimg-pack --release $W/cut 2>/dev/null"
done
mkrel 7.1.0-cut; zimage $SYS/modules/7.1.0-cut/zImage 7.1.0-cut xz cut
ok "install of a cut zImage: refused, nothing written" "refused 7.1.0-cut 'is not kernel release 7.1.0-cut'"
mkrel 7.1.0-liar; zimage $SYS/modules/7.1.0-liar/zImage 7.1.0-other
ok "install of a zImage of another release: refused, nothing written" "refused 7.1.0-liar 'is not kernel release 7.1.0-liar'"

# --- the bootloader's command line ------------------------------------------------
bset CMDLINE_MAX 60
ok "a command line over CMDLINE_MAX with glassine.img= counted: refused, nothing written" "refused 7.1.0-new 'characters > CMDLINE_MAX 60'"
cp $W/board.good $W/board.conf; bset CMDLINE_MAX_WORDS 3
ok "more words than CMDLINE_MAX_WORDS, glassine.img= counted: refused" "refused 7.1.0-new '4 words > CMDLINE_MAX_WORDS 3'"
for c in ';' '$' "'" '\\'; do
    cp $W/board.good $W/board.conf; sed -i '/^CMDLINE=/d' $W/board.conf
    case $c in "'") echo 'CMDLINE="a=it'\''s"' >> $W/board.conf ;; *) printf "CMDLINE='a=x%sy'\n" "$c" >> $W/board.conf ;; esac
    ok "a command line holding $c under a limit: refused" "refused 7.1.0-new 'bootloader can.t take'"
done
cp $W/board.good $W/board.conf; sed -i '/^CMDLINE_MAX/d; /^CMDLINE=/d' $W/board.conf; printf "CMDLINE='a=x;y rdinit=/init'\n" >> $W/board.conf
ok "no limit set (the other boards): such a command line is packed as before" "python3 /p/lib/glassine-bootimg-pack $W/board.conf $SYS/modules/7.1.0-new/zImage $SYS/boot/dtb/reader@aaaa.dtb $SYS/boot/initramfs/c1.cpio.gz $W/free.img >/dev/null"
cp $W/board.good $W/board.conf
bset PART_SIZE 4096
ok "an image larger than the slot: refused, nothing written" "refused 7.1.0-new 'pack failed.*limit 4096'"
cp $W/board.good $W/board.conf

# --- what may be written -------------------------------------------------------------
part 2 38911
ok "the trial slot starts before WRITE_MIN_SECTOR: refused, nothing written" "refused 7.1.0-new 'starts at sector 38911, before WRITE_MIN_SECTOR=38912'"
part 2 40960; part 1 100
ok "the default slot starts before it: refused at install, nothing written" "refused 7.1.0-new 'starts at sector 100, before'"
part 1 38912
bset TEST_DEV $D/mmcblk0
ok "the whole disk as a slot: refused" "refused 7.1.0-new 'not a partition whose start is known'"
bset TEST_DEV PARTUUID=$SIG-01
ok "both slots the same partition: refused" "refused 7.1.0-new 'are the same partition'"
bset TEST_DEV PARTUUID=$SIG-09
ok "a slot identity no partition has: refused, said" "refused 7.1.0-new 'no partition carries PARTUUID=$SIG-09'"
bset TEST_DEV PARTUUID=$SIG
ok "a slot identity that isn't whole: refused" "refused 7.1.0-new 'not a whole partition identity'"
cp $W/board.good $W/board.conf
bset HANDOFF blocklist
ok "HANDOFF=blocklist with identities: refused (it names partitions by name)" "refused 7.1.0-new 'identity (PARTUUID=) is not supported'"
cp $W/board.good $W/board.conf
bset HANDOFF uefi
ok "HANDOFF=uefi on a zImage: refused" "refused 7.1.0-new 'starts an EFI stub (vmlinuz) only\\|boot partition'"
cp $W/board.good $W/board.conf

# --- install, the trial, accept: both slots by identity -----------------------------
ok "install a zImage: the trial slot written and read back, the default slot untouched" "ins 7.1.0-new && [ \"\$(kv candidate)\" = 7.1.0-new ] && holds $D/mmcblk0p2 \$(kv candidate_img) && head -c \$(stat -c %s $W/old.img) $D/mmcblk0p1 | cmp -s - $W/old.img"
NEW=$(kv candidate_img)
ok "the image: the zImage with the device tree appended, the header's command line within the limits" "cat $SYS/modules/7.1.0-new/zImage $SYS/boot/dtb/reader@aaaa.dtb > $W/ka && dd if=$BI/$NEW.img bs=2048 skip=1 2>/dev/null | head -c \$(stat -c %s $W/ka) | cmp -s - $W/ka && [ \"\$(dd if=$BI/$NEW.img bs=64 skip=1 count=8 2>/dev/null | tr -d '\\000')\" = \"console=ttymxc0,115200 panic=10 rdinit=/init glassine.img=$NEW\" ]"
ok "kernels: both slots' zImage releases read" "mkdir -p $SYS/modules/7.1.0-old && $B kernels > $W/kout && grep -qx '7.1.0-old default-slot' $W/kout && grep -qx '7.1.0-new test-slot' $W/kout"
ok "reboot-test: requested" "$B reboot-test 2>/dev/null && [ \"\$(kv requested)\" = $NEW ]"
# the initramfs's part of a trial: the try taken, the current deployment booted
boot $NEW; gs_update $K tries=0 requested=; mkdir -p $W/rundir; echo d1 > $W/rundir/booted; echo 'x /lib/modules/7.1.0-new x' > $W/mounts
ok "promote on the healthy trial: the default slot gets the kernel, the old one recorded (seeded) with its release" "$B promote 2>$W/err && [ \"\$(kv current)\" = 7.1.0-new ] && [ -z \"\$(kv candidate)\" ] && holds $D/mmcblk0p1 $NEW && [ \"\$(kv previous_img)\" = $OLD ] && [ \"\$(gs_kv $BI/$OLD.manifest release)\" = 7.1.0-old ]"
ok "rollback: the old zImage back on the default slot" "$B rollback >/dev/null 2>$W/err && holds $D/mmcblk0p1 $OLD"

# a failed trial, and a slot that moved before the bound after the install
boot $OLD; ins 7.1.0-xz; XZ=$(kv candidate_img)
boot $XZ; gs_update $K tries=0; echo 'x /lib/modules/7.1.0-xz x' > $W/mounts
ok "an unhealthy trial: failed, the default slot untouched" "GLASSINE_BI_HEALTH=false GLASSINE_BI_UNAME=7.1.0-xz $B promote 2>$W/err; [ \"\$(kv failed_img)\" = $XZ ] && holds $D/mmcblk0p1 $OLD"
boot $OLD; ins 7.1.0-lzo; LZ=$(kv candidate_img); boot $LZ; gs_update $K tries=0; echo 'x /lib/modules/7.1.0-lzo x' > $W/mounts
part 1 100; S1=$(sums)
ok "accept with the default slot now before the bound: not written" "! GLASSINE_BI_UNAME=7.1.0-lzo $B accept 2>$W/err && grep -q 'before WRITE_MIN_SECTOR' $W/err && [ \"\$(sums)\" = \"$S1\" ] && [ -z \"\$(kv writing)\" ]"
printf 'writing=%s\nwriting_op=accept\n' $LZ >> $K
ok "an unfinished write whose slot is before the bound: promote writes nothing" "! $B promote 2>$W/err && [ \"\$(sums)\" = \"$S1\" ]"

# --- a write that doesn't read back, on slots named by identity ----------------------
part 1 38912; printf '#' > $W/bad
BAD='printf X | dd of="$2" bs=1 seek=5000 conv=notrunc 2>/dev/null'
cp $W/board.good $W/board.conf; rm -f $K $BI/*; printf 'current=7.1.0-old\n' > $K
dd if=$W/old.img of=$D/mmcblk0p1 conv=notrunc 2>/dev/null; boot $OLD
ok "the trial slot doesn't read back: the install fails, no candidate to start, the default slot untouched" "! GLASSINE_BI_TEST=1 GLASSINE_BI_AFTER_BODY='$BAD' $B install 7.1.0-new --dtb reader@aaaa --initramfs c1 >$W/out 2>$W/err && grep -q 'read-back failed' $W/err && [ -z \"\$(kv candidate_img)\" ] && holds_old"
ins 7.1.0-new; NEW=$(kv candidate_img); boot $NEW; gs_update $K tries=0; echo 'x /lib/modules/7.1.0-new x' > $W/mounts
ok "the default slot doesn't read back on promote: not taken as current, said" "GLASSINE_BI_TEST=1 GLASSINE_BI_AFTER_BODY='case \$1:\$2 in *.img:$D/mmcblk0p1) $BAD ;; esac' $B promote >$W/out 2>$W/err; grep -q 'read-back failed' $W/err $W/log && [ \"\$(kv current)\" = 7.1.0-old ]"
ok "... and the default slot holds the old image again (put back from RAM)" "holds_old"

echo "$fails failed"
[ $fails = 0 ] || { cat $W/log | tail -30; exit 1; }
