#!/bin/sh
set -u
S=/stub; mkdir -p $S
for c in mount umount mknod watchdog telnetd httpd udhcpd ifconfig switch_root e2fsck killall dmesg sleep; do
    printf '#!/bin/sh\necho "%s $*" >> /calls\n' $c > $S/$c
done
for c in reboot poweroff; do printf '#!/bin/sh\necho "%s $*" >> /calls\nkill -9 $PPID\n' $c > $S/$c; done
chmod +x $S/*
fails=0
ok() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi; }
EX=/m/conf/board.conf.example
ADDR=$(sed -n 's/^DEVMODE_ADDR=//p' $EX)
run() {     # run NAME CMDLINE [BOARD]: the init with that cmdline + board; its calls in /calls
    rm -rf /www /tmp/hk-* /dev/kmsg; : > /calls; : > /kmsg.$1
    mkfifo /dev/kmsg                    # each log line opens + truncates it: a reader appends
    # read-write: the reader is a writer too, so it never sees EOF between log
    # lines (a reader that closed in between made a log line SIGPIPE the init)
    cat 0<>/dev/kmsg >> /kmsg.$1 & r=$!
    echo "$2" > /cmdline
    PATH=$S:/usr/sbin:/usr/bin:/sbin:/bin GLASSINE_INIT_CMDLINE=/cmdline GLASSINE_INIT_BOARD=${3:-$EX} \
        GLASSINE_INIT_HOOKS=/hooks timeout 20 sh /m/initramfs/init >/dev/null 2>&1
    kill $r 2>/dev/null; wait $r 2>/dev/null
    cp /calls /calls.$1
    ls /www/cgi-bin > /eps.$1 2>/dev/null
    for f in sourced waited pre; do [ -e /tmp/hk-$f ] && echo $f; done > /hk.$1
}
listens() { grep -qE '^(telnetd|httpd|udhcpd) ' /calls.$1; }
mkdir -p /hooks

# --- developer mode, the example board ---
run test-off "panic=5 rdinit=/init glassine.return=3"
ok "test role, devmode off: no telnetd/httpd/udhcpd" "! listens test-off"
ok "test role, devmode off: default boot tried" "grep -q 'default: preparing' /kmsg.test-off"
ok "test role, devmode off: back to the default slot (reboot)" "grep -q '^reboot -f' /calls.test-off"
ok "test role, devmode off: logs devmode 0" "grep -q 'devmode 0' /kmsg.test-off"

run daily-off "panic=5 rdinit=/init glassine.return=3 _kip_initramfs"
ok "default role, devmode off: no listeners" "! listens daily-off"
ok "default role, devmode off: failed default boot powers off (no loop)" "grep -q '^poweroff -f' /calls.daily-off && ! grep -q '^reboot' /calls.daily-off"
ok "progress lines are kernel level 6 (off a quiet console at loglevel 3 and below)" "grep -q '^<6>glassine-boot: role' /kmsg.daily-off && ! grep -q '^<3>' /kmsg.daily-off"
ok "the failed default boot is level 0 (on the console whatever the command line says)" "grep -q '^<0>glassine-boot: default boot FAILED' /kmsg.daily-off"
run quiet-off "panic=10 quiet loglevel=1 rdinit=/init glassine.return=3 _kip_initramfs"
ok "a quiet command line: the start goes the same way (failed default boot powers off)" "grep -q '^poweroff -f' /calls.quiet-off && grep -q '^<0>glassine-boot: default boot FAILED' /kmsg.quiet-off"

run img-off "panic=5 rdinit=/init glassine.return=3 glassine.img=0123456789abcdef"
ok "staged-image ID, not staged, devmode off: no listeners" "! listens img-off"

for v in 0 1 yes tcp; do
    run "dev-$v" "panic=5 rdinit=/init glassine.return=3 glassine.devmode=$v"
    ok "glassine.devmode=$v: off, no listeners" "! listens dev-$v && grep -q 'devmode 0' /kmsg.dev-$v"
done

run test-on "panic=5 rdinit=/init glassine.return=3 glassine.devmode=usb"
ok "test role, devmode on: telnetd + httpd on the board address" "grep -qx 'telnetd -b $ADDR:23 -l /bin/sh' /calls.test-on && grep -qx 'httpd -p $ADDR:80 -h /www' /calls.test-on"
ok "test role, devmode on: standard endpoints" "for e in dmesg status prev run stay back default; do grep -qx \$e /eps.test-on || exit 1; done"
ok "test role, devmode on: no default boot by itself (waits for the host)" "! grep -q 'default: preparing' /kmsg.test-on"
ok "test role, devmode on: auto-return after glassine.return" "grep -q '^reboot -f' /calls.test-on"

run daily-on "panic=5 rdinit=/init glassine.return=3 glassine.devmode=usb _kip_initramfs"
ok "default role, devmode on: failed default boot stays reachable" "grep -q '^telnetd ' /calls.daily-on && ! grep -q '^poweroff' /calls.daily-on"

# --- hooks ---
cat > /hooks/10-a.sh <<'EOF2'
touch /tmp/hk-sourced
hk_ep() { glassine_endpoint marker 'echo hook'; }
hk_wait() { touch /tmp/hk-waited; }
hk_pre() { touch /tmp/hk-pre; }
glassine_hook endpoints hk_ep
glassine_hook wait hk_wait
glassine_hook pre-switch-root hk_pre
glassine_hook no-such-stage hk_ep
EOF2
cat > /hooks/20-b.sh <<'EOF2'
hk_ep2() { glassine_endpoint marker2 'echo hook2'; }
glassine_hook endpoints hk_ep2
EOF2
echo 'touch /tmp/hk-wrongname' > /hooks/30-not-a-hook.txt
for c in "panic=5 rdinit=/init glassine.return=3" "panic=5 rdinit=/init glassine.return=3 _kip_initramfs" \
         "panic=5 rdinit=/init glassine.return=3 glassine.devmode=yes"; do
    n=hk-off-$(echo "$c" | cksum | cut -c1-6)
    run "$n" "$c"
    ok "hooks present, devmode off ($c): never sourced, no hook endpoint" "[ ! -s /hk.$n ] && ! grep -q 'hook:' /kmsg.$n && ! grep -qx marker /eps.$n"
done
run hk-on "panic=5 rdinit=/init glassine.return=3 glassine.devmode=usb"
ok "devmode on: hooks sourced in name order" "grep -q sourced /hk.hk-on && [ \"\$(grep -o 'hook: /hooks/[^ ]*' /kmsg.hk-on | head -2 | tr '\n' ' ')\" = 'hook: /hooks/10-a.sh hook: /hooks/20-b.sh ' ]"
ok "devmode on: two hooks on one stage both run" "grep -qx marker /eps.hk-on && grep -qx marker2 /eps.hk-on && grep -qx dmesg /eps.hk-on"
ok "devmode on: the wait stage runs while waiting for the host" "grep -q waited /hk.hk-on"
ok "devmode on: an unknown stage is logged, not fatal" "grep -q 'unknown stage no-such-stage' /kmsg.hk-on && grep -q '^telnetd ' /calls.hk-on"
ok "devmode on: only *.sh files are hooks" "[ ! -e /tmp/hk-wrongname ]"
rm -f /hooks/*
run hk-none "panic=5 rdinit=/init glassine.return=3 glassine.devmode=usb"
ok "devmode on, no hooks: services start, nothing sourced" "grep -q '^telnetd ' /calls.hk-none && ! grep -q 'hook:' /kmsg.hk-none"

# --- another board ---
cat > /other.conf <<'EOF2'
ROOT_PART=rootfs
ROOT_FSTYPE=btrfs
DEFAULT_ROLE_MATCH='glassine\.slot=a'
DEVMODE_ADDR=10.0.5.1
DEVMODE_NETMASK=255.255.0.0
USB_VENDOR=0x1234
EOF2
run o-default "panic=5 rdinit=/init glassine.return=3 glassine.slot=a" /other.conf
ok "other board: its role word = default role" "grep -q 'role: default' /kmsg.o-default"
ok "other board: looks for its own root partition" "grep -q 'root partition rootfs not found' /kmsg.o-default"
run o-test "panic=5 rdinit=/init glassine.return=3 _kip_initramfs" /other.conf
ok "other board: another board's role word = test role" "grep -q 'role: test' /kmsg.o-test"
run o-dev "panic=5 rdinit=/init glassine.return=3 glassine.devmode=usb" /other.conf
ok "other board, devmode on: its address" "grep -qx 'telnetd -b 10.0.5.1:23 -l /bin/sh' /calls.o-dev && grep -qx 'httpd -p 10.0.5.1:80 -h /www' /calls.o-dev"
ok "other board, devmode on: no DHCP range = no udhcpd" "! grep -q '^udhcpd' /calls.o-dev"
printf 'ROOT_PART=rootfs\n' > /nodev.conf
run o-noaddr "panic=5 rdinit=/init glassine.return=3 glassine.devmode=usb" /nodev.conf
ok "board without DEVMODE_ADDR: devmode refused, no listeners" "! listens o-noaddr && grep -q 'no DEVMODE_ADDR' /kmsg.o-noaddr"

# --- the deployments layout ---
printf 'ROOT_PART=rootfs\nROOT_FSTYPE=btrfs\nROOT_LAYOUT=deployments\nUSERDATA_PART=userdata\n' > /dep.conf
run dep-nolib "panic=5 rdinit=/init glassine.return=3 _kip_initramfs" /dep.conf
ok "deployments layout, no library: said, no root" "grep -q 'has no glassine-root.sh' /kmsg.dep-nolib && grep -q 'none configured' /kmsg.dep-nolib"
export GLASSINE_INIT_LIB=/m/lib
run dep "panic=5 rdinit=/init glassine.return=3 _kip_initramfs" /dep.conf
ok "deployments layout: library sourced, looks for its root partition" "! grep -q 'glassine-root.sh' /kmsg.dep && grep -q 'root partition rootfs not found' /kmsg.dep"
run dep-img "panic=5 rdinit=/init glassine.return=3 glassine.test glassine.img=0123456789abcdef" /dep.conf
ok "deployments layout, glassine.img= with no root partition found: no kernel trial, no plain-layout peek" "grep -q 'image 0123456789abcdef: no kernel trial' /kmsg.dep-img && ! grep -q 'staged by glassine-bootimg\\|not staged' /kmsg.dep-img"
# the partitions by their identity (glassine.system=, glassine.userdata=: a PC) or by
# their GPT name (no key: the Note Air), in a sysfs stand-in
SB=/sysblock; mkdir -p $SB/vda1 $SB/vda2 $SB/vda3 $SB/vdb1
printf 'MAJOR=254\nDEVNAME=vda1\nPARTN=1\nPARTNAME=rootfs\nPARTUUID=11111111-1111-4111-8111-111111111111\n' > $SB/vda1/uevent
printf 'MAJOR=254\nDEVNAME=vda2\nPARTN=2\nPARTNAME=pc-system\nPARTUUID=0f3e26a1-5c7b-4a55-9b8d-2c4f6e8a1b3d\n' > $SB/vda2/uevent
printf 'MAJOR=254\nDEVNAME=vda3\nPARTN=3\nPARTNAME=pc-data\nPARTUUID=6d1a5e2b-8c4f-4b3a-a9e7-1f2d3c4b5a69\n' > $SB/vda3/uevent
printf 'MAJOR=254\nDEVNAME=vdb1\nPARTN=1\nPARTNAME=other\nPARTUUID=22222222-2222-4222-8222-222222222222\n' > $SB/vdb1/uevent
export GLASSINE_INIT_SYSBLOCK=$SB
SU=0f3e26a1-5c7b-4a55-9b8d-2c4f6e8a1b3d UU=6d1a5e2b-8c4f-4b3a-a9e7-1f2d3c4b5a69
run key-ok "panic=5 rdinit=/init glassine.system=PARTUUID=$SU glassine.userdata=PARTUUID=$UU" /dep.conf
ok "glassine.system=PARTUUID=: the partition with that identity, whatever its name" "grep -q \"root partition glassine.system=PARTUUID=$SU is /dev/vda2\" /kmsg.key-ok"
ok "glassine.userdata=PARTUUID=: found too (not reported missing)" "! grep -q 'userdata .* not found' /kmsg.key-ok"
run key-upper "panic=5 rdinit=/init glassine.system=PARTUUID=$(echo $SU | tr a-f A-F)" /dep.conf
ok "an identity in upper case: compared in lower case" "grep -q 'is /dev/vda2' /kmsg.key-upper"
run key-none "panic=5 rdinit=/init glassine.system=PARTUUID=33333333-3333-4333-8333-333333333333" /dep.conf
ok "an identity no partition has: not found, the partition with the board's name (rootfs) not taken" "grep -q 'root partition glassine.system=PARTUUID=33333333-3333-4333-8333-333333333333 not found' /kmsg.key-none && ! grep -q 'is /dev/vda1' /kmsg.key-none"
run key-bad "panic=5 rdinit=/init glassine.system=LABEL=rootfs" /dep.conf
ok "a key that isn't PARTUUID=<uuid>: no partition taken, no fallback to the name" "grep -q 'glassine.system=LABEL=rootfs is not PARTUUID=<uuid>: no partition taken' /kmsg.key-bad && ! grep -q 'is /dev/vda1' /kmsg.key-bad"
run key-short "panic=5 rdinit=/init glassine.system=PARTUUID=0f3e26a1" /dep.conf
ok "a PARTUUID that isn't a whole identity (a prefix): refused" "grep -q 'is not PARTUUID=<uuid>' /kmsg.key-short && ! grep -q 'is /dev/vda2' /kmsg.key-short"
run key-twice "panic=5 rdinit=/init glassine.system=PARTUUID=$SU glassine.system=PARTUUID=$SU" /dep.conf
ok "a key given twice: no partition taken" "grep -q 'glassine.system= is given more than once' /kmsg.key-twice && ! grep -q 'is /dev/' /kmsg.key-twice"
run key-word "panic=5 rdinit=/init xglassine.system=PARTUUID=$SU" /dep.conf
ok "a key matched as a whole word only: xglassine.system= is no key, the board's name is taken" "grep -q 'root partition rootfs is /dev/vda1' /kmsg.key-word"
run key-noud "panic=5 rdinit=/init glassine.system=PARTUUID=$SU glassine.userdata=PARTUUID=44444444-4444-4444-8444-444444444444" /dep.conf
ok "a userdata identity no partition has: userdata not found (no fallback to the name)" "grep -q 'userdata glassine.userdata=PARTUUID=44444444-4444-4444-8444-444444444444 not found' /kmsg.key-noud"
cp $SB/vda2/uevent $SB/vdb1/uevent; sed -i 's/vda2/vdb1/' $SB/vdb1/uevent
run key-clone "panic=5 rdinit=/init glassine.system=PARTUUID=$SU" /dep.conf
ok "two partitions carry the identity (a cloned disk): none taken" "grep -q 'PARTUUID=$SU: 2 partitions carry it: none taken' /kmsg.key-clone && ! grep -q 'is /dev/' /kmsg.key-clone"
run name "panic=5 rdinit=/init" /dep.conf
ok "no key: the partition by the board's name (the Note Air)" "grep -q 'root partition rootfs is /dev/vda1' /kmsg.name"
printf 'ROOT_PART=pc-system\nROOT_FSTYPE=btrfs\nUSERDATA_PART=pc-data\n' > /plain.conf
run key-plain "panic=5 rdinit=/init glassine.system=PARTUUID=22222222-2222-4222-8222-222222222222" /plain.conf
ok "the plain layout: the keys are not read, the board's name is" "grep -q 'root partition pc-system is /dev/vda2' /kmsg.key-plain"
run once-bad "panic=5 rdinit=/init glassine.deploy.once=../d1" /dep.conf
ok "glassine.deploy.once= that isn't a deployment id: dropped, said" "grep -q 'glassine.deploy.once=../d1 is not a deployment id: no deployment request' /kmsg.once-bad"
run once-twice "panic=5 rdinit=/init glassine.deploy.once=d1 glassine.deploy.once=d2" /dep.conf
ok "glassine.deploy.once= given twice: no request" "grep -q 'glassine.deploy.once= is given more than once' /kmsg.once-twice"
# a kernel whose uevent has no PARTUUID= (6.12): the identity read from the disk's GPT
apk add -q sgdisk >/dev/null 2>&1
GU=5a0c3e7d-1b2f-4c6a-8d9e-0f1a2b3c4d5e
SB2=/sysblock2; mkdir -p $SB2/devices/vdz/queue $SB2/devices/vdz/vdz1 /devdir
head -c 4194304 /dev/zero > /devdir/vdz
sgdisk -o -n 1:2048:+1M -c 1:pc-system -u "1:$(echo $GU | tr a-f A-F)" /devdir/vdz >/dev/null
printf 'MAJOR=254\nDEVNAME=vdz\nDEVTYPE=disk\n' > $SB2/devices/vdz/uevent; echo 512 > $SB2/devices/vdz/queue/logical_block_size
printf 'MAJOR=254\nDEVNAME=vdz1\nDEVTYPE=partition\nPARTN=1\nPARTNAME=pc-system\n' > $SB2/devices/vdz/vdz1/uevent; echo 2048 > $SB2/devices/vdz/vdz1/start
ln -s devices/vdz/vdz1 $SB2/vdz1; ln -s devices/vdz $SB2/vdz
export GLASSINE_INIT_SYSBLOCK=$SB2 GLASSINE_INIT_DEVDIR=/devdir
run gpt "panic=5 rdinit=/init glassine.system=PARTUUID=$GU" /dep.conf
ok "no PARTUUID= in the uevent: the identity read from the disk's GPT entry" "grep -q 'root partition glassine.system=PARTUUID=$GU is /dev/vdz1' /kmsg.gpt"
echo 4096 > $SB2/devices/vdz/vdz1/start
run gpt-start "panic=5 rdinit=/init glassine.system=PARTUUID=$GU" /dep.conf
ok "the GPT entry's first block isn't the partition's start: not taken" "grep -q 'PARTUUID=$GU not found' /kmsg.gpt-start"
# the start menu's deployment pick through the loader record (BOOT_FORM=raw, a parent
# that passes no command line): deploy_once taken, cleared first, for one start only
apk add -q python3 >/dev/null 2>&1
RM="python3 /m/test/bootraw/raw_model.py"
SB3=/sysblock3; mkdir -p $SB3/bp /devdir3
printf 'MAJOR=179\nDEVNAME=bp\nPARTN=52\nPARTNAME=glassine-boot\n' > $SB3/bp/uevent
# the root partition (found: the record is read once it is; no btrfs, so no root after)
mkdir -p $SB3/rf; printf 'MAJOR=179\nDEVNAME=rf\nPARTN=50\nPARTNAME=rootfs\n' > $SB3/rf/uevent; : > /devdir3/rf
truncate -s 16777216 /devdir3/bp; GLASSINE_BI_LIB=/m/lib GLASSINE_BI_TMP=/tmp sh /m/sbin/glassine-boot-raw init /devdir3/bp
$RM seed /devdir3/bp /m/test/bootpart/golden/loader.a /m/test/bootpart/golden/loader.b
$RM next /devdir3/bp deploy_once=20261115-102217 zz_unknown=keep
{ cat /dep.conf; echo BOOT_FORM=raw; } > /raw.conf
export GLASSINE_INIT_SYSBLOCK=$SB3 GLASSINE_INIT_DEVDIR=/devdir3
rrec() { $RM item /devdir3/bp record | sed -n "s/^$1=//p"; }
run raw-once "panic=5 rdinit=/init glassine.return=3 _kip_initramfs" /raw.conf
ok "raw: the record's deploy_once taken for this start, cleared in the record first, every other key kept" "grep -q 'deployment request 20261115-102217 from the loader record (deploy_once, cleared): for this start only' /kmsg.raw-once && [ -z \"\$(rrec deploy_once)\" ] && [ \"\$(rrec zz_unknown)\" = keep ]"
run raw-once-2 "panic=5 rdinit=/init glassine.return=3 _kip_initramfs" /raw.conf
ok "raw: the next start finds none: no request (the ordinary pick)" "! grep -q 'deployment request' /kmsg.raw-once-2 && ! grep -q 'loader record:' /kmsg.raw-once-2"
$RM next /devdir3/bp deploy_once=d9
run raw-cmdline "panic=5 rdinit=/init glassine.return=3 _kip_initramfs glassine.deploy.once=d1" /raw.conf
ok "raw: a request on the command line wins; the record's left for a later start" "! grep -q 'from the loader record' /kmsg.raw-cmdline && [ \"\$(rrec deploy_once)\" = d9 ]"
run raw-test "panic=5 rdinit=/init glassine.return=3 glassine.test" /raw.conf
ok "raw: the test role never takes it" "! grep -q 'from the loader record' /kmsg.raw-test && [ \"\$(rrec deploy_once)\" = d9 ]"
$RM next /devdir3/bp deploy_once=../d1
run raw-bad "panic=5 rdinit=/init glassine.return=3 _kip_initramfs" /raw.conf
ok "raw: a deploy_once that is no deployment id: cleared, not taken" "grep -q 'is not a deployment id: cleared' /kmsg.raw-bad && [ -z \"\$(rrec deploy_once)\" ]"
$RM next /devdir3/bp deploy_once=d9
# every slot write reads back other bytes (a byte flipped after it)
export GLASSINE_BI_TEST=1 GLASSINE_BI_AFTER_PUT='case $2 in 65536|81920) printf Z | dd of="$1" bs=1 seek=$(($2 + 64)) conv=notrunc 2>/dev/null ;; esac; :'
run raw-ro "panic=5 rdinit=/init glassine.return=3 _kip_initramfs" /raw.conf
unset GLASSINE_BI_TEST GLASSINE_BI_AFTER_PUT
ok "raw: a record that can't be written: deploy_once not taken (it would repeat)" "grep -q \"deploy_once=d9 in the loader record can't be cleared\" /kmsg.raw-ro && ! grep -q 'deployment request d9' /kmsg.raw-ro"
# --- a partition table with no names (specs/016): the board names its partitions
# by identity, the MBR form; from the uevent, or from the disk's MBR (6.12)
export GLASSINE_INIT_LIB=/m/lib
apk add -q sfdisk >/dev/null 2>&1
MS=5a0c3e7d
SB4=/sysblock4; mkdir -p $SB4/devices/mmc/queue /devdir4
truncate -s 64M /devdir4/mmc
printf 'label: dos\nlabel-id: 0x%s\nstart=38912, size=8192\nstart=47104, size=8192\nstart=55296, size=16384\nstart=71680, size=16384\n' $MS | sfdisk -q /devdir4/mmc >/dev/null
printf 'DEVNAME=mmc\n' > $SB4/devices/mmc/uevent; echo 512 > $SB4/devices/mmc/queue/logical_block_size; ln -s devices/mmc $SB4/mmc
mbr() {     # mbr [uevent]: the four partitions, with PARTUUID= in the uevent or not
    n=1
    for st in 38912 47104 55296 71680; do
        mkdir -p $SB4/devices/mmc/mmcp$n
        { printf 'DEVNAME=mmcp%s\nPARTN=%s\n' $n $n; [ -z "$1" ] || echo "PARTUUID=$MS-0$n"; } > $SB4/devices/mmc/mmcp$n/uevent
        echo $st > $SB4/devices/mmc/mmcp$n/start; ln -sfn devices/mmc/mmcp$n $SB4/mmcp$n; n=$((n + 1))
    done
}
printf 'ROOT_PART=PARTUUID=%s-03\nROOT_FSTYPE=btrfs\nROOT_LAYOUT=deployments\nUSERDATA_PART=PARTUUID=%s-04\n' $MS $MS > /mbr.conf
export GLASSINE_INIT_SYSBLOCK=$SB4 GLASSINE_INIT_DEVDIR=/devdir4
for how in uevent table; do
    if [ $how = uevent ]; then mbr y; else mbr ''; fi
    run mbr-$how "panic=10 rdinit=/init" /mbr.conf
    ok "MBR ($how): the board's ROOT_PART=PARTUUID= and USERDATA_PART= found" "grep -q 'root partition PARTUUID=$MS-03 is /dev/mmcp3' /kmsg.mbr-$how && ! grep -q 'userdata .* not found' /kmsg.mbr-$how"
    run mbr-key-$how "panic=10 rdinit=/init glassine.system=PARTUUID=$MS-01" /mbr.conf
    ok "MBR ($how): glassine.system= in the MBR form" "grep -q 'root partition glassine.system=PARTUUID=$MS-01 is /dev/mmcp1' /kmsg.mbr-key-$how"
done
mbr y
sed 's/-03/-07/; s/-04/-08/' /mbr.conf > /mbr-none.conf
run mbr-none "panic=10 rdinit=/init" /mbr-none.conf
ok "MBR: an identity no partition has: none taken, powers off" "grep -q 'root partition PARTUUID=$MS-07 not found' /kmsg.mbr-none && ! grep -q 'is /dev/' /kmsg.mbr-none && grep -q '^poweroff -f' /calls.mbr-none"
sed "s/^ROOT_PART=.*/ROOT_PART=PARTUUID=$MS/" /mbr.conf > /mbr-bad.conf
run mbr-bad "panic=10 rdinit=/init" /mbr-bad.conf
ok "MBR: an identity that isn't whole (the disk signature alone): refused" "grep -q 'PARTUUID=$MS is not a whole partition identity: no partition taken' /kmsg.mbr-bad && ! grep -q 'is /dev/' /kmsg.mbr-bad"
printf 'DEVNAME=mmcp9\nPARTN=3\nPARTUUID=%s-03\n' $MS > /tmp/u9; mkdir -p $SB4/devices/mmc/mmcp9; cp /tmp/u9 $SB4/devices/mmc/mmcp9/uevent; ln -s devices/mmc/mmcp9 $SB4/mmcp9
run mbr-two "panic=10 rdinit=/init" /mbr.conf
ok "MBR: two partitions carry it: none taken" "grep -q '2 partitions carry it: none taken' /kmsg.mbr-two && ! grep -q 'is /dev/' /kmsg.mbr-two"
rm -r $SB4/mmcp9 $SB4/devices/mmc/mmcp9

