#!/bin/sh
set -u
W=/w; mkdir -p $W && mount -t tmpfs -o size=300m tmpfs $W
. /p/lib/glassine-state.sh
. /p/lib/glassine-root.sh
fails=0
HD=home
ok() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi; }
LOOPS=''
loop() {    # loop FILE [-r]: attach it, LOOP = the device
    LOOP=$(losetup -f) || return 1
    [ -b "$LOOP" ] || mknod "$LOOP" b 7 "${LOOP#/dev/loop}" || return 1
    losetup ${2:-} "$LOOP" "$1" && LOOPS="$LOOPS $LOOP"
}
gr_log() { echo "glassine-root: $*" >> $W/log; }

# --- the partitions: a btrfs system partition, an ext4 userdata that must stay unopened
truncate -s 256M $W/sys.img; mkfs.btrfs -q $W/sys.img
truncate -s 32M $W/ud.img; mke2fs -q -F -t ext4 -b 4096 $W/ud.img
loop $W/sys.img; SD=$LOOP
mkdir -p $W/m; mount -t btrfs $SD $W/m
S=$W/m
mkdir -p $S/bases $S/modules $S/state
btrfs -q subvolume create $S/bases/b1
B=$S/bases/b1
mkdir -p $B/etc/init.d $B/etc/runlevels/default $B/etc/runlevels/boot $B/$HD/user $B/root $B/var/lib $B/var/tmp $B/usr/local $B/opt $B/lib/modules $B/lib/firmware $B/run
mkdir -p $B/bin; cp /bin/busybox $B/bin/; cp /lib/ld-musl-*.so.1 $B/lib/
for a in sh sleep echo; do ln -s busybox $B/bin/$a; done
echo base > $B/etc/hostname
for n in glassine-powerd na1-powerd sshd; do : > $B/etc/init.d/$n; ln -s /etc/init.d/$n $B/etc/runlevels/default/$n; done
echo 'seed' > $B/$HD/user/.profile
btrfs property set -ts $B ro true
btrfs -q subvolume create $S/modules/7.3.0; mkdir -p $S/modules/7.3.0/kernel; echo ko > $S/modules/7.3.0/kernel/x.ko
btrfs property set -ts $S/modules/7.3.0 ro true
echo version=1 > $S/state/format
printf 'current=d1\nprevious=\ncandidate=\ntries=0\n' > $S/state/deploy
sync; umount $W/m
losetup -d $SD; LOOPS=''
# the trial's device: attached read-only, as the init's force_ro makes it
loop $W/sys.img -r; SD=$LOOP
SUM_SYS=$(sha256sum $W/sys.img | cut -d' ' -f1); SUM_UD=$(sha256sum $W/ud.img | cut -d' ' -f1)
R=$W/root

