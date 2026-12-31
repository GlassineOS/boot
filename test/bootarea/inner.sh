#!/bin/sh
# Host test of `glassine-bootimg bootarea` and HANDOFF=uefi with BOOT_OFFSET on an MBR
# disk (a file behind a loop device with real partitions), in Alpine (busybox as on the
# device). The disk: p1 and p2 the boot partitions, p3 the system partition, p4 the data
# partition. What the area holds is read by loader_model.py, the loader's reader.
# shellcheck disable=SC2089,SC2090,SC2034  # the hooks are code, eval'd by the library; variables the sourced libraries read
set -u
M="python3 /p/test/bootpart/loader_model.py"
W=/w; mkdir -p $W/tmp $W/run $W/m
fails=0
ok() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; [ ! -s $W/err ] || sed "s/^/     err: /" $W/err | tail -n 4; fails=$((fails + 1)); fi; : > $W/err; }
sha() { sha256sum < "$1" | cut -d' ' -f1; }

# --- the disk ------------------------------------------------------------------------
i=0; while [ $i -lt 64 ]; do
    d=$(cat /sys/block/loop$i/dev 2>/dev/null || echo 7:$i)
    [ -b /dev/loop$i ] || mknod /dev/loop$i b ${d%:*} ${d#*:}
    i=$((i + 1))
done
truncate -s 200M $W/disk.img
sfdisk -q $W/disk.img <<'X' >/dev/null
label: dos
label-id: 0x5117a1e5
start=2048, size=98304, type=83
start=100352, size=98304, type=83
start=198656, size=32768, type=83
start=231424, size=32768, type=83
X
LD=$(losetup -f); losetup -P $LD $W/disk.img
L=${LD#/dev/}
trap 'umount $W/m 2>/dev/null; losetup -d $LD 2>/dev/null' EXIT
mkdir -p $W/sb
ln -s /sys/devices/virtual/block/$L $W/sb/$L
for n in 1 2 3 4; do
    d=$(cat /sys/class/block/${L}p$n/dev); [ -b /dev/${L}p$n ] || mknod /dev/${L}p$n b ${d%:*} ${d#*:}
    ln -s /sys/devices/virtual/block/$L/${L}p$n $W/sb/${L}p$n
done
P1=/dev/${L}p1 P2=/dev/${L}p2
ID1=5117a1e5-01 ID2=5117a1e5-02 SU=5117a1e5-03 UU=5117a1e5-04
OFF=8388608
start_of() { echo $(($(cat /sys/class/block/${L}p$1/start) * 512)); }
# the area of partition N, mounted read-only for a look (area N; unarea)
area() { AL=$(losetup -f) && losetup -r -o $OFF $AL /dev/${L}p$1 && mount -t vfat -o ro $AL $W/m; }
unarea() { umount $W/m; losetup -d $AL; }
no_loops() {   # nothing mounted, no loop device on a partition (udev may hold one a moment)
    ! grep -q "$W/run" /proc/mounts || return 1
    for _i in 1 2 3 4 5 6 7 8 9 10; do losetup -a | grep -q "${L}p" || return 0; sleep 0.3; done
    return 1
}
# everything of the disk outside the named partition's area
outside() { { dd if=$W/disk.img bs=1M count=$(( ($(start_of $1) + OFF) / 1048576 )) 2>/dev/null
              dd if=$W/disk.img bs=1M skip=$(( ($(start_of $1) + 48 * 1048576) / 1048576 )) 2>/dev/null; } | sha256sum; }

# --- the system ------------------------------------------------------------------------
. /p/lib/glassine-state.sh
SYS=$W/sys K=$SYS/state/kernel BI=$SYS/state/bootimg B=/p/sbin/glassine-bootimg
mkdir -p $SYS/state $SYS/modules $SYS/boot/initramfs $SYS/boot/dtb
printf '#!/bin/sh\nprintf "modules of %%s" "${1##*/}" > "$2"\n' > $W/bootmods; chmod +x $W/bootmods
mkrel() {   # mkrel REL [KIB]: a 32-bit zImage that is an EFI stub
    mkdir -p $SYS/modules/$1
    python3 - $SYS/modules/$1/zImage "$1" ${2:-64} <<'X'
import gzip, os, sys
head = bytearray(64); head[0:2] = b'MZ'; head[0x24:0x28] = b'\x18\x28\x6f\x01'
open(sys.argv[1], 'wb').write(bytes(head) + gzip.compress(b'Linux version %s (b) #1' % sys.argv[2].encode() + b'\0') + os.urandom(int(sys.argv[3]) * 1024))
X
    printf 'format=1\nrelease=%s\nimage=zImage\nprovides=btrfs\n' "$1" > $SYS/modules/$1/kernel.manifest
}
mkrel 7.0.0-a; mkrel 7.1.0-b; mkrel 7.2.0-c
echo initramfs-c1 > $SYS/boot/initramfs/c1@1.cpio.gz; printf 'format=1\ncommit=c1\nneeds=btrfs\n' > $SYS/boot/initramfs/c1@1.manifest
dt() { echo "device-tree-$1" > $W/dt; _d=dev1@$(sha256sum $W/dt | cut -c1-16); mv $W/dt $SYS/boot/dtb/$_d.dtb; echo $_d; }
DA=$(dt a) DB=$(dt b)
echo version=1 > $SYS/state/format; printf 'current=d1\n' > $SYS/state/deploy
printf 'current=7.0.0-a\ncurrent_img=00000000000000aa\n' > $K
mkdir -p $BI; printf 'format=1\nid=00000000000000aa\nrelease=7.0.0-a\ndtb=$DA\ninitramfs=c1@1\n' > $BI/00000000000000aa.manifest
echo "RUN_DIR=$W/run" > $W/conf
cat > $W/board.conf <<X
ROOT_LAYOUT=deployments
HANDOFF=uefi
BOOT_PART=PARTUUID=$ID1
BOOT_OFFSET=$OFF
ROOT_PART=PARTUUID=$SU
USERDATA_PART=PARTUUID=$UU
DEFAULT_DEV=PARTUUID=$ID1
WRITE_MIN_SECTOR=2048
DEVICE=dev1
CMDLINE="panic=10 loglevel=4"
X
export GLASSINE_BI_TEST=1 GLASSINE_BI_SYSTEM=$SYS GLASSINE_BI_LIB=/p/lib GLASSINE_DEPLOY_CONF=$W/conf GLASSINE_BI_BOARD=$W/board.conf \
    GLASSINE_BI_CMDLINE=$W/cmdline GLASSINE_BI_LOG=$W/log GLASSINE_BI_TMP=$W/tmp GLASSINE_BI_NOREBOOT=1 GLASSINE_BI_RUN_DIR=$W/run \
    GLASSINE_BI_SYSBLOCK=$W/sb GLASSINE_BI_DEVDIR=/dev GLASSINE_BI_BOOTMODS=$W/bootmods GLASSINE_BI_PACK=/p/lib/glassine-bootimg-pack GLASSINE_BI_HEALTH=true GLASSINE_BI_MOUNTS=$W/mounts
kv() { gs_kv $K "$1"; }
bset() { sed -i "s#^$1=.*#$1=$2#" $W/board.conf; }
# today's start: the old packed image, no identities on the command line
echo "console=x glassine.img=00000000000000aa" > $W/cmdline
: > $W/mounts
area_get() { area $1; $M get $W/m "$2"; unarea; }
rec() { area_get 1 "$1"; }

# --- refusals, nothing written --------------------------------------------------------
dd if=/dev/urandom of=$W/disk.img bs=1M seek=1 count=1 conv=notrunc 2>/dev/null; sync
H0=$(sha $W/disk.img)
MK="$B bootarea make"
a="--set 7.0.0-a --dtb $DA"
ok "make: the default slot without --default-slot: refused" "! $MK PARTUUID=$ID1 $a 2>$W/err && grep -q 'is the default slot' $W/err"
ok "make: the system, the data partition: refused" "! $MK PARTUUID=$SU $a 2>$W/err && grep -q 'is the system partition' $W/err && ! $MK PARTUUID=$UU $a --default-slot 2>$W/err && grep -q 'is the data partition' $W/err"
ok "make: a whole disk, a file, an identity no partition has: refused" "! $MK $LD $a 2>$W/err && grep -q 'not a partition' $W/err && ! $MK $W/disk.img $a 2>$W/err && grep -q 'not a block device' $W/err && ! $MK PARTUUID=5117a1e5-09 $a 2>$W/err && grep -q 'no partition carries' $W/err"
bset WRITE_MIN_SECTOR 100353
ok "make: a partition before WRITE_MIN_SECTOR: refused" "! $MK PARTUUID=$ID2 $a 2>$W/err && grep -q 'before WRITE_MIN_SECTOR' $W/err"
bset WRITE_MIN_SECTOR 2048
bset ROOT_PART PARTUUID=5117a1e5-09
ok "make: a system partition that isn't there (wrong identity): refused" "! $MK PARTUUID=$ID2 $a 2>$W/err && grep -q 'the system partition' $W/err"
bset ROOT_PART PARTUUID=$SU
for off in 4096 1048577 999999999999 abc; do
    bset BOOT_OFFSET $off
    ok "make: BOOT_OFFSET=$off: refused" "! $MK PARTUUID=$ID2 $a 2>$W/err && grep -q BOOT_OFFSET $W/err"
done
bset BOOT_OFFSET $OFF
ok "make: without --dtb, a dtb of another device, a release without a kernel: refused" "! $MK PARTUUID=$ID2 --set 7.0.0-a 2>$W/err && ! $MK PARTUUID=$ID2 --set 7.0.0-a --dtb dev2@aaaa 2>$W/err && grep -q 'another device' $W/err && ! $MK PARTUUID=$ID2 --set 9 --dtb $DA 2>$W/err"
ok "make: a key the tool writes itself, or a bad one: refused" "! $MK PARTUUID=$ID2 $a --key seq=9 2>$W/err && ! $MK PARTUUID=$ID2 $a --key A=1 2>$W/err"
bigdt() { head -c $1 /dev/urandom > $W/dt; _d=dev1@$(sha256sum $W/dt | cut -c1-16); mv $W/dt $SYS/boot/dtb/$_d.dtb; echo $_d; }
BIG=$(bigdt 1048577) MAX=$(bigdt 1048576)
ok "make: a dtb over 1 MiB (the loader's limit): refused" "! $MK PARTUUID=$ID2 --set 7.0.0-a --dtb $BIG 2>$W/err && grep -q 'larger than 1048576' $W/err"
ok "make: a dtb of exactly 1 MiB passes that check" "! $MK PARTUUID=$ID2 --set 9 --dtb $MAX 2>$W/err && ! grep -q 'larger than' $W/err"
mkrel 8.0.0-big 45000
ok "make: a set that doesn't fit the area: refused" "! $MK PARTUUID=$ID2 --set 8.0.0-big --dtb $DA 2>$W/err && grep -q 'nothing written' $W/err"
rm -rf $SYS/modules/8.0.0-big
ok "after every refusal the disk is byte for byte as it was, no loop left" "[ \$(sha $W/disk.img) = $H0 ] && no_loops"

# --- make on the second partition --------------------------------------------------------
O2=$(outside 2)
ok "make on the second partition: the area" "$MK PARTUUID=$ID2 $a --key key_wait=0 >$W/out 2>$W/err && no_loops"
ok "make: nothing outside that area changed" "[ \"\$(outside 2)\" = \"$O2\" ]"
ok "make: state/kernel unchanged" "[ \$(kv current_img) = 00000000000000aa ]"
area 2
SET2=$($M get $W/m default)
ok "make: FAT16, label GLASSINE" "[ \"\$(dd if=$AL bs=1 skip=54 count=5 2>/dev/null)\" = FAT16 ] && [ \"\$(dd if=$AL bs=1 skip=43 count=8 2>/dev/null)\" = GLASSINE ]"
ok "make: the record by the loader's rules: seq 1, both slots, key_wait=0" "[ \"\$($M in-use $W/m | head -n 1)\" = 'a 1 1' ] && [ \"\$($M get $W/m key_wait)\" = 0 ] && cmp -s $W/m/glassine/loader.a $W/m/glassine/loader.b"
ok "make: the set by the loader's rules, with its dtb" "$M set-ok $W/m $SET2 \$($M get $W/m default_rec) && cmp -s $W/m/glassine/sets/$SET2/dtb $SYS/boot/dtb/$DA.dtb && cmp -s $W/m/glassine/sets/$SET2/vmlinuz $SYS/modules/7.0.0-a/zImage"
ok "make for the second partition: glassine.boot= on the base command line" "grep -q '^cmdline=panic=10 loglevel=4 glassine.boot=PARTUUID=$ID2 glassine.system=PARTUUID=$SU glassine.userdata=PARTUUID=$UU glassine.img=$SET2\$' $W/m/glassine/sets/$SET2/set.rec"
ok "make: set.rec: dtb_sha256 and dtb_size after initrd_size" "[ \"\$(sed -n '7,9s/=.*//p' $W/m/glassine/sets/$SET2/set.rec | tr '\n' ' ')\" = 'initrd_size dtb_sha256 dtb_size ' ]"
ok "the set's id: a fourth line for the dtb" "[ $SET2 = \$(printf '%s\n%s\n%s\n%s\n' \$(sha $W/m/glassine/sets/$SET2/vmlinuz) \$(sha $W/m/glassine/sets/$SET2/initrd) 'panic=10 loglevel=4 glassine.boot=PARTUUID=$ID2' \$(sha $SYS/boot/dtb/$DA.dtb) | sha256sum | cut -c1-16) ]"
unarea
H1=$(sha $W/disk.img)
ok "make over a record: refused without --force, nothing written" "! $MK PARTUUID=$ID2 $a 2>$W/err && grep -q 'holds a loader record already' $W/err && [ \$(sha $W/disk.img) = $H1 ] && no_loops"
ok "make over a record with --force: a new area" "$MK PARTUUID=$ID2 $a --force 2>$W/err && no_loops && area 2 && [ -z \"\$($M get $W/m key_wait)\" ]; unarea"
# cuts: the slot written is damaged, or the run is killed between the two slots
ok "make: a slot that doesn't read back: exit 1, unmounted" "! GLASSINE_BI_AFTER_SLOT='printf Z | dd of=\$1 bs=1 seek=40 conv=notrunc 2>/dev/null' $MK PARTUUID=$ID2 $a --force 2>$W/err && grep -q \"doesn't read back\" $W/err && no_loops"
ok "make: a set file that doesn't read back: no loader record" "! GLASSINE_BI_AFTER_SETFILE='truncate -s 3 \$1' $MK PARTUUID=$ID2 $a --force 2>$W/err && grep -q 'no loader record written' $W/err && no_loops && area 2 && ! $M in-use $W/m >/dev/null; unarea"
ok "make: killed after the first slot: that slot's set is whole (the loader can start it)" "{ GLASSINE_BI_AFTER_SLOT='kill -KILL \$\$' $MK PARTUUID=$ID2 $a --force 2>$W/err; :; }; umount $W/run/boot-partition && area 2 && $M set-ok $W/m \$($M get $W/m default) \$($M get $W/m default_rec); r=\$?; unarea; [ \$r = 0 ] && no_loops"
ok "make: killed by TERM after the first slot: unmounted, the loop gone" "{ GLASSINE_BI_AFTER_SLOT='kill -TERM \$\$; true' $MK PARTUUID=$ID2 $a --force 2>$W/err; :; }; no_loops"

# --- base -----------------------------------------------------------------------------
python3 - $W/base.img <<'X'
import os, struct, sys
def img(k, r):
    pad = lambda b: b + b'\0' * (-len(b) % 2048)
    h = b'ANDROID!' + struct.pack('<10I', len(k), 0x8000, len(r), 0x1000000, 0, 0, 0x100, 2048, 0, 0)
    return pad(h) + pad(k) + pad(r)
open(sys.argv[1], 'wb').write(img(os.urandom(500000), os.urandom(200000)))
open(sys.argv[1] + '.big', 'wb').write(img(os.urandom(9000000), b'r'))
open(sys.argv[1] + '.cut', 'wb').write(img(os.urandom(500000), b'r')[:300000])
open(sys.argv[1] + '.no', 'wb').write(os.urandom(100000))
X
H1=$(sha $W/disk.img)
BA="$B bootarea base"
ok "base: the default slot without --default-slot: refused" "! $BA PARTUUID=$ID1 $W/base.img 2>$W/err && grep -q 'default slot' $W/err"
ok "base: too large, cut, no boot image: refused" "! $BA PARTUUID=$ID2 $W/base.img.big 2>$W/err && grep -q 'does not fit below' $W/err && ! $BA PARTUUID=$ID2 $W/base.img.cut 2>$W/err && ! $BA PARTUUID=$ID2 $W/base.img.no 2>$W/err && grep -q 'not a whole Android' $W/err"
ok "base: the refusals wrote nothing" "[ \$(sha $W/disk.img) = $H1 ]"
area2=$(dd if=$P2 bs=1M skip=8 iflag=direct 2>/dev/null | sha256sum)
ok "base: written at the start of the partition, the area untouched" "$BA PARTUUID=$ID2 $W/base.img 2>$W/err && sync && blockdev --flushbufs $P2 && [ \"\$(head -c \$(stat -c %s $W/base.img) $P2 | sha256sum)\" = \"\$(sha256sum < $W/base.img)\" ] && [ \"\$(dd if=$P2 bs=1M skip=8 iflag=direct 2>/dev/null | sha256sum)\" = \"$area2\" ]"
ok "base: a write that doesn't read back (both tries): exit 1, the header not left valid" "! GLASSINE_BI_AFTER_BODY='printf X | dd of=$P2 bs=1 seek=300000 conv=notrunc 2>/dev/null' $BA PARTUUID=$ID2 $W/base.img 2>$W/err && grep -q 'read-back failed' $W/err"
ok "base: cut before the header: no bootable header" "{ GLASSINE_BI_AFTER_BODY='kill -KILL \$\$' $BA PARTUUID=$ID2 $W/base.img 2>$W/err; :; }; [ \"\$(head -c 4096 $P2 | tr -d '\000' | wc -c)\" = 0 ]"

# --- the first partition, and the first start from it ------------------------------------
ok "make and base on the first partition with --default-slot" "$MK PARTUUID=$ID1 $a --default-slot --key key_wait=0 2>$W/err && $BA PARTUUID=$ID1 $W/base.img --default-slot 2>>$W/err && no_loops"
SET1=$(rec default)
ok "the set of the first partition: no glassine.boot=, another id than the second's" "area 1 && ! grep -q glassine.boot $W/m/glassine/sets/$SET1/set.rec; r=\$?; unarea; [ \$r = 0 ] && [ $SET1 != $SET2 ]"
boot() {    # boot ID [WORD]: this start runs set ID
    echo "panic=10 loglevel=4 ${2:-} glassine.system=PARTUUID=$SU glassine.userdata=PARTUUID=$UU glassine.img=$1" > $W/cmdline
    GLASSINE_BI_UNAME=$(gs_kv "$BI/$1.manifest" release); export GLASSINE_BI_UNAME
    [ -n "$GLASSINE_BI_UNAME" ] || GLASSINE_BI_UNAME=7.0.0-a
    echo "x /lib/modules/$GLASSINE_BI_UNAME x" > $W/mounts
}
# the loader's own write on partition N
next() { _n=$1; shift; AL=$(losetup -f) && losetup -o $OFF $AL /dev/${L}p$_n && mount -t vfat $AL $W/m && $M next $W/m "$@"; _r=$?; umount $W/m; losetup -d $AL; return $_r; }
next 1 unmarked=1 started=$SET1 started_why=default
boot $SET1
# the area made with another kernel than the one the packed image's record names
cp -a $SYS/state $W/state.kept
gs_update $K current=6.9.0-old previous=6.8.0-old previous_img=y
boot $SET2
ok "promote, another set than the default runs: another release's record stays" "$B promote 2>$W/err; [ \"\$(kv current)\" = 6.9.0-old ] && no_loops"
boot $SET1
ok "promote on the first start of a newer kernel: recorded, no previous" "$B promote 2>$W/err && [ \"\$(kv current_img)\" = $SET1 ] && [ \"\$(kv current)\" = 7.0.0-a ] && [ -z \"\$(kv previous)\$(kv previous_img)\" ] && no_loops"
rm -rf $SYS/state; mv $W/state.kept $SYS/state
ok "promote on the first start: the set recorded as the current one (the packed image's record replaced)" "$B promote 2>$W/err && [ $(kv current_img) != x ] && [ \$(kv current_img) = $SET1 ] && [ \$(gs_kv $BI/$SET1.manifest dtb) != '' ] && cmp -s $BI/$SET1.dtb $SYS/boot/dtb/$DA.dtb && no_loops"
echo d1 > $W/run/booted
ok "loader-mark healthy: unmarked=0 in the area, key_wait kept" "sh /p/sbin/glassine-loader-mark healthy 2>$W/err && [ \$(rec unmarked) = 0 ] && [ \$(rec key_wait) = 0 ] && no_loops"
ok "loader-mark shutdown (unmarked 1 again, no mark this start)" "next 1 unmarked=1 && rm -f $W/run/loader-marked && sh /p/sbin/glassine-loader-mark shutdown 2>$W/err && [ \$(rec unmarked) = 0 ] && no_loops"
ok "restart-check: nothing for this start's set" "[ -z \"\$(sh /p/sbin/glassine-loader-mark restart-check)\" ] && no_loops"
ok "status and kernels" "$B status | grep -qx state=none && $B kernels | grep -qx '7.0.0-a set:$SET1' && no_loops"

# --- install, reboot-test, accept, rollback, cancel, retry ---------------------------------
ok "install: a dtb over 1 MiB: refused" "! $B install 7.1.0-b --initramfs c1@1 --dtb $BIG >/dev/null 2>$W/err && grep -q 'larger than 1048576' $W/err && [ -z \"\$(rec trial)\" ]"
ok "install: without --dtb the current set's dtb" "$B install 7.1.0-b --initramfs c1@1 >/dev/null 2>$W/err && C1=\$(kv candidate_img) && [ \$(gs_kv $BI/\$C1.manifest dtb) = $DA ] && [ \$(rec trial) = \$C1 ] && [ \$(rec key_wait) = 0 ] && no_loops"
C1=$(kv candidate_img)
ok "install: the set by the loader's rules" "area 1 && $M set-ok $W/m $C1 \$($M get $W/m trial_rec); r=\$?; unarea; [ \$r = 0 ]"
ok "reboot-test: request=trial, both slots" "$B reboot-test 2>$W/err && [ \$(rec request) = trial ] && no_loops"
next 1 request= started=$C1 started_why=request
boot $C1; gs_update $K tries=0 requested=; rm -f $W/tmp/glassine-bootimg.requested
ok "promote on the trial: accepted, previous = the old default" "$B promote 2>$W/err && [ \$(rec default) = $C1 ] && [ \$(rec previous) = $SET1 ] && [ \$(rec key_wait) = 0 ] && [ \$(kv current_img) = $C1 ] && no_loops"
ok "rollback: the previous set is the default again" "$B rollback >/dev/null 2>$W/err && [ \$(rec default) = $SET1 ] && [ \$(rec previous) = $C1 ] && no_loops"
boot $SET1
ok "install, cancel: the trial gone" "$B install 7.2.0-c --initramfs c1@1 --dtb $DB >/dev/null 2>$W/err && C2=\$(kv candidate_img) && $B cancel >/dev/null 2>&1 && [ -z \"\$(rec trial)\" ] && no_loops"
$B install 7.2.0-c --initramfs c1@1 --dtb $DB >/dev/null 2>&1
C2=$(kv candidate_img)
ok "a trial that never started fails; retry writes it again" "$B reboot-test 2>$W/err && rm -f $W/tmp/glassine-bootimg.requested && $B promote 2>>$W/err && [ \$(kv failed_img) = $C2 ] && $B retry >/dev/null 2>>$W/err && [ \$(rec trial) = $C2 ] && no_loops"
$B cancel >/dev/null 2>&1
ok "rollback --limit after a healthy limit start: the previous set is the default" "next 1 started=$C1 started_why=limit unmarked=0 && boot $C1 && $B rollback --limit >/dev/null 2>$W/err && [ \$(rec default) = $C1 ] && [ \$(rec previous) = $SET1 ] && no_loops"

# --- power cuts at every write of an install -----------------------------------------------
# the run killed after the Nth write (set files and slots counted together), for every N
CUT='n=$(cat /w/cnt); echo $((n - 1)) > /w/cnt; [ "$n" != 0 ] || { sync; kill -KILL $$; }; true'
DEF=$(rec default) n=0 cuts=1
while [ $n -lt 30 ]; do
    echo $n > /w/cnt
    GLASSINE_BI_AFTER_SETFILE=$CUT GLASSINE_BI_AFTER_SLOT=$CUT $B install 7.2.0-c --initramfs c1@1 >/dev/null 2>$W/err && break
    umount $W/run/boot-partition 2>/dev/null
    { [ "$(rec default)" = $DEF ] && area 1 && $M set-ok $W/m $DEF "$($M get $W/m default_rec)" &&
        { t=$($M get $W/m trial); [ -z "$t" ] || $M set-ok $W/m $t "$($M get $W/m trial_rec)"; }; } || { cuts=0; echo "  cut after write $n: the area is not right"; }
    unarea
    n=$((n + 1))
done
ok "install cut after each of its writes ($n cuts): the default set stays and checks, a named trial is whole" "[ $cuts = 1 ] && [ $n -ge 6 ] && [ $n -lt 30 ] && no_loops"
ok "install after the cuts: the candidate, nothing left over" "C=\$(kv candidate_img) && [ \$(rec trial) = \$C ] && area 1 && $M set-ok $W/m \$C \$($M get $W/m trial_rec) && [ -z \"\$(find $W/m -name '*.new')\" ] && [ \$(ls $W/m/glassine/sets | wc -l) -le 3 ]; r=\$?; unarea; [ \$r = 0 ]"
$B cancel >/dev/null 2>&1

# --- hibernation ---------------------------------------------------------------------------
hib() { GLASSINE_BOARD_CONF=$W/board.conf GLASSINE_PROC_CMDLINE=$W/cmdline GLASSINE_DEPLOY_LIB=/p/lib/glassine-state.sh GLASSINE_ROOT_LIB=/p/lib/glassine-root.sh sh /p/sbin/glassine-hibernate check; }
cp $W/cmdline $W/cmdline.keep
boot $SET1 glassine.boot=PARTUUID=$ID2
ok "hibernate on a start from the second partition: refused" "! hib 2>$W/err && grep -q 'second boot partition' $W/err"
boot $SET1 glassine.boot=PARTUUID=$ID1
ok "hibernate with glassine.boot= naming the first: not refused for that" "! hib 2>$W/err && ! grep -q 'second boot partition' $W/err"
cp $W/cmdline.keep $W/cmdline

# --- room: two sets fit, not three --------------------------------------------------------
# sets of about 14 MiB in a 40 MiB area
mkrel 7.3.0-x 14000; mkrel 7.4.0-y 14000; mkrel 7.5.0-z 14000; mkrel 9.0.0-huge 30000
boot $C1
# X becomes the default, the current set C1 the previous one
take() { $B install $1 --initramfs c1@1 >/dev/null 2>$W/err && $B reboot-test 2>>$W/err && _c=$(kv candidate_img) && next 1 request= started=$_c started_why=request && boot $_c && gs_update $K tries=0 requested= && rm -f $W/tmp/glassine-bootimg.requested && $B promote 2>>$W/err; }
ok "two large sets: default and previous" "take 7.3.0-x && take 7.4.0-y && [ \$(rec previous) != '' ]"
DEF=$(rec default) PREV=$(rec previous)
ok "a third that doesn't fit even alone: the previous set and the record stay" "! $B install 9.0.0-huge --initramfs c1@1 >/dev/null 2>$W/err && grep -q 'KiB free, set .* needs' $W/err && [ \$(rec default) = $DEF ] && [ \$(rec previous) = $PREV ] && area 1 && [ -d $W/m/glassine/sets/$PREV ]; r=\$?; unarea; [ \$r = 0 ] && no_loops"
ok "a cut between taking the previous out and removing its files: the next install sweeps them" "! GLASSINE_BI_AFTER_SETFILE='kill -KILL \$\$' $B install 7.5.0-z --initramfs c1@1 >/dev/null 2>$W/err; umount $W/run/boot-partition 2>/dev/null; next 1 >/dev/null; rm -rf $SYS/state/.lock.d; [ \$(rec default) = $DEF ] && [ -z \"\$(rec previous)\" ] && no_loops"
ok "install: a third set takes the previous one's place, the default untouched" "$B install 7.5.0-z --initramfs c1@1 >/dev/null 2>$W/err && C3=\$(kv candidate_img) && [ \$(rec default) = $DEF ] && [ \$(rec trial) = \$C3 ] && [ -z \"\$(rec previous)\" ] && area 1 && $M set-ok $W/m $DEF \$($M get $W/m default_rec) && [ \$(ls $W/m/glassine/sets | wc -l) = 2 ] && ! ls -d $W/m/glassine/sets/$PREV >/dev/null 2>&1; r=\$?; unarea; [ \$r = 0 ] && no_loops"
ok "rollback with a candidate and a full area: the trial makes room, the previous set is the default" "$B rollback >/dev/null 2>$W/err && [ \$(rec default) = $PREV ] && [ \$(rec previous) = $DEF ] && [ -z \"\$(rec trial)\" ] && no_loops"

# --- a start from the second partition ------------------------------------------------------
$MK PARTUUID=$ID2 $a --force 2>/dev/null; SET2=$(area_get 2 default)
next 2 unmarked=1 started=$SET2 started_why=default
boot $SET2 glassine.boot=PARTUUID=$ID2
H1=$(dd if=$P1 bs=1M iflag=direct 2>/dev/null | sha256sum)
ok "a start from the second partition: the healthy mark goes to its area, the first untouched" "sh /p/sbin/glassine-loader-mark healthy 2>$W/err && [ \$(area_get 2 unmarked) = 0 ] && [ \"\$(dd if=$P1 bs=1M iflag=direct 2>/dev/null | sha256sum)\" = \"$H1\" ] && no_loops"
ok "kernel changes on such a start: refused" "! $B install 7.1.0-b --initramfs c1@1 2>$W/err && grep -q 'second boot partition' $W/err"
boot $SET2 glassine.boot=PARTUUID=$SU
ok "glassine.boot= naming the system partition: nothing written" "! sh /p/sbin/glassine-loader-mark healthy 2>$W/err && grep -q 'not a boot partition' $W/err && no_loops"
boot $SET1

# --- the splash store ---------------------------------------------------------------------
ok "splash store on the area: has-store, override --leave, --remove" "sh /p/sbin/glassine-splash-store has-store 2>$W/err && sh /p/sbin/glassine-splash-store override --leave 2>>$W/err && area 1 && [ -s $W/m/glassine/splash/override.gspl ]; r=\$?; unarea; [ \$r = 0 ] && sh /p/sbin/glassine-splash-store override --remove 2>>$W/err && no_loops"
ok "a writer holding the partition: the mark waits, then says so" "flock $P1 sleep 13 & sleep 1; ! sh /p/sbin/glassine-loader-mark healthy 2>$W/err && grep -q 'locked by another writer' $W/err; r=\$?; wait; [ \$r = 0 ] && no_loops"

# --- the recovery image ---------------------------------------------------------------------
. /p/test/bootarea/recovery.sh

# --- the default start picture --------------------------------------------------------------
python3 - $W/pic.gspl <<'X'
import struct, sys, zlib
w, h = 1072, 1448
p = bytes(range(256)) * (w * h // 256) + bytes(w * h % 256)
head = b'GLSPLASH' + struct.pack('<HHIIIIIIHHQI', 2, 0, w, h, w, h, 3, 0xffffff, 0, 0, len(p), zlib.crc32(p))
assert len(head) == 52
open(sys.argv[1], 'wb').write(head + struct.pack('<I', zlib.crc32(head)) + bytes(8) + p)
X
{ head -c 5000 $W/pic.gspl; printf X; tail -c +5002 $W/pic.gspl; } > $W/pic.bad
a="--set 7.0.0-a --dtb $DA --initramfs c1@1 --force"
sync; H0=$(sha $W/disk.img)
ok "splash: a damaged picture, a missing file: refused, nothing written" "! $MK PARTUUID=$ID2 $a --splash $W/pic.bad 2>$W/err && grep -q 'CRC' $W/err && ! $MK PARTUUID=$ID2 $a --splash $W/none 2>$W/err && sync && [ \$(sha $W/disk.img) = $H0 ] && no_loops"
ok "splash: made with a picture and key_wait=0: read back, both in place" "$MK PARTUUID=$ID2 $a --splash $W/pic.gspl --key key_wait=0 >/dev/null 2>$W/err && area 2 && cmp -s $W/m/glassine/splash/default.gspl $W/pic.gspl && [ \"\$($M get $W/m key_wait)\" = 0 ]; r=\$?; unarea; [ \$r = 0 ] && no_loops"
ok "splash: a write that doesn't read back: said, no loader record" "! GLASSINE_BI_AFTER_SETFILE='case \$1 in *default.gspl*) printf X | dd of=\$1 bs=1 seek=900 conv=notrunc 2>/dev/null ;; esac' $MK PARTUUID=$ID2 $a --splash $W/pic.gspl 2>$W/err && grep -q 'no loader record written' $W/err && area 2 && [ ! -e $W/m/glassine/loader.a ] && [ ! -e $W/m/glassine/loader.b ]; r=\$?; unarea; [ \$r = 0 ] && no_loops"

echo "$fails failed"
[ $fails = 0 ]