# a kernel trial on a board whose bootloader marks neither slot: a start that fails
# restarts (the old default starts again) instead of staying off. The system
# partition's state is what the (stubbed) look-only mount would show.
P=/run/glassine-root/peek; mkdir -p $P/state; echo version=1 > $P/state/format
IMG=0123456789abcdef
printf 'current=1\ncandidate=2\ncandidate_img=%s\ntries=1\n' $IMG > $P/state/kernel
{ cat /mbr.conf; echo HANDOFF=bootpart-test; echo "DEFAULT_ROLE_MATCH=''"; } > /trial.conf
run trial "panic=10 rdinit=/init glassine.img=$IMG" /trial.conf
ok "no roles: a failed kernel trial restarts" "grep -q 'the kernel candidate.s trial' /kmsg.trial && grep -q 'the kernel trial FAILED before switch_root' /kmsg.trial && grep -q '^reboot -f' /calls.trial && ! grep -q '^poweroff' /calls.trial"
run trial-not "panic=10 rdinit=/init glassine.img=fedcba9876543210" /trial.conf
ok "no roles: a failed start that is no trial powers off as before (no loop)" "grep -q '^poweroff -f' /calls.trial-not && ! grep -q '^reboot' /calls.trial-not"
{ cat /mbr.conf; echo HANDOFF=uefi; echo "DEFAULT_ROLE_MATCH=''"; } > /trial-uefi.conf
run trial-uefi "panic=10 rdinit=/init glassine.img=$IMG" /trial-uefi.conf
ok "a PC (uefi, no BOOT_OFFSET): as before (powers off)" "grep -q '^poweroff -f' /calls.trial-uefi && ! grep -q '^reboot' /calls.trial-uefi"
# uefi behind a base layer: the loader took the trial's request out of its record
{ cat /mbr.conf; echo HANDOFF=uefi; echo BOOT_OFFSET=8388608; echo "DEFAULT_ROLE_MATCH=''"; } > /trial-area.conf
run trial-area "panic=10 rdinit=/init glassine.img=$IMG" /trial-area.conf
ok "uefi behind a base layer: a failed kernel trial restarts" "grep -q 'the kernel trial FAILED before switch_root' /kmsg.trial-area && grep -q '^reboot -f' /calls.trial-area && ! grep -q '^poweroff' /calls.trial-area"
run trial-area-not "panic=10 rdinit=/init glassine.img=fedcba9876543210" /trial-area.conf
ok "uefi behind a base layer: a failed start that is no trial powers off" "grep -q '^poweroff -f' /calls.trial-area-not && ! grep -q '^reboot' /calls.trial-area-not"
rm -rf /run/glassine-root
unset GLASSINE_INIT_SYSBLOCK GLASSINE_INIT_LIB GLASSINE_INIT_DEVDIR

