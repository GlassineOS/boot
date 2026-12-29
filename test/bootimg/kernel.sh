#!/bin/sh
# Host test of glassine-bootimg in the deployments layout (lib/glassine-kernel.sh,
# specs/004-kernel-records, phases 1 and 2; the initramfs's side of the trial
# is in test/root and test/initramfs): the system partition's top level is a
# plain directory, both slots are files, the hand-off is bootpart-test. Cut
# and failed writes come from GLASSINE_BI_AFTER_BODY.
set -u
W=/k; SYS=$W/sys; K=$SYS/state/kernel; BI=$SYS/state/bootimg
mkdir -p $SYS/state $SYS/modules $SYS/boot/dtb $SYS/boot/initramfs $W/run $W/sysblock
B=/p/sbin/glassine-bootimg
. /p/lib/glassine-state.sh
export GLASSINE_BI_SYSTEM=$SYS GLASSINE_BI_LIB=/p/lib GLASSINE_DEPLOY_CONF=$W/none GLASSINE_BI_BOARD=$W/board.conf \
    GLASSINE_BI_TEST_DEV=$W/testslot GLASSINE_BI_DEFAULT_DEV=$W/defslot GLASSINE_BI_CMDLINE=$W/cmdline \
    GLASSINE_BI_PACK=/p/lib/glassine-bootimg-pack GLASSINE_BI_LOG=$W/log GLASSINE_BI_TMP=$W/run GLASSINE_BI_NOREBOOT=1 \
    GLASSINE_BI_SYSBLOCK=$W/sysblock GLASSINE_BI_TEST=1 GLASSINE_BI_DEVICE_SEED=$W/seed
fails=0
ok() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi; }
kv() { gs_kv $K "$1"; }
st() { $B status 2>/dev/null | sed -n "s/^$1=//p"; }
boot() { echo "panic=5 rdinit=/init glassine.img=$1" > $W/cmdline; }
bset() { sed -i "s#^$1=.*#$1=$2#" $W/board.conf; }
# holds DEV ID: DEV's first bytes are ID's image
holds() { [ "$(head -c "$(gs_kv $BI/$2.manifest size)" "$1" | sha256sum | cut -d' ' -f1)" = "$(gs_kv $BI/$2.manifest sha256)" ]; }
# same A B: the same keys set to the same values (gs_update may reorder them,
# or write a key empty)
same() { [ "$(grep -v '=$' "$1" | sort)" = "$(grep -v '=$' "$2" | sort)" ]; }
# the counter hook: the next N writes are corrupted after their body
corrupt() { echo "$1" > $W/cnt; }
export GLASSINE_BI_AFTER_BODY='n=$(cat /k/cnt 2>/dev/null || echo 0); echo $((n - 1)) > /k/cnt; [ "$n" -le 0 ] || printf X | dd of="$2" bs=1 seek=5000 conv=notrunc 2>/dev/null; true'
corrupt 0
# a copy of the system partition and both slots in $W/c (cpy [DEFSLOT]), a
# command run on it (inc CMD...), a key of its state/kernel (ck KEY)
cpy() { rm -rf $W/c; mkdir -p $W/c; cp -a $SYS $W/c/sys; cp $W/testslot $W/c/testslot; cp "${1:-$W/defslot}" $W/c/defslot; }
inc() { GLASSINE_BI_SYSTEM=$W/c/sys GLASSINE_BI_DEFAULT_DEV=$W/c/defslot GLASSINE_BI_TEST_DEV=$W/c/testslot "$@"; }
ck() { gs_kv $W/c/sys/state/kernel "$1"; }

SLOT=1048576
sed -e 's/^ROOT_LAYOUT=.*/ROOT_LAYOUT=deployments/' -e 's/^HANDOFF=.*/HANDOFF=bootpart-test/' -e 's/^DEVICE=.*/DEVICE=dev1/' \
    -e "s/^PART_SIZE=.*/PART_SIZE=$SLOT/" /p/conf/board.conf.example > $W/board.conf
mkrel() {   # mkrel REL [PROVIDES]: modules/REL with a kernel of that release
    mkdir -p $SYS/modules/$1
    printf 'junk Linux version %s (gcc) #1 SMP junk' "$1" | gzip > $SYS/modules/$1/Image.gz
    printf 'format=1\nrelease=%s\nprovides=%s\nfeatures=1\n' "$1" "${2:-btrfs overlayfs}" > $SYS/modules/$1/kernel.manifest
}
mkrel 6.0.0-old; mkrel 7.1.0-a; mkrel 7.1.0-b
mkdir -p $SYS/modules/7.1.0-bad; printf 'Linux version 7.0.9 (gcc)' | gzip > $SYS/modules/7.1.0-bad/Image.gz
printf 'format=1\nrelease=7.1.0-bad\nprovides=btrfs\nfeatures=1\n' > $SYS/modules/7.1.0-bad/kernel.manifest
echo dtb-a > $SYS/boot/dtb/dev1@aaaa.dtb; echo dtb-b > $SYS/boot/dtb/dev1@bbbb.dtb
echo initramfs-c1 > $SYS/boot/initramfs/c1.cpio.gz; printf 'format=1\ncommit=c1\nneeds=btrfs\n' > $SYS/boot/initramfs/c1.manifest
echo initramfs-c2 > $SYS/boot/initramfs/c2.cpio.gz; printf 'format=1\ncommit=c2\nneeds=btrfs zram-writeback\n' > $SYS/boot/initramfs/c2.manifest
echo version=1 > $SYS/state/format
printf 'current=d1\n' > $SYS/state/deploy
printf 'current=6.0.0-old\n' > $K
# the default slot holds an image of the current release, as after the migration
OLDID=$(python3 /p/lib/glassine-bootimg-pack $W/board.conf $SYS/modules/6.0.0-old/Image.gz $SYS/boot/dtb/dev1@aaaa.dtb \
    $SYS/boot/initramfs/c1.cpio.gz $W/old.img | sed -n 's/.*ID=\([0-9a-f]*\).*/\1/p')
cp $W/old.img $W/defslot; truncate -s $SLOT $W/defslot
head -c $SLOT /dev/zero > $W/testslot
oldslot() { head -c "$(stat -c %s $W/old.img)" $W/defslot | cmp -s - $W/old.img; }
boot $OLDID

ok "status, nothing set: format=1, state=none, the keys" "[ \"\$($B status | head -n 2 | tr '\n' ' ')\" = 'format=1 state=none ' ] && [ \"\$(st current)\" = 6.0.0-old ]"
ok "promote with nothing set: nothing written, exit 0" "cp $K $W/k0; $B promote 2>/dev/null && cmp -s $K $W/k0"