# --- gr_boot_trial ----------------------------------------------------------------
ok "gr_boot_trial: the base on a tmpfs upper" "gr_boot_trial $SD $R 7.3.0 b1 && [ \"\$GR_BOOTED\" = bare:b1 ]"
ok "the system partition is mounted read-only, no state read: its mount is ro" "! sh -c 'echo x > $R.sys/state/x' 2>/dev/null && awk -v m=$R.sys '\$2 == m { split(\$4, o, \",\"); r = o[1] } END { exit r != \"ro\" }' /proc/mounts"
ok "userdata is not mounted (no .ud, no ext4 mount of any kind)" "! grep -q ' ext4 ' /proc/mounts && ! mountpoint -q $R.ud"
ok "/ is read-only" "! sh -c 'echo x > $R/newfile' 2>/dev/null && ! sh -c 'echo x > $R/usr/bin-new' 2>/dev/null"
ok "/etc, /var, /usr/local, /opt, /home and /root are writable" "echo e > $R/etc/new && echo v > $R/var/lib/new && echo l > $R/usr/local/new && echo o > $R/opt/new && echo h > $R/$HD/user/new && echo r > $R/root/new"
ok "the writes land in the tmpfs upper and nowhere else" "[ -e $R.tmp/upper/etc/new ] && [ -e $R.tmp/upper/var/lib/new ] && [ -e $R.tmp/upper/$HD/user/new ] && [ -e $R.tmp/upper/root/new ] && [ \"\$(stat -f -c %T $R.tmp)\" = tmpfs ]"
ok "/home keeps the base's own files (seed) under the writes" "[ \"\$(cat $R/$HD/user/.profile)\" = seed ]"
ok "the kernel's modules are bound read-only" "[ \"\$(cat $R/lib/modules/7.3.0/kernel/x.ko)\" = ko ] && ! sh -c 'echo x > $R/lib/modules/7.3.0/kernel/y.ko' 2>/dev/null"
ok "/var/tmp shared, nothing from userdata (storage: vartmp only)" "[ \"\$(echo \"\$GR_STORAGE\")\" = \"vartmp=\$GR_VARTMP\" ]"
# the init's own function, taken from it
awk '/^trial_inject\(\) \{/ { f = 1 } /^root_release\(\) \{/ { f = 0 } f' /p/initramfs/init > $W/inject.sh
log() { echo "log: $*" >> $W/log; }
. $W/inject.sh
trial_inject $R.rw 7
ok "trial_inject: the return service is in the boot runlevel, executable, with the minutes read from the marker" "[ -x $R.rw/etc/init.d/glassine-trial ] && [ -L $R.rw/etc/runlevels/boot/glassine-trial ] && grep -q 'return_min=' $R.rw/etc/init.d/glassine-trial && sh -n $R.rw/etc/init.d/glassine-trial"
ok "trial_inject: the power daemons are not started (removed from their runlevel), the rest stays" "[ ! -e $R.rw/etc/runlevels/default/glassine-powerd ] && [ ! -L $R.rw/etc/runlevels/default/na1-powerd ] && [ -L $R.rw/etc/runlevels/default/sshd ]"
ok "trial_inject: the base is untouched (the entries are whiteouts in the upper)" "[ -L $R.sys/bases/b1/etc/runlevels/default/glassine-powerd ] && [ -c $R.tmp/upper/etc/runlevels/default/glassine-powerd ]"
# the return that does not depend on OpenRC: a process in the new root, a short pad here
awk '/^trial_floor\(\) \{/ { f = 1 } /^root_release\(\) \{/ { f = 0 } f' /p/initramfs/init > $W/floor.sh
. $W/floor.sh
GLASSINE_INIT_TRIAL_PAD=2 GLASSINE_INIT_TRIAL_REBOOT='echo floor > /var/floor-marker' trial_floor $R 0
ok "trial_floor: nothing at once" "[ ! -e $R/var/floor-marker ]"
sleep 4
ok "trial_floor: the process in the new root ran its reboot command after the pad (here: a marker in /var)" "[ \"\$(cat $R/var/floor-marker 2>/dev/null)\" = floor ] && [ -e $R.tmp/upper/var/floor-marker ]"
GR_TRIAL="${GR_TRIAL}return_min=7
"
ok "gr_carry: /run/glassine/trial holds the kind, the base and the minutes; booted names the bare base" "gr_carry $R && [ \"\$(cat $R/run/glassine/booted)\" = bare:b1 ] && grep -qx kind=bare $R/run/glassine/trial && grep -qx base=b1 $R/run/glassine/trial && grep -qx return_min=7 $R/run/glassine/trial"
ok "gr_carry: the system partition moved to /run/glassine/system, still read-only" "! sh -c 'echo x > $R/run/glassine/system/x' 2>/dev/null"
gr_boot_umount $R 2>/dev/null; umount $R/run/glassine/system $R/run/glassine/root $R/run/glassine/bare $R/run 2>/dev/null
gr_umount $R; umount -l $R/run/glassine/system $R/run/glassine/root $R/run/glassine/bare $R/run 2>/dev/null
# --- what is refused before anything is mounted --------------------------------------
for bad in '' ../b1 .hidden 'b 1' nope; do
    ok "gr_boot_trial base '$bad': 1, nothing left mounted" "! gr_boot_trial $SD $R 7.3.0 '$bad' && ! grep -q ' $R' /proc/mounts && ! grep -q ' $R.sys' /proc/mounts"