# --- boot modules (an archive appended for this kernel, for another, none) ---
cat > $S/uname <<'EOF2'
#!/bin/sh
[ "$1" = -r ] && { echo 9.9.9-test; exit 0; }
exec /bin/uname "$@"
EOF2
cat > $S/insmod <<'EOF2'
#!/bin/sh
echo "insmod $*" >> /calls
case $1 in */bad.ko) echo "insmod: can't insert '$1': invalid module format" >&2; exit 1 ;;
*/loaded.ko) echo "insmod: can't insert '$1': File exists" >&2; exit 1 ;; esac
EOF2
chmod +x $S/uname $S/insmod
mkdir -p /ml/modules/9.9.9-test
printf 'crc\nbad\nbtrfs\nloaded\nnvme\n' > /ml/modules/9.9.9-test/load
export GLASSINE_INIT_LIB=/ml
run mod "panic=5 rdinit=/init glassine.return=3" /other.conf
ok "boot modules: loaded in the archive's order, before the root partition is looked for" "[ \"\$(sed -n 's|^insmod /ml/modules/9.9.9-test/||p' /calls.mod | tr '\\n' ' ')\" = 'crc.ko bad.ko btrfs.ko loaded.ko nvme.ko ' ] && [ \"\$(grep -n 'boot modules:' /kmsg.mod | cut -d: -f1)\" -lt \"\$(grep -n 'root partition rootfs not found' /kmsg.mod | cut -d: -f1)\" ]"
ok "boot modules: a failure logged by name, an already loaded one counted, the boot goes on" "grep -q 'boot modules: 4 of 5 loaded, failed: bad' /kmsg.mod && grep -q 'root partition rootfs not found' /kmsg.mod"
mv /ml/modules/9.9.9-test /ml/modules/1.0.0-other
run mod-other "panic=5 rdinit=/init glassine.return=3" /other.conf
ok "boot modules for another release: none loaded, said" "! grep -q '^insmod' /calls.mod-other && grep -q 'boot modules: the archive is for 1.0.0-other and this kernel is 9.9.9-test: none loaded' /kmsg.mod-other"
rm -rf /ml/modules
run mod-none "panic=5 rdinit=/init glassine.return=3" /other.conf
ok "no boot modules (a kernel with its drivers built in): no step, nothing logged" "! grep -q '^insmod' /calls.mod-none && ! grep -q 'boot modules' /kmsg.mod-none"
unset GLASSINE_INIT_LIB
rm -f $S/uname $S/insmod