# --- a fresh installation (FR-015): the pool's boot/ holds the default slot's device
# tree and initramfs, content-named as a build names them; nothing names an image yet
fresh() {   # in $W/c: boot/ files named by content, the default slot packed from them
    cpy
    echo fresh-dtb > $W/fd; FD=dev1@$(sha256sum $W/fd | cut -c1-16); mv $W/fd $W/c/sys/boot/dtb/$FD.dtb
    printf 'format=1\ndevice=dev1\nsha256=%s\n' "$(sha256sum $W/c/sys/boot/dtb/$FD.dtb | cut -c1-64)" > $W/c/sys/boot/dtb/$FD.manifest
    echo fresh-initramfs > $W/fi; FI=0123456789ab@$(sha256sum $W/fi | cut -c1-16); mv $W/fi $W/c/sys/boot/initramfs/$FI.cpio.gz
    printf 'format=1\ncommit=0123456789ab0000000000000000000000000000\nsha256=%s\nneeds=btrfs\n' "$(sha256sum $W/c/sys/boot/initramfs/$FI.cpio.gz | cut -c1-64)" > $W/c/sys/boot/initramfs/$FI.manifest
    FID=$(python3 /p/lib/glassine-bootimg-pack $W/board.conf $SYS/modules/6.0.0-old/Image.gz $W/c/sys/boot/dtb/$FD.dtb \
        $W/c/sys/boot/initramfs/$FI.cpio.gz $W/c/fresh.img | sed -n 's/.*ID=\([0-9a-f]*\).*/\1/p')
    cp $W/c/fresh.img $W/c/defslot; truncate -s $SLOT $W/c/defslot
}
rm -rf $W/run.save; cp -a $W/run $W/run.save     # the copy's runs share GLASSINE_BI_TMP
fresh
ok "fresh installation: install without --dtb/--initramfs takes the default slot's device tree and initramfs (by their bytes), writes no current_img" "inc $B install 7.1.0-a >/dev/null 2>$W/c/err && [ -z \"\$(ck current_img)\" ] && [ \"\$(gs_kv $W/c/sys/state/bootimg/\$(ck candidate_img).manifest dtb)\" = $FD ] && [ \"\$(gs_kv $W/c/sys/state/bootimg/\$(ck candidate_img).manifest initramfs)\" = $FI ]"
echo "panic=5 rdinit=/init glassine.img=$(ck candidate_img)" > $W/c/cmdline
ok "fresh installation, the first accept: the seed record names the pool's device tree and initramfs, the device and the kernel" "GLASSINE_BI_CMDLINE=$W/c/cmdline inc $B accept 2>$W/c/err && M=$W/c/sys/state/bootimg/$FID.manifest && [ \"\$(ck previous_img)\" = $FID ] && [ \"\$(gs_kv \$M seeded)\" = 1 ] && [ \"\$(gs_kv \$M dtb)\" = $FD ] && [ \"\$(gs_kv \$M initramfs)\" = $FI ] && [ \"\$(gs_kv \$M device)\" = dev1 ] && [ \"\$(gs_kv \$M kernel)\" = 6.0.0-old ]"
fresh; echo other > $W/c/sys/boot/initramfs/$FI.cpio.gz; cp $W/c/sys/state/kernel $W/c/k0
ok "fresh installation, boot/ without the default slot's initramfs bytes: refused, names the flag, nothing written" "! inc $B install 7.1.0-a >/dev/null 2>$W/c/err && grep -q 'names no initramfs' $W/c/err && cmp -s $W/c/sys/state/kernel $W/c/k0"
rm -rf $W/c $W/run; mv $W/run.save $W/run

