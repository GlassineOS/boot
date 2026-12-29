#!/bin/sh
set -u
W=/w; mkdir -p $W/dev
. /p/lib/glassine-bootpart.sh
. /p/lib/glassine-device.sh
fails=0
ok() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi; }
SIG=5a0c3e7d; GU=0f3e26a1-5c7b-4a55-9b8d-2c4f6e8a1b3d
export GLASSINE_BI_SYSBLOCK=$W/sys GLASSINE_BI_DEVDIR=$W/dev

# an MBR disk as the installer lays one out: four primary partitions, a fixed signature
truncate -s 64M $W/dev/mmcblk0
printf 'label: dos\nlabel-id: 0x%s\nstart=38912, size=8192\nstart=47104, size=8192\nstart=55296, size=16384\nstart=71680, size=16384\n' $SIG |
    sfdisk -q $W/dev/mmcblk0 >/dev/null
# sysd N START [UUID]: the sysfs stand-in of partition N (UUID: the uevent's PARTUUID=)
sysd() {
    mkdir -p $W/sys/devices/mmcblk0/mmcblk0p$1
    { printf 'DEVNAME=mmcblk0p%s\nDEVTYPE=partition\nPARTN=%s\n' $1 $1; [ -z "${3:-}" ] || echo "PARTUUID=$3"; } > $W/sys/devices/mmcblk0/mmcblk0p$1/uevent
    echo $2 > $W/sys/devices/mmcblk0/mmcblk0p$1/start
    ln -sfn devices/mmcblk0/mmcblk0p$1 $W/sys/mmcblk0p$1
    : > $W/dev/mmcblk0p$1
}
disk() {
    rm -rf $W/sys; mkdir -p $W/sys/devices/mmcblk0/queue
    printf 'DEVNAME=mmcblk0\nDEVTYPE=disk\n' > $W/sys/devices/mmcblk0/uevent; echo 512 > $W/sys/devices/mmcblk0/queue/logical_block_size
    ln -sfn devices/mmcblk0 $W/sys/mmcblk0
}
layout() { disk; sysd 1 38912 "${1:+$SIG-01}"; sysd 2 47104 "${1:+$SIG-02}"; sysd 3 55296 "${1:+$SIG-03}"; sysd 4 71680 "${1:+$SIG-04}"; }

ok "identities: a GPT GUID and an MBR disk signature + partition number" "gp_id_ok $GU && gp_id_ok $SIG-03 && gp_id_ok $SIG-0a"
ok "identities: anything else is not one" "for i in '' $SIG $SIG-3 $SIG-00 $SIG-003 5A0C3E7D-03 5a0c3e7-03 0f3e26a1 $GU-01 '$SIG-03 x' '*'; do ! gp_id_ok \"\$i\" || exit 1; done"

# the kernel's uevent gives the identity (Linux 7.x), and where it gives none
# (6.12) the disk's partition table does
for how in uevent table; do
    if [ $how = uevent ]; then layout 1; else layout; fi
    ok "$how: PARTUUID= found, the node printed" "gp_dev PARTUUID=$SIG-03 && [ \$GP_SPEC_DEV = $W/dev/mmcblk0p3 ]"
    ok "$how: in upper case, and as a by-partuuid path that no udev made" "gp_dev PARTUUID=$(echo $SIG | tr a-f A-F)-04 && [ \$GP_SPEC_DEV = $W/dev/mmcblk0p4 ] && gp_dev /dev/disk/by-partuuid/$SIG-01 && [ \$GP_SPEC_DEV = $W/dev/mmcblk0p1 ]"
    ok "$how: no partition has it: refused" "! gp_dev PARTUUID=$SIG-05 && echo \"\$GP_WHY\" | grep -q 'no partition carries' && [ -z \"\$GP_SPEC_DEV\" ]"
    ok "$how: not a whole identity: refused" "! gp_dev PARTUUID=$SIG && echo \"\$GP_WHY\" | grep -q 'not a whole partition identity'"