done
ok "the system partition and userdata are byte for byte what they were" "[ \"\$(sha256sum $W/sys.img | cut -d' ' -f1)\" = \"$SUM_SYS\" ] && [ \"\$(sha256sum $W/ud.img | cut -d' ' -f1)\" = \"$SUM_UD\" ]"

# --- the tools -----------------------------------------------------------------------
T=$W/trial-marker
export GLASSINE_TRIAL=$T
run() { sh "/p/sbin/$@" >$W/out 2>&1 </dev/null; echo $?; }
conf=$W/deploy.conf; : > $conf; export GLASSINE_DEPLOY_CONF=$conf GLASSINE_DEPLOY_LIB=/p/lib/glassine-state.sh
refused() { # refused TOOL ARGS: exit 75 with the marker, and not 75 without it
    rm -f $T; _r0=$(run "$@"); : > $T; _r1=$(run "$@"); rm -f $T
    [ "$_r1" = 75 ] && [ "$_r0" != 75 ] && grep -q 'trial boot' $W/out
}
noop() { # noop TOOL ARGS: exit 0 and says so with the marker
    : > $T; _r=$(run "$@"); rm -f $T
    [ "$_r" = 0 ] && grep -q 'trial boot' $W/out
}
ok "glassine-deploy: reset, stage, select, accept, switch, restart, remove, receive refused" "for c in 'reset' 'stage x' 'select x' 'accept x' 'switch' 'restart' 'remove x' 'receive x' 'rollback' 'publish' 'pin x' 'bases b1 x' 'init x'; do refused glassine-deploy \$c || { echo \"  not refused: \$c\"; exit 1; }; done"
ok "glassine-deploy: the readers still run (not refused): status, list, bases" "for c in status list bases; do : > $T; r=\$(run glassine-deploy \$c); rm -f $T; [ \"\$r\" != 75 ] || exit 1; done"
ok "glassine-deploy-accept: a no-op" "noop glassine-deploy-accept"
ok "glassine-switch-hook: a no-op" "noop glassine-switch-hook"
ok "glassine-device-seed: a no-op" "noop glassine-device-seed"
ok "glassine-hibernate: refused, whatever the word" "for c in status hibernate prepare; do refused glassine-hibernate \$c || exit 1; done"
ok "glassine-bootimg: promote a no-op; install, reboot-test, retry, cancel, accept, rollback refused" "noop glassine-bootimg promote && for c in 'install 7.3.0' reboot-test retry cancel accept rollback; do refused glassine-bootimg \$c || exit 1; done"
ok "glassine-bootimg: status and kernels are read-only (not refused)" "for c in status kernels; do : > $T; r=\$(run glassine-bootimg \$c); rm -f $T; [ \"\$r\" != 75 ] || exit 1; done"
ok "glassine-loader-mark: healthy and shutdown no-ops; request, display-sync, deploys refused" "noop glassine-loader-mark healthy && noop glassine-loader-mark shutdown && for c in 'request menu' display-sync deploys 'request clear'; do refused glassine-loader-mark \$c || exit 1; done"
ok "glassine-loader-mark: has-record, can-request, restart-check are questions (not refused)" "for c in has-record 'can-request menu' restart-check; do : > $T; r=\$(run glassine-loader-mark \$c); rm -f $T; [ \"\$r\" != 75 ] || exit 1; done"
ok "glassine-loader-update, glassine-splash-store, glassine-boot-raw: refused" "for c in glassine-loader-update 'glassine-splash-store override --leave' 'glassine-boot-raw init x'; do refused \$c || exit 1; done"
ok "no marker: the tools behave as before (no 'trial boot' in the usage of glassine-bootimg)" "rm -f $T; run glassine-bootimg bogus >/dev/null; ! grep -q 'trial boot' $W/out"

for l in $LOOPS; do losetup -d "$l" 2>/dev/null; done
cd /; umount $W 2>/dev/null
[ $fails = 0 ] && echo "ALL PASS" || { echo "$fails FAILED"; exit 1; }