# --- install refusals: nothing written ------------------------------------------
cp $K $W/k0
bset HANDOFF ''
ok "HANDOFF empty: install refused, kernel updates are paused, nothing written" "! $B install 7.1.0-a --dtb dev1@aaaa --initramfs c1 2>$W/err && grep -q 'kernel updates are paused' $W/err && cmp -s $K $W/k0"
bset HANDOFF blocklist
ok "HANDOFF=blocklist, its record partition not the default slot: refused" "! $B install 7.1.0-a --dtb dev1@aaaa --initramfs c1 2>$W/err && grep -q 'not the default slot' $W/err && cmp -s $K $W/k0"
bset HANDOFF kexec
ok "an unknown HANDOFF: refused" "! $B install 7.1.0-a --dtb dev1@aaaa --initramfs c1 2>$W/err && grep -q \"unknown HANDOFF 'kexec'\" $W/err && cmp -s $K $W/k0"
bset HANDOFF bootpart-test
ok "bootpart-test on the recovery partition (by-partlabel): refused" "! GLASSINE_BI_TEST_DEV=/dev/disk/by-partlabel/recovery $B install 7.1.0-a --dtb dev1@aaaa --initramfs c1 2>$W/err && grep -q 'recovery partition' $W/err && cmp -s $K $W/k0"
mkdir -p $W/sysblock/testslot; echo PARTNAME=recovery > $W/sysblock/testslot/uevent
ok "bootpart-test on the recovery partition (PARTNAME in sysfs): refused" "! $B install 7.1.0-a --dtb dev1@aaaa --initramfs c1 2>$W/err && grep -q 'recovery partition' $W/err && cmp -s $K $W/k0"
rm -r $W/sysblock/testslot
ok "a release without modules/: refused, nothing written" "! $B install 9.9.9 --dtb dev1@aaaa --initramfs c1 2>$W/err && grep -q 'no $SYS/modules/9.9.9' $W/err && cmp -s $K $W/k0"
ok "Image.gz of another release: refused, no image, no temp file" "! $B install 7.1.0-bad --dtb dev1@aaaa --initramfs c1 2>$W/err && grep -q 'is not kernel release 7.1.0-bad' $W/err && cmp -s $K $W/k0 && [ -z \"\$(ls $BI)\" ] && [ -z \"\$(ls $W/run)\" ]"
mkdir -p $SYS/modules/7.1.0-efi; printf 'MZ junk 7.1.0-efi (x) junk' > $SYS/modules/7.1.0-efi/vmlinuz
printf 'format=1\nrelease=7.1.0-efi\nsource=alpine:linux-lts=7.1.0-r0\nimage=vmlinuz\nprovides=btrfs\n' > $SYS/modules/7.1.0-efi/kernel.manifest
ok "a distribution kernel whose image is an EFI stub (image=vmlinuz): refused by name, nothing written" "! $B install 7.1.0-efi --dtb dev1@aaaa --initramfs c1 2>$W/err && grep -q 'its image is vmlinuz; this hand-off kind (bootpart-test) starts Image.gz or zImage only' $W/err && cmp -s $K $W/k0 && [ -z \"\$(ls $BI)\" ] && [ -z \"\$(ls $W/run)\" ]"
ok "no --initramfs and no current image to take it from: refused, names the flag" "! $B install 7.1.0-a --dtb dev1@aaaa 2>$W/err && grep -q -- '--initramfs COMMIT12@ID' $W/err && cmp -s $K $W/k0"
ok "rule 1: the initramfs needs what the kernel doesn't provide: refused" "! $B install 7.1.0-a --dtb dev1@aaaa --initramfs c2 2>$W/err && grep -q 'needs: zram-writeback' $W/err && cmp -s $K $W/k0"
# the device seed holds a name the kernel's firmware provides (FR-013 of specs/006)
mkdir -p $W/seed/firmware/vendor; echo dev > $W/seed/firmware/vendor/gpu_zap.mdt
printf 'firmware=vendor/gpu_pfp.fw@0123456789abcdef vendor/gpu_zap.mdt@0123456789abcdef\n' >> $SYS/modules/7.1.0-a/kernel.manifest
ok "the device seed holds a name the kernel's firmware provides: refused, the clash named" "! $B install 7.1.0-a --dtb dev1@aaaa --initramfs c1 2>$W/err && grep -q 'firmware provides files the device seed holds: vendor/gpu_zap.mdt (' $W/err && cmp -s $K $W/k0"
rm -r $W/seed; sed -i '/^firmware=/d' $SYS/modules/7.1.0-a/kernel.manifest
mv $SYS/boot/initramfs/c2.manifest $W/c2.manifest
ok "rule 1: an initramfs without a manifest: refused" "! $B install 7.1.0-a --dtb dev1@aaaa --initramfs c2 2>$W/err && grep -q 'c2.manifest' $W/err && cmp -s $K $W/k0"
mv $W/c2.manifest $SYS/boot/initramfs/c2.manifest
# the kernel covers the deployments that boot next (current, staged), from the feature table
UDM=$W/ud; export GLASSINE_BI_USERDATA_MNT=$UDM
depb() { mkdir -p $UDM/media/glassine/deployments/$1 $SYS/bases/$2/usr/share/glassine; printf 'base=%s\n' "$2" > $UDM/media/glassine/deployments/$1/meta; printf 'format=1\nneeds=%s\n' "$3" > $SYS/bases/$2/usr/share/glassine/base.manifest; }
depb d1 b1 'btrfs gpu-a5xx'
cp $SYS/state/deploy $W/deploy0
ok "the current deployment's base needs what the kernel doesn't provide: install refused, the feature and the deployment named, nothing written" "! $B install 7.1.0-a --dtb dev1@aaaa --initramfs c1 2>$W/err && grep -q 'cover the current deployment d1 (base b1): it needs gpu-a5xx' $W/err && cmp -s $K $W/k0"
depb d1 b1 'btrfs overlayfs'; depb d2 b2 'zram-writeback'
printf 'current=d1\nstaged=d2\n' > $SYS/state/deploy
ok "a staged deployment's base needs a feature the kernel lacks: refused, named as staged" "! $B install 7.1.0-a --dtb dev1@aaaa --initramfs c1 2>$W/err && grep -q 'cover the staged deployment d2 (base b2): it needs zram-writeback' $W/err && cmp -s $K $W/k0"
depb d2 b2 'btrfs'
printf 'current=d1\nprevious=d3\n' > $SYS/state/deploy; depb d3 b3 'gpu-a5xx'
cpy; printf 'current=d1\nprevious=d3\n' > $W/c/sys/state/deploy
ok "the previous deployment is not checked: install goes on" "inc $B install 7.1.0-a --dtb dev1@aaaa --initramfs c1 >/dev/null 2>$W/err && [ \"\$(ck candidate)\" = 7.1.0-a ]"
depb d1 b1 'btrfs gpu-a5xx'
cpy; printf 'current=d1\n' > $W/c/sys/state/deploy; printf 'format=1\nrelease=7.1.0-a\nprovides=btrfs\n' > $W/c/sys/modules/7.1.0-a/kernel.manifest
ok "an old kernel manifest (no feature table yet) and a base with needs: install goes on" "inc $B install 7.1.0-a --dtb dev1@aaaa --initramfs c1 >/dev/null 2>$W/err && [ \"\$(ck candidate)\" = 7.1.0-a ]"
depb d1 b1 'btrfs overlayfs'
cpy; printf 'current=d1\nstaged=d2\n' > $W/c/sys/state/deploy
ok "covered current and staged deployments: install goes on (deferred behind the staged one, as before the table)" "inc $B install 7.1.0-a --dtb dev1@aaaa --initramfs c1 >/dev/null 2>$W/err && [ \"\$(ck deferred)\" = 7.1.0-a ]"
cpy; printf 'current=d1\n' > $W/c/sys/state/deploy; rm $UDM/media/glassine/deployments/d1/meta
ok "a deployment whose meta can't be read: coverage not checked (the trial is the net), install goes on" "inc $B install 7.1.0-a --dtb dev1@aaaa --initramfs c1 >/dev/null 2>$W/err && [ \"\$(ck candidate)\" = 7.1.0-a ]"
cpy; printf 'current=d1\n' > $W/c/sys/state/deploy; depb d1 b1 ''
ok "a base manifest with empty needs: install goes on (as before the table)" "inc $B install 7.1.0-a --dtb dev1@aaaa --initramfs c1 >/dev/null 2>$W/err && [ \"\$(ck candidate)\" = 7.1.0-a ]"
rm -rf $W/c $UDM $SYS/bases; cp $W/deploy0 $SYS/state/deploy; unset GLASSINE_BI_USERDATA_MNT
ok "no --dtb and no current image to take it from: refused, names the flag" "! $B install 7.1.0-a --initramfs c1 2>$W/err && grep -q -- '--dtb DEVICE@ID' $W/err && cmp -s $K $W/k0"
ok "a device tree for another device than DEVICE: refused" "echo x > $SYS/boot/dtb/dev2@cccc.dtb; ! $B install 7.1.0-a --initramfs c1 --dtb dev2@cccc 2>$W/err && grep -q 'for another device than dev1' $W/err && cmp -s $K $W/k0"
bset DEVICE ''
ok "no DEVICE: refused, nothing written" "! $B install 7.1.0-a --initramfs c1 --dtb dev1@aaaa 2>$W/err && grep -q 'no DEVICE in' $W/err && cmp -s $K $W/k0"
bset DEVICE dev1
ok "malformed names: an empty or non-hex id, an empty device, a stray @: refused" "for a in '--dtb dev1@' '--dtb dev1@zz' '--dtb @aaaa' '--dtb .x@aaaa'; do ! $B install 7.1.0-a --initramfs c1 \$a 2>$W/err && grep -q 'bad device tree name' $W/err || exit 1; done; for i in @ c1@ @c1 c1@@1 c1@1@2; do ! $B install 7.1.0-a --dtb dev1@aaaa --initramfs \$i 2>$W/err && grep -q 'bad initramfs name' $W/err || exit 1; done; cmp -s $K $W/k0"
ok "names with path characters: refused" "! $B install 7.1.0-a --initramfs ../c1 --dtb dev1@aaaa 2>$W/err && grep -q 'bad initramfs name' $W/err && ! $B install 7.1.0-a --initramfs c1 --dtb 'dev1@../aaaa' 2>$W/err && grep -q 'bad device tree name' $W/err && cmp -s $K $W/k0"
head -c 8192 /dev/zero > $W/small
ok "rule 2: an image that doesn't fit the test slot: refused, slot untouched" "! GLASSINE_BI_TEST_DEV=$W/small $B install 7.1.0-a --dtb dev1@aaaa --initramfs c1 2>$W/err && grep -q \"doesn't fit $W/small\" $W/err && cmp -s $K $W/k0 && [ \$(tr -d '\\000' < $W/small | wc -c) = 0 ]"
ok "install without a release, or a stray flag: usage, exit 2" "$B install 2>/dev/null; a=\$?; $B install 7.1.0-a --dtb dev1@aaaa --frob 2>/dev/null; [ \$a\$? = 22 ]"

# --- install --------------------------------------------------------------------
ok "install 7.1.0-a: the candidate, tries=1" "$B install 7.1.0-a --initramfs c1 --dtb dev1@aaaa >$W/out 2>&1 && [ \"\$(kv candidate)\" = 7.1.0-a ] && [ -n \"\$(kv candidate_img)\" ] && [ \"\$(kv tries)\" = 1 ] && grep -q 'reboot-test' $W/out"
IDA=$(kv candidate_img); MA=$BI/$IDA.manifest
ok "the record: format=1, the release, size and sha256 of the .img" "[ \"\$(gs_kv $MA format)\" = 1 ] && [ \"\$(gs_kv $MA id)\" = $IDA ] && [ \"\$(gs_kv $MA release)\" = 7.1.0-a ] && [ \"\$(gs_kv $MA size)\" = \$(stat -c %s $BI/$IDA.img) ] && [ \"\$(gs_kv $MA sha256)\" = \"\$(sha256sum < $BI/$IDA.img | cut -d' ' -f1)\" ]"
ok "the record: the boot record (device, kernel, dtb, initramfs, cmdline, board)" "[ \"\$(gs_kv $MA device)\" = dev1 ] && [ \"\$(gs_kv $MA kernel)\" = 7.1.0-a ] && [ \"\$(gs_kv $MA dtb)\" = dev1@aaaa ] && [ \"\$(gs_kv $MA initramfs)\" = c1 ] && gs_kv $MA cmdline | grep -q 'glassine.img=$IDA\$' && [ \"\$(gs_kv $MA board)\" = \"\$(sha256sum < $W/board.conf | cut -d' ' -f1)\" ] && grep -q '^staged=20[0-9-]*T[0-9:]*Z\$' $MA"
ok "the test slot holds it, the default slot is untouched" "holds $W/testslot $IDA && oldslot"
ok "status: state=candidate, the keys" "[ \"\$(st state)\" = candidate ] && [ \"\$(st candidate_img)\" = $IDA ] && [ \"\$(st tries)\" = 1 ]"
ok "glassine-hibernate's check: nothing to refuse while the candidate waits" "[ -z \"\$(gs_kernel_refusal $K $W/cmdline 6.0.0-old)\" ]"
ok "reboot-test: requested = the candidate's image" "$B reboot-test 2>/dev/null && [ \"\$(kv requested)\" = $IDA ]"