done
layout; sysd 3 55297
ok "table: the entry's first block is not the partition's start: not taken" "! gp_dev PARTUUID=$SIG-03"
layout 1; mkdir -p $W/sys/devices/mmcblk1/mmcblk1p3; printf 'DEVNAME=mmcblk1p3\nPARTN=3\nPARTUUID=%s\n' $SIG-03 > $W/sys/devices/mmcblk1/mmcblk1p3/uevent
ln -s devices/mmcblk1/mmcblk1p3 $W/sys/mmcblk1p3
ok "two partitions carry it (a clone on a card): none taken" "! gp_dev PARTUUID=$SIG-03 && echo \"\$GP_WHY\" | grep -q '2 partitions carry'"
ok "a plain path is kept as it is" "gp_dev /dev/disk/by-partlabel/system && [ \$GP_SPEC_DEV = /dev/disk/by-partlabel/system ]"
# a GPT disk is never read as MBR through its protective entry
disk; truncate -s 16M $W/dev/mmcblk0.gpt
sgdisk -o -n 1:2048:+1M -u 1:$GU $W/dev/mmcblk0.gpt >/dev/null 2>&1
cp $W/dev/mmcblk0 $W/dev/mmcblk0.mbr; cp $W/dev/mmcblk0.gpt $W/dev/mmcblk0; sysd 1 2048
ok "a GPT disk: the GPT entry's GUID, never an MBR identity" "gp_dev PARTUUID=$GU && ! gp_dev PARTUUID=00000000-01"
dd if=/dev/zero of=$W/dev/mmcblk0 bs=512 seek=1 count=1 conv=notrunc 2>/dev/null; sysd 1 1
ok "a GPT disk whose header is gone: the protective entry is not a partition" "! gp_dev PARTUUID=00000000-01"
cp $W/dev/mmcblk0.mbr $W/dev/mmcblk0

# --- deploy.conf's SYSTEM_DEV / USERDATA_DEV (gp_conf_dev) -----------------------
layout 1
echo 'console=ttymxc0,115200 rdinit=/init' > $W/cmdline
ok "SYSTEM_DEV=PARTUUID=: resolved to the node" "SYSTEM_DEV=PARTUUID=$SIG-03; gp_conf_dev SYSTEM_DEV glassine.system $W/cmdline && [ \$SYSTEM_DEV = $W/dev/mmcblk0p3 ]"
ok "USERDATA_DEV=/dev/disk/by-partuuid/: resolved without the link" "USERDATA_DEV=/dev/disk/by-partuuid/$SIG-04; gp_conf_dev USERDATA_DEV glassine.userdata $W/cmdline && [ \$USERDATA_DEV = $W/dev/mmcblk0p4 ]"
ok "SYSTEM_DEV naming no partition: refused, the reason names the setting" "SYSTEM_DEV=PARTUUID=$SIG-07; ! gp_conf_dev SYSTEM_DEV glassine.system $W/cmdline && echo \"\$GP_WHY\" | grep -q 'SYSTEM_DEV (deploy.conf): .*no partition carries'"
echo "glassine.system=PARTUUID=$SIG-03" > $W/cmdline
ok "the command line's MBR identity alone: taken" "SYSTEM_DEV=; gp_conf_dev SYSTEM_DEV glassine.system $W/cmdline && [ \$SYSTEM_DEV = $W/dev/mmcblk0p3 ]"
ok "the setting and the command line name the same: taken" "SYSTEM_DEV=PARTUUID=$SIG-03; gp_conf_dev SYSTEM_DEV glassine.system $W/cmdline && [ \$SYSTEM_DEV = $W/dev/mmcblk0p3 ]"
ok "they name different partitions: refused" "SYSTEM_DEV=PARTUUID=$SIG-04; ! gp_conf_dev SYSTEM_DEV glassine.system $W/cmdline && echo \"\$GP_WHY\" | grep -q 'is not the partition'"
printf 'SYSTEM_DEV=PARTUUID=%s\nUSERDATA_DEV=PARTUUID=%s\n' $SIG-09 $SIG-04 > $W/deploy.conf
echo quiet > $W/cmdline
ok "glassine-deploy: an identity no partition has: refused before anything, said" "! GLASSINE_DEPLOY_CONF=$W/deploy.conf GLASSINE_DEPLOY_CMDLINE=$W/cmdline GLASSINE_DEPLOY_LIB=/p/lib/glassine-state.sh sh /p/sbin/glassine-deploy rollback 2>$W/err && grep -q 'no partition carries PARTUUID=$SIG-09' $W/err"

