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
mkdir -p $B/etc/skel $B/etc/glassine; echo skel > $B/etc/skel/.profile
echo 'root:x:0:0:root:/root:/bin/sh' > $B/etc/passwd; echo 'root:x:0:' > $B/etc/group; chmod 640 $B/etc/passwd
: > $B/etc/init.d/glassine-first-start; : > $B/etc/init.d/svc-home; : > $B/etc/init.d/keepme
for n in glassine-first-start svc-home keepme; do ln -s /etc/init.d/$n $B/etc/runlevels/boot/$n; done
for n in glassine-powerd svc-power sshd; do : > $B/etc/init.d/$n; ln -s /etc/init.d/$n $B/etc/runlevels/default/$n; done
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
TRIAL_MASK='svc-power svc-home absent-one' trial_inject $R.rw 7
ok "trial_inject: the return service is in the boot runlevel, executable, with the minutes read from the marker" "[ -x $R.rw/etc/init.d/glassine-trial ] && [ -L $R.rw/etc/runlevels/boot/glassine-trial ] && grep -q 'return_min=' $R.rw/etc/init.d/glassine-trial && sh -n $R.rw/etc/init.d/glassine-trial"
is_stub() { grep -q 'not run in a trial' "$R.rw/etc/init.d/$1" && grep -q 'start() { return 0; }' "$R.rw/etc/init.d/$1"; }
ok "trial_inject: the power daemons, the first start and TRIAL_MASK's services do nothing and succeed" "is_stub glassine-powerd && is_stub svc-power && is_stub glassine-first-start && is_stub svc-home && [ ! -e $R.rw/etc/init.d/absent-one ]"
ok "trial_inject: they stay in their runlevels (a service that needs one still starts); the rest is the base's own" "[ -L $R.rw/etc/runlevels/default/glassine-powerd ] && [ -L $R.rw/etc/runlevels/boot/svc-home ] && [ ! -s $R.rw/etc/init.d/keepme ] && [ -L $R.rw/etc/runlevels/default/sshd ]"
ok "trial_inject: the base is untouched (the stubs are copies in the upper)" "[ ! -s $R.sys/bases/b1/etc/init.d/glassine-powerd ] && [ -s $R.tmp/upper/etc/init.d/glassine-powerd ]"
# --- the account state the launcher appends (gr_trial_state)
S1=$W/state; mkdir -p $S1/etc/dropbear $S1/etc/appcfg $S1/etc/glassine $S1/etc/runlevels/default $S1/root/.ssh $S1/var/lib/dbus
printf 'root:x:0:0:root:/root:/bin/sh\nuser:x:1000:1001:u:/%s/user:/bin/sh\nglassine-setup:x:101:101::/var/lib/glassine/setup-home:/bin/sh\n' "$HD" > $S1/etc/passwd
printf 'root:x:0:\nuser:x:1001:\n' > $S1/etc/group
echo 'user:$6$hash::0:::::' > $S1/etc/shadow; chmod 600 $S1/etc/shadow
echo hostkey > $S1/etc/dropbear/dropbear_ed25519_host_key; echo ssh-ed25519 AAAA > $S1/root/.ssh/authorized_keys; chmod 700 $S1/root/.ssh; chmod 600 $S1/root/.ssh/authorized_keys
echo 'rotation=0' > $S1/etc/appcfg/eink.conf; ln -s /etc/init.d/extra $S1/etc/runlevels/default/extra
printf 'language=de\npacks=office\nnetwork=wifi\n' > $S1/etc/glassine/setup.conf; echo mid > $S1/etc/machine-id
ETC_MODE=$(stat -c %a $R.rw/etc)
gr_trial_state $R.rw $S1
ok "gr_trial_state: the accounts, host keys, authorized_keys, settings and runlevel links are in the root" "grep -q '^user:x:1000:' $R/etc/passwd && [ -s $R/etc/shadow ] && [ -s $R/etc/dropbear/dropbear_ed25519_host_key ] && [ -s $R/root/.ssh/authorized_keys ] && [ -s $R/etc/appcfg/eink.conf ] && [ -L $R/etc/runlevels/default/extra ] && [ \"\$(cat $R/etc/machine-id)\" = mid ]"
ok "gr_trial_state: modes kept (shadow 600, authorized_keys 600 in a 700 directory); the base's /etc keeps its mode" "[ \"\$(stat -c %a $R/etc/shadow)\" = 600 ] && [ \"\$(stat -c %a $R/root/.ssh)\" = 700 ] && [ \"\$(stat -c %a $R/root/.ssh/authorized_keys)\" = 600 ] && [ \"\$(stat -c %a $R.rw/etc)\" = $ETC_MODE ]"
ok "gr_trial_state: the account's home is empty on the tmpfs, owned by it, seeded from /etc/skel" "[ \"\$(stat -c %u:%g $R/$HD/user)\" = 1000:1001 ] && [ \"\$(cat $R/$HD/user/.profile)\" = skel ] && [ \"\$(stat -c %u:%g $R/$HD/user/.profile)\" = 1000:1001 ] && [ -e $R.tmp/upper/$HD/user/.profile ] && [ \"\$(ls -A $R/home | tr '\\n' ' ')\" = 'user ' ]"
ok "gr_trial_state: nothing for the first-run setup to ask (setup.conf ends with network=skipped and packs=)" "[ \"\$(tail -n 2 $R/etc/glassine/setup.conf | tr '\\n' ' ')\" = 'network=skipped packs= ' ] && grep -qx language=de $R/etc/glassine/setup.conf"
ok "gr_trial_state: nothing of it reached the base or userdata" "[ ! -e $R.sys/bases/b1/etc/shadow ] && [ \"\$(cat $R.sys/bases/b1/$HD/user/.profile)\" = seed ] && ! mountpoint -q $R.ud"
rm -rf $R.rw/$HD/user
S2=$W/state2; mkdir -p $S2/etc; printf 'root:x:0:0:root:/root:/bin/sh\n' > $S2/etc/passwd; : > $W/log
gr_trial_state $R.rw $S2
ok "gr_trial_state: no desktop account in the carried passwd: said, no home made, setup.conf still has nothing to ask" "grep -q 'no desktop account' $W/log && [ ! -e $R/$HD/user ] && grep -qx network=skipped $R/etc/glassine/setup.conf"
rm -f $R.rw/etc/glassine/setup.conf; : > $W/log
gr_trial_state $R.rw $W/nonexistent
ok "gr_trial_state: no archive: nothing changed, said, 0" "[ \$? = 0 ] && grep -q 'no account state' $W/log && [ ! -e $R/etc/glassine/setup.conf ]"
gr_trial_state $R.rw $S2
ok "gr_trial_state: a system with no setup.conf gets one with nothing to ask" "[ \"\$(sed -n 2,3p $R/etc/glassine/setup.conf | tr '\\n' ' ')\" = 'network=skipped packs= ' ]"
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
run() { _t=$1; shift; sh "/p/sbin/$_t" "$@" >$W/out 2>&1 </dev/null; echo $?; }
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