# --- the watchdogs (lib/glassine-watchdog.sh) ---
run wd-default "panic=5 rdinit=/init glassine.return=3"
ok "watchdogs, no library: the old /dev/watchdog step (none here: said)" "grep -q 'no /dev/watchdog' /kmsg.wd-default"
mkdir -p /wl && cp /m/lib/glassine-watchdog.sh /wl/ && : > /tmp/wd0 && : > /tmp/wd1
{ cat $EX; echo 'WATCHDOGS="/tmp/wd1:60 /tmp/wd0 /tmp/none:5 /tmp/wd0:x"'; } > /wd.conf
export GLASSINE_INIT_LIB=/wl
run wd-list "panic=5 rdinit=/init glassine.return=3" /wd.conf
unset GLASSINE_INIT_LIB
ok "watchdogs: a daemon per listed device, its timeout (missing or bad: 20)" "grep -qx 'watchdog -t 5 -T 60 /tmp/wd1' /calls.wd-list && [ \$(grep -cx 'watchdog -t 5 -T 20 /tmp/wd0' /calls.wd-list) = 2 ]"
ok "watchdogs: a missing device is waited for (3 s), then said, no daemon" "grep -q 'no /tmp/none' /kmsg.wd-list && ! grep -q '/tmp/none' /calls.wd-list && [ \$(grep -c '^sleep 0.1' /calls.wd-list) -ge 30 ]"
ok "watchdogs: armed is said per device" "grep -q 'watchdog /tmp/wd1 armed (60 s)' /kmsg.wd-list"
ok "watchdogs: the default list is /dev/watchdog, 20 s" "sh -c '. /m/lib/glassine-watchdog.sh; [ \"\$(gw_list)\" = \"/dev/watchdog 20\" ]'"
# the feeder side (the soft start): one fd per device, 7 down, a ping on each, closed
ok "watchdogs: gw_open + gw_feed ping every listed device, gw_close closes them" "sh -c '
    WATCHDOGS=\"/tmp/f0:20 /tmp/nope:20 /tmp/f1:60\"; : > /tmp/f0; : > /tmp/f1; . /m/lib/glassine-watchdog.sh
    gw_open; [ \"\$GW_FDS\" = \" 7 5\" ] || exit 1
    gw_feed; gw_feed; [ \"\$(cat /tmp/f0)\" = kk ] && [ \"\$(cat /tmp/f1)\" = kk ] || exit 1
    gw_close; [ -z \"\$GW_FDS\" ] && [ ! -e /proc/self/fd/7 ] && [ ! -e /proc/self/fd/5 ]'"

# --- a kexec trial (glassine.trial=bare): the disks read-only, the base on a tmpfs upper ---
# the sysfs of an eMMC: a disk, its boot area, a partition (the root), and a loop disk
# that stays writable; force_ro is a plain file here, so "ro" is what the test sets
TB=/sysblock4; rm -rf $TB; mkdir -p $TB/mmcblk0 $TB/mmcblk0boot0 $TB/mmcblk0p9 $TB/loop0
for d in mmcblk0 mmcblk0boot0 mmcblk0p9 loop0; do echo 1 > $TB/$d/ro; done; echo 0 > $TB/loop0/ro
echo 0 > $TB/mmcblk0/force_ro; echo 0 > $TB/mmcblk0boot0/force_ro; : > $TB/mmcblk0p9/partition
printf 'MAJOR=179\nDEVNAME=mmcblk0p9\nPARTN=9\nPARTNAME=rootfs\n' > $TB/mmcblk0p9/uevent
export GLASSINE_INIT_SYSBLOCK=$TB GLASSINE_INIT_LIB=/m/lib
T="panic=5 rdinit=/init glassine.return=3 _kip_initramfs glassine.trial=bare glassine.trial.base=b1"
mounts() { grep '^mount -t \(btrfs\|ext[234]\) ' /calls.$1; }   # the disks' file systems (proc, sys, dev are the init's own)
run trial "$T glassine.devmode=usb" /dep.conf
ok "trial: the disks set read-only (force_ro) before any mount, a loop disk left alone" "[ \"\$(cat $TB/mmcblk0/force_ro)\" = 1 ] && [ \"\$(cat $TB/mmcblk0boot0/force_ro)\" = 1 ] && grep -q 'trial: 2 disk(s) read-only' /kmsg.trial"
ok "trial: the system partition mounted read-only without a log replay, as the only partition mounted" "mounts trial | grep -qx 'mount -t btrfs -o ro,rescue=nologreplay /dev/mmcblk0p9 /newroot.sys' && [ \"\$(mounts trial | wc -l)\" = 1 ]"
ok "trial: no fsck, nothing mounted read-write" "! grep -q '^e2fsck' /calls.trial && ! mounts trial | grep -q ' rw\|,rw'"
ok "trial: glassine.devmode=usb ignored: no listeners, no root shell" "! listens trial && grep -q 'trial: glassine.devmode=usb ignored' /kmsg.trial"
ok "trial that cannot boot: reboot, never a poweroff, never a wait for a host" "grep -q '^reboot -f' /calls.trial && ! grep -q '^poweroff' /calls.trial && grep -q 'trial boot FAILED before switch_root: rebooting' /kmsg.trial"
ok "trial: no record read (no hibernate resume, no loader record, no kernel mode)" "! grep -q 'resuming\|loader record\|image .*: ' /kmsg.trial"
ok "trial: the init places the account state after the stubs and then removes /trial-state (the unit tests are in test/trial)" "grep -q \"gr_trial_state .*TRIAL_STATE:-/trial-state\" /m/initramfs/init && grep -q \"rm -rf .*TRIAL_STATE:-/trial-state\" /m/initramfs/init"
echo 0 > $TB/mmcblk0boot0/ro
run trial-rw "$T" /dep.conf
ok "trial: a disk that stays writable: nothing mounted, reboot" "grep -q 'trial: not read-only: mmcblk0boot0' /kmsg.trial-rw && [ -z \"\$(mounts trial-rw)\" ] && grep -q '^reboot -f' /calls.trial-rw"
echo 1 > $TB/mmcblk0boot0/ro
run trial-nobase "panic=5 rdinit=/init glassine.return=3 _kip_initramfs glassine.trial=bare" /dep.conf
ok "trial without glassine.trial.base=: refused, nothing mounted" "grep -q 'glassine.trial.base= is needed, once' /kmsg.trial-nobase && [ -z \"\$(mounts trial-nobase)\" ]"
run trial-kind "panic=5 rdinit=/init glassine.return=3 _kip_initramfs glassine.trial=real glassine.trial.base=b1" /dep.conf
ok "an unknown trial kind: refused (never a normal boot), nothing mounted, reboot" "grep -q \"trial: 'real' is not a trial kind\" /kmsg.trial-kind && [ -z \"\$(mounts trial-kind)\" ] && grep -q '^reboot -f' /calls.trial-kind"
run trial-empty "panic=5 rdinit=/init glassine.return=3 _kip_initramfs glassine.trial= glassine.trial.base=b1" /dep.conf
ok "glassine.trial= with no value: a refused trial, not a normal boot" "grep -q 'is not a trial kind' /kmsg.trial-empty && [ -z \"\$(mounts trial-empty)\" ]"
run trial-min "$T glassine.trial.return=0" /dep.conf
ok "glassine.trial.return=0: refused, nothing mounted" "grep -q 'glassine.trial.return=0 is not a number of minutes' /kmsg.trial-min && [ -z \"\$(mounts trial-min)\" ]"
run trial-badbase "panic=5 rdinit=/init glassine.return=3 _kip_initramfs glassine.trial=bare glassine.trial.base=../b1" /dep.conf
ok "a base id that is a path: refused before the base is looked for" "grep -q \"trial: '../b1' is not a base id\" /kmsg.trial-badbase && ! [ -e /newroot.sys/../b1 ]"
printf 'ROOT_PART=rootfs\nROOT_FSTYPE=ext4\n' > /plain2.conf
run trial-plain "$T" /plain2.conf
ok "the plain layout has no trial: refused, nothing mounted" "grep -q 'only the deployments layout has trials' /kmsg.trial-plain && [ -z \"\$(mounts trial-plain)\" ]"
run trial-twice "panic=5 rdinit=/init glassine.return=3 _kip_initramfs glassine.trial=bare glassine.trial.base=b1 glassine.trial.base=b2" /dep.conf
ok "glassine.trial.base= given twice: refused" "grep -q 'glassine.trial.base= is needed, once' /kmsg.trial-twice && [ -z \"\$(mounts trial-twice)\" ]"
unset GLASSINE_INIT_SYSBLOCK GLASSINE_INIT_LIB

# --- no board config ---
run noboard "panic=5 rdinit=/init glassine.return=3 glassine.devmode=usb" /does-not-exist
ok "no board config: said, no listeners, no root to boot: powers off" "grep -q 'no board config' /kmsg.noboard && ! listens noboard && grep -q 'none configured' /kmsg.noboard && grep -q '^poweroff -f' /calls.noboard"

ok "the test overrides are dropped when the init is PID 1" "[ \"\$(grep -n 'unset GLASSINE_INIT_CMDLINE GLASSINE_INIT_BOARD GLASSINE_INIT_HOOKS GLASSINE_INIT_LIB GLASSINE_INIT_SYSBLOCK GLASSINE_INIT_DEVDIR GLASSINE_INIT_TRIAL_PAD GLASSINE_INIT_TRIAL_REBOOT' /m/initramfs/init | cut -d: -f1)\" -lt \"\$(grep -n '^CMDF=' /m/initramfs/init | cut -d: -f1)\" ]"

[ $fails = 0 ] && echo "ALL PASS" || { echo "$fails FAILED"; for f in /kmsg.*; do echo "--- $f"; cat $f; done; exit 1; }