# --- the boot partition is found by name only -------------------------------------
ok "BOOT_PART=PARTUUID=: refused with the reason in the raw form" "gp_raw_dev $W/cmdline PARTUUID=$SIG-01 | grep -q 'by its GPT name only'"
# the FAT form (a FAT area behind a base layer, test/bootarea): an identity, on the system partition's disk
echo "glassine.system=PARTUUID=$SIG-03 glassine.userdata=PARTUUID=$SIG-04" > $W/cmdline
layout 1
ok "BOOT_PART=PARTUUID=, FAT form: the partition" "[ \"\$(gp_boot_dev $W/cmdline PARTUUID=$SIG-01)\" = $W/dev/mmcblk0p1 ]"
ok "the system, data or device partition as the boot partition: refused" "gp_boot_dev $W/cmdline PARTUUID=$SIG-03 | grep -q 'not a boot partition' && gp_boot_dev $W/cmdline PARTUUID=$SIG-04 | grep -q 'not a boot partition' && DEVICE_PART=PARTUUID=$SIG-02 gp_boot_dev $W/cmdline PARTUUID=$SIG-02 | grep -q 'not a boot partition'"
echo "glassine.system=PARTUUID=$SIG-03 glassine.boot=PARTUUID=$SIG-02" > $W/cmdline
ok "glassine.boot= names the boot partition of this start" "[ \"\$(gp_boot_dev $W/cmdline PARTUUID=$SIG-01)\" = $W/dev/mmcblk0p2 ] && gp_second $W/cmdline PARTUUID=$SIG-01 && ! gp_second $W/cmdline PARTUUID=$SIG-02"
echo "glassine.system=PARTUUID=$SIG-03 glassine.boot=$SIG-02" > $W/cmdline
ok "glassine.boot= in another form, or given twice: refused" "gp_boot_dev $W/cmdline PARTUUID=$SIG-01 | grep -q 'is not PARTUUID' && echo 'glassine.boot=a glassine.boot=b' > $W/cmdline && gp_boot_dev $W/cmdline PARTUUID=$SIG-01 | grep -q 'more than once'"

# --- DEVICE_PART ------------------------------------------------------------------
ok "device data: DEVICE_PART=PARTUUID= found" "[ \"\$(GD_SYS_BLOCK=$W/sys gd_part_dev PARTUUID=$SIG-02)\" = /dev/mmcblk0p2 ]"
ok "device data: an identity no partition has: none, said" "! GD_SYS_BLOCK=$W/sys gd_part_dev PARTUUID=$SIG-09 2>$W/err && grep -q 'no partition carries' $W/err"
ok "device data: a source can't be an identity (the list's PART is a name)" "printf 'format=1\nx PARTUUID=$SIG-02:/x\n' > $W/list; gd_list $W/list '' 2>/dev/null; [ \$? = 2 ]"

# --- the lower bound of what may be written (WRITE_MIN_SECTOR) --------------------
disk; sysd 1 38912; sysd 2 38911; : > $W/dev/whole
ok "no bound: anything" "gp_write_ok $W/dev/whole ''"
ok "a partition at the bound: written" "gp_write_ok $W/dev/mmcblk0p1 38912"
ok "one sector before it: refused" "! gp_write_ok $W/dev/mmcblk0p2 38912 && echo \"\$GP_WHY\" | grep -q 'starts at sector 38911'"
ok "the whole disk (no start): refused" "! gp_write_ok $W/dev/mmcblk0 38912"
ok "a file, a missing node: refused" "! gp_write_ok $W/dev/whole 38912 && ! gp_write_ok $W/dev/none 38912"
ln -s $W/dev/mmcblk0p2 $W/dev/link
ok "a link is followed to the partition it names" "! gp_write_ok $W/dev/link 38912"
ok "a bound that is no number: refused" "! gp_write_ok $W/dev/mmcblk0p1 38912x"

echo "$fails failed"
[ $fails = 0 ]