# a replace while requested is set (Story 1.6)
ok "install 7.1.0-b replaces it, requested cleared" "$B install 7.1.0-b --initramfs c1 --dtb dev1@bbbb >$W/out 2>$W/err && grep -q 'replaces the candidate 7.1.0-a' $W/out && [ \"\$(kv candidate)\" = 7.1.0-b ] && [ -z \"\$(kv requested)\" ]"
IDB=$(kv candidate_img)
ok "the replaced candidate's image is removed, its record stays" "[ ! -e $BI/$IDA.img ] && [ -e $BI/$IDA.manifest ] && [ -e $BI/$IDB.img ] && holds $W/testslot $IDB"
corrupt 2
ok "a failed test-slot write during a replace: exit 1, no candidate left, said" "! $B install 7.1.0-a --dtb dev1@aaaa --initramfs c1 >/dev/null 2>$W/err && grep -q 'there is no kernel candidate now' $W/err && [ -z \"\$(kv candidate)\$(kv candidate_img)\$(kv tries)\" ] && oldslot"
corrupt 0
$B install 7.1.0-b --initramfs c1 --dtb dev1@bbbb >/dev/null 2>&1
printf X | dd of=$W/testslot bs=1 seek=5000 conv=notrunc 2>/dev/null
ok "reboot-test with a test slot that doesn't match: refused, names retry, nothing requested" "! $B reboot-test 2>$W/err && grep -q 'glassine-bootimg retry' $W/err && [ -z \"\$(kv requested)\" ]"
ok "retry: the test slot written again, tries=1" "$B retry >/dev/null 2>&1 && holds $W/testslot $IDB && [ \"\$(kv tries)\" = 1 ] && [ \"\$(kv candidate_img)\" = $IDB ]"
printf X | dd of=$W/testslot bs=1 seek=5000 conv=notrunc 2>/dev/null; corrupt 2
ok "the write hook runs only with GLASSINE_BI_TEST=1" "env -u GLASSINE_BI_TEST $B retry >/dev/null 2>&1 && holds $W/testslot $IDB && [ \"\$(cat $W/cnt)\" = 2 ]"
corrupt 0

# --- deferral (Story 1.5) -------------------------------------------------------
printf 'current=d1\ncandidate=d2\ntries=2\n' > $SYS/state/deploy
ok "a deployment candidate: install deferred, exit 0, the candidate kept" "$B install 7.1.0-a --dtb dev1@aaaa --initramfs c1 >$W/out 2>&1 && [ \"\$(kv deferred)\" = 7.1.0-a ] && [ \"\$(kv candidate_img)\" = $IDB ] && grep -q 'after the deployment candidate d2' $W/out"
ok "the deferred install keeps its device tree and initramfs" "[ \"\$(kv deferred_dtb)\" = dev1@aaaa ] && [ \"\$(kv deferred_initramfs)\" = c1 ]"
ok "a deferred install with flags: the flags kept" "$B install 7.1.0-b --initramfs c1 --dtb dev1@bbbb >/dev/null 2>&1 && [ \"\$(kv deferred)\" = 7.1.0-b ] && [ \"\$(kv deferred_dtb)\" = dev1@bbbb ] && [ \"\$(kv deferred_initramfs)\" = c1 ]"
cp $K $W/k0
ok "an install that would be refused isn't deferred (rule 1, no initramfs to take)" "! $B install 7.1.0-a --dtb dev1@aaaa --initramfs c2 2>/dev/null && ! $B install 7.1.0-a --dtb dev1@aaaa 2>/dev/null && cmp -s $K $W/k0"
ok "reboot-test during a deployment candidate: refused, nothing requested" "! $B reboot-test 2>$W/err && grep -q 'deployment candidate d2' $W/err && [ -z \"\$(kv requested)\" ]"
ok "retry during a deployment candidate: refused, unchanged" "! $B retry 2>/dev/null && cmp -s $K $W/k0"
printf 'current=d1\nstaged=d3\n' > $SYS/state/deploy; gs_update $K deferred= deferred_dtb= deferred_initramfs=
ok "a staged deployment: deferred" "$B install 7.1.0-a --dtb dev1@aaaa --initramfs c1 >/dev/null 2>&1 && [ \"\$(kv deferred)\" = 7.1.0-a ]"
ok "reboot-test with a staged deployment: refused" "! $B reboot-test 2>$W/err && grep -q 'staged deployment d3' $W/err && [ -z \"\$(kv requested)\" ]"
printf 'current=d1\n' > $SYS/state/deploy; gs_update $K deferred= deferred_dtb= deferred_initramfs=
boot $IDB
ok "status on the candidate's boot: state=trial" "[ \"\$(st state)\" = trial ]"
ok "during the trial: install deferred" "$B install 7.1.0-a --dtb dev1@aaaa --initramfs c1 >/dev/null 2>&1 && [ \"\$(kv deferred)\" = 7.1.0-a ] && [ \"\$(kv candidate_img)\" = $IDB ]"
ok "glassine-hibernate's check: refused during the trial" "gs_kernel_refusal $K $W/cmdline 7.1.0-b | grep -q 'kernel trial'"

# --- cancel (Story 3.1, 3.2) ----------------------------------------------------
ok "cancel during the trial: the keys cleared, deferred stays, the files kept, said" "$B cancel >$W/out 2>&1 && [ -z \"\$(kv candidate)\$(kv candidate_img)\$(kv tries)\$(kv requested)\" ] && [ \"\$(kv deferred)\" = 7.1.0-a ] && [ -e $BI/$IDB.img ] && grep -q 'the next boot runs 6.0.0-old' $W/out && oldslot"
ok "glassine-hibernate's check: still refused after the cancel (another kernel boots next)" "gs_kernel_refusal $K $W/cmdline 7.1.0-b | grep -q 'next boot runs kernel 6.0.0-old'"
ok "cancel with no candidate: exit 0" "$B cancel >/dev/null 2>&1"

# --- a trial that ended without a verdict, then an install (Story 1.7) ----------
boot $OLDID
$B install 7.1.0-b --initramfs c1 --dtb dev1@bbbb >/dev/null 2>&1; gs_update $K tries=0
ok "install with tries=0 on another boot: the old one failed (no-verdict) first, then installed" "$B install 7.1.0-a --dtb dev1@aaaa --initramfs c1 >/dev/null 2>&1 && [ \"\$(kv failed)\" = 7.1.0-b ] && [ \"\$(kv failed_img)\" = $IDB ] && [ \"\$(gs_kv $BI/$IDB.manifest reason)\" = no-verdict ] && [ \"\$(kv candidate_img)\" = $IDA ] && [ \"\$(kv tries)\" = 1 ]"
ok "installing the deferred release clears deferred and its flags; the failed image is kept" "[ -z \"\$(kv deferred)\$(kv deferred_dtb)\$(kv deferred_initramfs)\" ] && [ -e $BI/$IDB.img ]"

# --- accept, the first one: seeding (FR-015) ------------------------------------
ok "accept on a boot that isn't the trial: refused, nothing written" "cp $K $W/k0; ! $B accept 2>$W/err && grep -q \"not the candidate's\" $W/err && cmp -s $K $W/k0 && oldslot"
boot $IDA
# the first accept in a copy of the state, with another image on the default slot (FR-015)
seedcase() {   # seedcase SLOT [CURRENT]: accept there; the copy is $W/c
    cpy "$1"
    [ -z "${2:-}" ] || gs_update $W/c/sys/state/kernel "current=$2"
    inc $B accept 2>$W/c/err
}
cnot() { [ "$(gs_kv $W/c/sys/state/kernel current_img)" = $IDA ] && [ -z "$(gs_kv $W/c/sys/state/kernel previous_img)" ] && [ ! -e $W/c/sys/state/bootimg/$OLDID.manifest ]; }
ok "accept, the default slot's kernel isn't release current: accepted, nothing seeded" "seedcase $W/defslot 6.0.0-other && cnot && grep -q 'is not release 6.0.0-other' $W/c/err"
ok "... then rollback: no previous image" "! GLASSINE_BI_SYSTEM=$W/c/sys GLASSINE_BI_DEFAULT_DEV=$W/c/defslot GLASSINE_BI_TEST_DEV=$W/c/testslot $B rollback 2>$W/c/err && grep -q 'no previous image' $W/c/err"
cp $W/defslot $W/slot.v1; printf '\001' | dd of=$W/slot.v1 bs=1 seek=40 conv=notrunc 2>/dev/null
ok "accept, a header v1 image on the default slot: no image to keep, nothing seeded" "seedcase $W/slot.v1 && cnot && grep -q 'holds no image to keep' $W/c/err"
head -c $SLOT /dev/zero > $W/slot.none
ok "accept, no image on the default slot: nothing seeded" "seedcase $W/slot.none && cnot"
rm -rf $W/c $W/slot.v1 $W/slot.none
# another run of the tool while the default slot is written (Settings reads the status): this
# run's copy of the old image and its writing marker are its own
# shellcheck disable=SC2034  # used in the eval of ok
OTHER='/p/sbin/glassine-bootimg status >/dev/null 2>&1; /p/sbin/glassine-bootimg kernels >/dev/null 2>&1; [ -e /k/run/glassine-bootimg.writing ] || echo gone >> /k/gone; '
cpy; rm -f $W/gone; corrupt 2
ok "status and kernels during an accept whose writes fail: the old image still goes back" "! GLASSINE_BI_AFTER_BODY=\"\$OTHER\$GLASSINE_BI_AFTER_BODY\" inc $B accept 2>/dev/null && cmp -s $W/c/defslot $W/defslot && [ -z \"\$(ck writing)\" ]"
ok "... and the marker the service's stop waits for stays while it writes" "[ ! -e $W/gone ] && [ ! -e $W/run/glassine-bootimg.writing ]"
corrupt 0
ok "accept: the default slot = the candidate" "$B accept 2>/dev/null && holds $W/defslot $IDA && [ \"\$(kv current)\" = 7.1.0-a ] && [ \"\$(kv current_img)\" = $IDA ]"
ok "accept: the candidate keys, requested and writing cleared" "[ -z \"\$(kv candidate)\$(kv candidate_img)\$(kv tries)\$(kv requested)\$(kv writing)\$(kv writing_op)\" ]"
ok "seeded: previous = the old release and the default slot's image, marked seeded=1" "[ \"\$(kv previous)\" = 6.0.0-old ] && [ \"\$(kv previous_img)\" = $OLDID ] && [ \"\$(gs_kv $BI/$OLDID.manifest seeded)\" = 1 ] && [ \"\$(gs_kv $BI/$OLDID.manifest release)\" = 6.0.0-old ] && cmp -s $BI/$OLDID.img $W/old.img"
ok "status after accept: state=failed (the earlier 7.1.0-b), with its reason" "[ \"\$(st state)\" = failed ] && [ \"\$(st reason)\" = no-verdict ]"
ok "glassine-hibernate's check: nothing to refuse (the running image is the current one)" "[ -z \"\$(gs_kernel_refusal $K $W/cmdline 7.1.0-a)\" ]"

# --- rollback (Story 3.3): a cut write first, then one without an image to keep --
cp $K $W/k0
GLASSINE_BI_AFTER_BODY='kill -9 $$' $B rollback 2>/dev/null
ok "a cut rollback write (killed after the body): writing set, the slot has no header" "[ \"\$(kv writing)\" = $OLDID ] && [ \"\$(kv writing_op)\" = rollback ] && [ \"\$(head -c 8 $W/defslot | tr -d '\\000')\" = '' ] && [ \"\$(kv current)\" = 7.1.0-a ]"
ok "status: state=writing, default_slot=bad" "[ \"\$(st state)\" = writing ] && [ \"\$(st default_slot)\" = bad ]"
ok "while writing is set: install, rollback, cancel, accept, retry refused" "! $B install 7.1.0-b --dtb dev1@aaaa --initramfs c1 2>/dev/null && ! $B rollback 2>/dev/null && ! $B cancel 2>/dev/null && ! $B accept 2>/dev/null && ! $B retry 2>/dev/null"
ok "glassine-hibernate's check: refused while writing is set" "gs_kernel_refusal $K $W/cmdline 7.1.0-a | grep -q 'unfinished'"
rm -f $W/run/*                                  # a reboot: /run is empty
boot $OLDID
ok "a boot of the image being written: state=finishing" "[ \"\$(st state)\" = finishing ]"
cpy
ok "promote on that finishing boot: the cut slot written again, the rollback completed" "inc $B promote 2>/dev/null && holds $W/c/defslot $OLDID && [ \"\$(ck current)\" = 6.0.0-old ] && [ \"\$(ck current_img)\" = $OLDID ] && [ \"\$(ck previous)\" = 7.1.0-a ] && [ \"\$(ck previous_img)\" = $IDA ] && [ -z \"\$(ck writing)\$(ck writing_op)\" ] && grep -q 'writing it again' $W/log"
boot $IDA; cp $W/k0 $K                          # the main state: the write undone by hand
ok "rollback with no image on the default slot to keep: written anyway, logged" "$B rollback >$W/out 2>/dev/null && holds $W/defslot $OLDID && grep -q 'holds no image to keep' $W/log"
ok "rollback: current and previous swapped" "[ \"\$(kv current)\" = 6.0.0-old ] && [ \"\$(kv current_img)\" = $OLDID ] && [ \"\$(kv previous)\" = 7.1.0-a ] && [ \"\$(kv previous_img)\" = $IDA ] && [ -z \"\$(kv writing)\" ]"
ok "glassine-hibernate's check: refused after the rollback (this boot runs the other image)" "gs_kernel_refusal $K $W/cmdline 7.1.0-a | grep -q 'next boot runs kernel image $OLDID'"
gs_update $K candidate=7.1.0-b candidate_img=$IDB tries=1; cp $K $W/k1; corrupt 2
ok "a failed rollback with a candidate set: exit 1, the old image back, state/kernel as before" "! $B rollback >/dev/null 2>&1 && holds $W/defslot $OLDID && same $K $W/k1"
corrupt 0
boot $OLDID
ok "rollback again: back to 7.1.0-a" "$B rollback >$W/out 2>&1 && holds $W/defslot $IDA && [ \"\$(kv current_img)\" = $IDA ] && [ \"\$(kv previous_img)\" = $OLDID ]"
ok "... the candidate cancelled with it, said" "[ -z \"\$(kv candidate)\$(kv candidate_img)\$(kv tries)\$(kv requested)\" ] && grep -q 'kernel candidate 7.1.0-b cancelled' $W/out"

# --- retry a failed candidate (Story 3.6) ---------------------------------------
boot $IDA
ok "retry the failed 7.1.0-b: its image on the test slot again, candidate, failed cleared" "$B retry >/dev/null 2>&1 && holds $W/testslot $IDB && [ \"\$(kv candidate_img)\" = $IDB ] && [ \"\$(kv tries)\" = 1 ] && [ -z \"\$(kv failed)\$(kv failed_img)\" ] && [ -z \"\$(gs_kv $BI/$IDB.manifest reason)\" ]"

# --- accept: a read-back mismatch, then a failed write put back from RAM, then a
# restore that fails too (FR-009) ------------------------------------------------
boot $IDB; corrupt 1
ok "accept with one read-back mismatch: the retry writes it, accepted" "$B accept 2>/dev/null && holds $W/defslot $IDB && [ \"\$(kv current_img)\" = $IDB ] && [ \"\$(kv previous_img)\" = $IDA ] && grep -q 'read-back failed (try 1)' $W/log"
ok "the seed's image is gone once nothing names it" "[ ! -e $BI/$OLDID.img ] && [ -e $BI/$OLDID.manifest ]"
boot $IDB
ok "no --dtb: the current image's device tree" "[ \"\$(gs_kv $BI/$IDB.manifest dtb)\" = dev1@bbbb ] && $B install 7.1.0-a --initramfs c1 >/dev/null 2>&1 && [ \"\$(gs_kv $BI/\$(kv candidate_img).manifest dtb)\" = dev1@bbbb ]"
IDC=$(kv candidate_img)
boot $IDC; corrupt 2; cp $K $W/k0
ok "accept, both tries fail: exit 1, the old image back from RAM" "! $B accept 2>/dev/null && holds $W/defslot $IDB && [ -z \"\$(kv writing)\$(kv writing_op)\" ]"
ok "... the candidate failed (default slot write), the rest as before" "[ \"\$(kv failed_img)\" = $IDC ] && [ \"\$(gs_kv $BI/$IDC.manifest reason)\" = 'default slot write' ] && [ \"\$(kv current_img)\" = $IDB ] && [ \"\$(kv previous_img)\" = $IDA ] && [ -z \"\$(kv candidate)\" ]"
$B retry >/dev/null 2>&1; corrupt 4
ok "accept, the write and the restore fail: exit 1, writing stays" "! $B accept 2>/dev/null && [ \"\$(kv writing)\" = $IDC ] && [ \"\$(kv writing_op)\" = accept ] && [ \"\$(kv current_img)\" = $IDB ]"
ok "status on that boot: state=writing, default_slot=bad" "[ \"\$(st state)\" = writing ] && [ \"\$(st default_slot)\" = bad ]"
ok "glassine-hibernate's check: refused" "gs_kernel_refusal $K $W/cmdline 7.1.0-a | grep -q 'unfinished'"
corrupt 0

# --- promote, writing set (FR-010), in copies: accept's write and its restore
# failed above, the default slot holds neither image ------------------------------
rm -f $W/run/*                                  # a reboot
boot $IDC
ok "a finishing boot: state=finishing" "[ \"\$(st state)\" = finishing ]"
cpy
ok "promote on a finishing boot, the slot doesn't match: written again, the accept completed" "inc $B promote >/dev/null 2>&1 && holds $W/c/defslot $IDC && [ \"\$(ck current)\" = 7.1.0-a ] && [ \"\$(ck current_img)\" = $IDC ] && [ \"\$(ck previous)\" = 7.1.0-b ] && [ \"\$(ck previous_img)\" = $IDB ]"
ok "... the candidate keys, requested, writing cleared; the notice says so" "[ -z \"\$(ck candidate)\$(ck candidate_img)\$(ck tries)\$(ck requested)\$(ck writing)\$(ck writing_op)\" ] && grep -q '7.1.0-a is now the default' $W/run/glassine-bootimg.notice"
boot $IDB; cpy
ok "writing set, another glassine.img=, the slot doesn't match: written again, completed" "inc $B promote >/dev/null 2>&1 && holds $W/c/defslot $IDC && [ \"\$(ck current_img)\" = $IDC ] && [ -z \"\$(ck writing)\" ]"
cpy; dd if=$BI/$IDC.img of=$W/c/defslot conv=notrunc 2>/dev/null; : > $W/log
ok "writing set, another glassine.img=, the slot matches: completed without a write" "inc $B promote >/dev/null 2>&1 && [ \"\$(ck current_img)\" = $IDC ] && [ -z \"\$(ck writing)\" ] && grep -q 'holds image $IDC: completing accept' $W/log && ! grep -q 'writing it again' $W/log"
cpy; gs_kernel_cancel $W/c/sys/state/kernel      # glassine-deploy's cancel-first doesn't check writing
ok "writing_op=accept with the candidate cancelled meanwhile: completed from the image's record" "inc $B promote >/dev/null 2>&1 && holds $W/c/defslot $IDC && [ \"\$(ck current)\" = 7.1.0-a ] && [ \"\$(ck current_img)\" = $IDC ] && [ \"\$(ck previous_img)\" = $IDB ] && [ -z \"\$(ck writing)\" ]"
cpy; dd if=$BI/$IDC.img of=$W/c/defslot conv=notrunc 2>/dev/null; gs_update $W/c/sys/state/kernel writing_op=frob; cp $W/c/sys/state/kernel $W/c/k0
ok "an unknown writing_op: exit 1, writing stays, nothing else written" "! inc $B promote >/dev/null 2>&1 && cmp -s $W/c/sys/state/kernel $W/c/k0"
cpy; corrupt 2; cp $W/c/sys/state/kernel $W/c/k0
ok "the write again fails: exit 1, writing stays, state unchanged" "! inc $B promote >/dev/null 2>&1 && cmp -s $W/c/sys/state/kernel $W/c/k0 && grep -q 'writing the default slot again failed' $W/log"
ok "... status: state=writing, default_slot=bad" "[ \"\$(inc $B status 2>/dev/null | sed -n 's/^state=//p')\" = writing ] && inc $B status 2>/dev/null | grep -qx default_slot=bad"
corrupt 0
cpy; rm $W/c/sys/state/bootimg/$IDC.img
ok "the image to write again is gone: exit 1, writing stays" "! inc $B promote >/dev/null 2>&1 && [ \"\$(ck writing)\" = $IDC ]"
rm -rf $W/c

# --- state format, lock, usage --------------------------------------------------
gs_update $K writing= writing_op=; cp $K $W/k0
echo version=2 > $SYS/state/format
ok "a newer state format: install, cancel, status exit 3, nothing written" "$B install 7.1.0-b --dtb dev1@aaaa --initramfs c1 2>/dev/null; a=\$?; $B cancel 2>/dev/null; b=\$?; $B status >/dev/null 2>&1; [ \$a\$b\$? = 333 ] && cmp -s $K $W/k0"
echo version=1 > $SYS/state/format
gs_update $BI/$IDB.manifest format=2
ok "a newer image record: rollback exit 3" "boot $IDB; gs_update $K previous_img=$IDB; $B rollback 2>/dev/null; r=\$?; cp $W/k0 $K; [ \$r = 3 ]"
gs_update $BI/$IDB.manifest format=1
( exec 9>>$SYS/state/.lock; flock -n 9 && : > $W/held && sleep 5 ) &
while [ ! -e $W/held ]; do sleep 0.1; done
ok "the lock held: exit 6, nothing written" "$B cancel 2>/dev/null; [ \$? = 6 ] && cmp -s $K $W/k0"
wait; rm -f $W/held
# --- the trial (Story 2), on the main state ----------------------------------------
# the state as left above (writing cleared by hand): the default slot gets
# the current image back, the candidate is 7.1.0-a on the test slot. What the
# initramfs and the kernel's boot leave: the booted deployment, the mounts.
echo '130.00 1.00' > $W/uptime; mkdir -p $W/rundir; echo d1 > $W/rundir/booted
MOD='overlay /lib/modules/7.1.0-a btrfs ro,relatime 0 0'
printf 'overlay / overlay ro,relatime 0 0\noverlay /var overlay ro,relatime 0 0\n%s\n' "$MOD" > $W/mounts.bad
printf 'overlay / overlay ro,relatime 0 0\noverlay /etc overlay rw,relatime 0 0\noverlay /var overlay rw,relatime 0 0\n%s\n' "$MOD" > $W/mounts
grep -v /lib/modules $W/mounts > $W/mounts.nomod
export GLASSINE_BI_RUN_DIR=$W/rundir GLASSINE_BI_UNAME=7.1.0-a GLASSINE_BI_MOUNTS=$W/mounts
dd if=$BI/$IDB.img of=$W/defslot conv=notrunc 2>/dev/null
boot $IDB
ok "the trial's start: current 7.1.0-b on the default slot, candidate 7.1.0-a on the test slot" "holds $W/defslot $IDB && holds $W/testslot $IDC && [ \"\$(kv current_img)\" = $IDB ] && [ \"\$(kv candidate_img)\" = $IDC ] && [ \"\$(kv tries)\" = 1 ]"
$B reboot-test 2>/dev/null; cp $K $W/k0
ok "promote on the boot that ran reboot-test: nothing failed, nothing written" "$B promote 2>/dev/null && cmp -s $K $W/k0 && grep -q 'reboot into the trial of $IDC is under way' $W/log"
rm -f $W/run/glassine-bootimg.requested         # a later boot: the reboot never reached the candidate
ok "requested = the candidate, tries=1, a boot of another image: failed, no-boot, requested cleared" "$B promote 2>/dev/null && [ \"\$(kv failed_img)\" = $IDC ] && [ \"\$(gs_kv $BI/$IDC.manifest reason)\" = no-boot ] && [ -z \"\$(kv candidate)\$(kv requested)\" ] && holds $W/defslot $IDB"
ok "... status: state=failed, reason=no-boot" "[ \"\$(st state)\" = failed ] && [ \"\$(st reason)\" = no-boot ]"
$B retry >/dev/null 2>&1; gs_update $K requested=0123abcd
ok "a stale requested (another image): cleared, logged, nothing failed" "$B promote 2>/dev/null && [ -z \"\$(kv requested)\" ] && [ \"\$(kv candidate_img)\" = $IDC ] && [ \"\$(kv tries)\" = 1 ] && [ -z \"\$(kv failed)\" ] && grep -q 'requested=0123abcd is stale' $W/log"
ok "a candidate at tries=1 on another boot: no verdict, it waits" "$B promote 2>/dev/null && [ \"\$(kv candidate_img)\" = $IDC ] && grep -q 'waits for its trial' $W/log"
gs_update $K tries=0
ok "a candidate at tries=0 on another boot: failed, no-verdict" "$B promote 2>/dev/null && [ \"\$(kv failed_img)\" = $IDC ] && [ \"\$(gs_kv $BI/$IDC.manifest reason)\" = no-verdict ] && [ -z \"\$(kv candidate)\" ]"
$B retry >/dev/null 2>&1; boot $IDC; gs_update $K tries=0 requested=     # the initramfs took the try
ok "the trial fails its health check: failed with the reason, the default slot untouched" "GLASSINE_BI_HEALTH='echo sick; false' $B promote 2>/dev/null && [ \"\$(kv failed_img)\" = $IDC ] && [ \"\$(gs_kv $BI/$IDC.manifest reason)\" = 'health: sick' ] && holds $W/defslot $IDB && [ \"\$(kv current_img)\" = $IDB ] && [ -z \"\$(kv writing)\" ]"
$B retry >/dev/null 2>&1; gs_update $K requested=$IDC; : > $W/log       # the initramfs took no try (the lock was held)
cpy
ok "a trial whose try wasn't taken: requested cleared and logged, the verdict still given" "inc env GLASSINE_BI_HEALTH=true $B promote >/dev/null 2>&1 && holds $W/c/defslot $IDC && [ \"\$(ck current_img)\" = $IDC ] && [ -z \"\$(ck requested)\$(ck failed)\" ] && grep -q 'took no try' $W/log"
gs_update $K requested=
# a trial that didn't run the system it must prove: failed, the default slot untouched
tr_fail() { [ "$(gs_kv $W/c/sys/state/bootimg/$IDC.manifest reason)" = "health: $1" ] && holds $W/c/defslot $IDB && [ "$(ck current_img)" = $IDB ] && [ "$(ck failed_img)" = $IDC ]; }
cpy; echo bare:b1 > $W/rundir/booted
ok "a trial that boots bare fails its verdict, whatever health says" "inc env GLASSINE_BI_HEALTH=true $B promote 2>/dev/null && tr_fail 'bare boot (bare:b1): userdata or the deployment did not come up'"
cpy; echo d9 > $W/rundir/booted
ok "a trial that fell back to another deployment fails its verdict" "inc env GLASSINE_BI_HEALTH=true $B promote 2>/dev/null && tr_fail 'booted d9, not the current deployment d1'"
cpy; rm $W/rundir/booted
ok "a trial with no booted deployment recorded fails its verdict" "inc env GLASSINE_BI_HEALTH=true $B promote 2>/dev/null && tr_fail 'the booted deployment is not recorded'"
echo d1 > $W/rundir/booted; cpy
ok "a trial without its modules bound fails its verdict" "inc env GLASSINE_BI_HEALTH=true GLASSINE_BI_MOUNTS=$W/mounts.nomod $B promote 2>/dev/null && tr_fail 'no modules bound for 7.1.0-a'"
rm -rf $W/c
$B retry >/dev/null 2>&1; gs_update $K tries=0
ok "during the trial: an install is deferred" "$B install 6.0.0-old --initramfs c1 >/dev/null 2>&1 && [ \"\$(kv deferred)\" = 6.0.0-old ]"
# today's health() itself: / is a read-only bind in this layout, the binds are read-write
cpy
ok "health() in this layout: /var read-only fails the trial (var-not-rw)" "inc env GLASSINE_BI_UPTIME=$W/uptime GLASSINE_BI_MOUNTS=$W/mounts.bad GLASSINE_BI_HOOKS=$W/nohooks $B promote 2>/dev/null && [ \"\$(gs_kv $W/c/sys/state/bootimg/$IDC.manifest reason)\" = 'health: var-not-rw' ]"
rm -rf $W/c
# the packer as promote's deferred install runs it: is the state lock free there?
cat > $W/packlock <<PY
import fcntl, os, sys
f = open('$SYS/state/.lock', 'a')
try:
    fcntl.flock(f, fcntl.LOCK_EX | fcntl.LOCK_NB)
    open('$W/lockfree', 'w').close()
except OSError:
    pass
f.close()
os.execv(sys.executable, [sys.executable, '/p/lib/glassine-bootimg-pack'] + sys.argv[1:])
PY
# ... and is it taken once? (released and taken again, another writer gets in between)
mkdir -p $W/bin; printf '#!/bin/sh\necho x >> %s/flocks\nexec busybox flock "$@"\n' $W > $W/bin/flock; chmod +x $W/bin/flock; : > $W/flocks
ok "a healthy trial (health(): / read-only, the binds read-write): accepted, the default slot = the candidate" "PATH=$W/bin:\$PATH GLASSINE_BI_PACK=$W/packlock GLASSINE_BI_UPTIME=$W/uptime GLASSINE_BI_MOUNTS=$W/mounts GLASSINE_BI_HOOKS=$W/nohooks $B promote >/dev/null 2>&1 && holds $W/defslot $IDC && [ \"\$(kv current)\" = 7.1.0-a ] && [ \"\$(kv current_img)\" = $IDC ] && [ \"\$(kv previous)\" = 7.1.0-b ] && [ \"\$(kv previous_img)\" = $IDB ] && [ -z \"\$(kv writing)\$(kv writing_op)\" ]"
ok "... the deferred install runs with the state lock held all the way" "[ -e $BI/\$(kv candidate_img).manifest ] && [ ! -e $W/lockfree ] && [ \"\$(wc -l < $W/flocks)\" = 1 ]"
IDD=$(kv candidate_img)
ok "... then the deferred release installed: the candidate, deferred cleared" "[ \"\$(kv candidate)\" = 6.0.0-old ] && [ -n \"$IDD\" ] && holds $W/testslot $IDD && [ \"\$(kv tries)\" = 1 ] && [ -z \"\$(kv deferred)\$(kv deferred_dtb)\$(kv deferred_initramfs)\" ]"
boot $IDD; gs_update $K tries=0
$B install 7.1.0-b --initramfs c1 --dtb dev1@bbbb >/dev/null 2>&1; $B cancel >/dev/null 2>&1
ok "cancel during a trial with a deferred release: promote gives no verdict, the release waits" "$B promote 2>/dev/null && [ -z \"\$(kv candidate)\$(kv failed)\" ] && [ \"\$(kv deferred)\" = 7.1.0-b ] && holds $W/defslot $IDC && grep -q 'waits for a boot of the default kernel' $W/log"
boot $IDC
ok "... the next boot (the default kernel): promote installs it, with its device tree" "$B promote >/dev/null 2>&1 && [ \"\$(kv candidate)\" = 7.1.0-b ] && [ \"\$(gs_kv $BI/\$(kv candidate_img).manifest dtb)\" = dev1@bbbb ] && [ -z \"\$(kv deferred)\" ]"
bset HANDOFF ''; gs_update $K deferred=7.1.0-a deferred_dtb=dev1@aaaa deferred_initramfs=c1; cp $K $W/k0
ok "a deferred release while kernel updates are paused: it stays deferred" "! $B promote 2>/dev/null && cmp -s $K $W/k0"
bset HANDOFF bootpart-test
gs_update $K deferred=6.0.0-old; corrupt 2; rm -f $W/run/glassine-bootimg.notice
ok "a deferred install that fails: exit 1, its keys cleared, the notice says so" "! $B promote 2>/dev/null && [ -z \"\$(kv deferred)\$(kv deferred_dtb)\$(kv deferred_initramfs)\" ] && grep -q 'Kernel 6.0.0-old could not be installed' $W/run/glassine-bootimg.notice"
corrupt 0
# --- kernels: every kernel this board can still start (the removal of unused module sets)
# packimg OUT KERNELFILE: a boot image of this board with that kernel
packimg() { python3 /p/lib/glassine-bootimg-pack $W/board.conf "$2" $SYS/boot/dtb/dev1@aaaa.dtb $SYS/boot/initramfs/c1.cpio.gz "$1" >/dev/null; }
kl() { inc $B kernels 2>$W/kerr; }
cpy
ok "kernels: the running kernel, state/kernel's releases and images, the default slot's kernel (read from its image)" "kl > $W/kout && grep -qx '7.1.0-a running' $W/kout && grep -qx \"\$(ck current) current\" $W/kout && grep -qx \"\$(gs_kv $W/c/sys/state/bootimg/\$(ck current_img).manifest release) current_img\" $W/kout && grep -qx '7.1.0-a default-slot' $W/kout"
ok "kernels: with bootpart-test the test slot's kernel too" "grep -q ' test-slot\$' $W/kout"
ok "kernels: reads only (the state lock held by another writer, nothing written)" "cp -a $W/c/sys $W/c.before && ( exec 9>>$W/c/sys/state/.lock; flock -n 9 && kl >/dev/null ) && diff -r $W/c.before $W/c/sys >/dev/null && cmp -s $W/c/defslot $W/defslot"
rm -rf $W/c.before
gs_update $W/c/sys/state/kernel failed=7.1.0-b deferred=6.0.0-old
ok "kernels: a failed kernel (retry can try it again) and a deferred one" "kl | grep -qx '7.1.0-b failed' && kl | grep -qx '6.0.0-old deferred'"
mv $W/c/sys/state/kernel $W/c/kernel.save
ok "kernels: no state/kernel on a raw-slot board (no kernel ever installed by this tool): the running kernel and the default slot's, no record roles" "kl > $W/kout && grep -qx '7.1.0-a running' $W/kout && grep -qx '7.1.0-a default-slot' $W/kout && ! grep -qE ' (current|previous|candidate|failed|deferred)(_img)?\$' $W/kout && [ ! -s $W/kerr ]"
mv $W/c/kernel.save $W/c/sys/state/kernel
CI=$(ck current_img); sed -i '/^release=/d' $W/c/sys/state/bootimg/$CI.manifest
ok "kernels: an image record a key names without a release: exit 1, said" "! kl >/dev/null && grep -q \"image record $CI (current_img) names no release\" $W/kerr"
cpy; dd if=/dev/zero of=$W/c/defslot bs=4096 count=1 conv=notrunc 2>/dev/null
ok "kernels: a default slot with no boot image (a cut write): exit 1, said" "! kl >/dev/null && grep -q 'default slot .* holds no boot image' $W/kerr"
printf 'no banner here' | gzip > $W/nob.gz; packimg $W/nob.img $W/nob.gz; cp $W/nob.img $W/c/defslot
ok "kernels: a default slot whose kernel names no release: exit 1, said" "! kl >/dev/null && grep -q 'kernel release can.t be read' $W/kerr"
printf 'junk Linux version 7.9.9-plain (gcc) #1 junk' > $W/plain.k; packimg $W/plain.img $W/plain.k; cp $W/plain.img $W/c/defslot
ok "kernels: the default slot's kernel has no module set (a misread release?): exit 1, said" "! kl >/dev/null && grep -q 'kernel 7.9.9-plain has no module set' $W/kerr"
mkdir -p $W/c/sys/modules/7.9.9-plain
ok "kernels: an uncompressed kernel's release read" "kl | grep -qx '7.9.9-plain default-slot'"
cp $W/nob.img $W/c/testslot
ok "kernels: a test slot whose kernel can't be read: exit 1" "! kl >/dev/null && grep -q 'test slot .* kernel release can.t be read' $W/kerr"
dd if=/dev/zero of=$W/c/testslot bs=4096 count=1 conv=notrunc 2>/dev/null
ok "kernels: an empty test slot names nothing" "kl > $W/kout && ! grep -q test-slot $W/kout"
bset HANDOFF ''
ok "kernels: no hand-off (kernel updates paused): the default slot's kernel, the test slot not read" "cp $W/nob.img $W/c/testslot && kl | grep -qx '7.9.9-plain default-slot'"
bset DEFAULT_DEV ''
ok "kernels: a board with no default slot: exit 1, said" "! GLASSINE_BI_SYSTEM=$W/c/sys GLASSINE_BI_DEFAULT_DEV= $B kernels >/dev/null 2>$W/kerr && grep -q 'names no DEFAULT_DEV' $W/kerr"
bset DEFAULT_DEV /dev/disk/by-partlabel/defslot
bset HANDOFF frob
ok "kernels: an unknown hand-off: exit 1" "! kl >/dev/null && grep -q \"unknown HANDOFF 'frob'\" $W/kerr"
bset HANDOFF bootpart-test
ok "usage: exit 2" "$B frob 2>/dev/null; a=\$?; $B status x 2>/dev/null; [ \$a\$? = 22 ]"
ok "no temp files left in /run" "[ -z \"\$(ls $W/run | grep -v -e notice -e started)\" ]"

echo "--- log"; cat $W/log
[ $fails = 0 ] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }
