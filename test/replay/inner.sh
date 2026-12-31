#!/bin/sh
set -u
W=/w; mkdir -p $W && mount -t tmpfs -o size=2g tmpfs $W
G=/p/sbin/glassine-deploy
export GLASSINE_DEPLOY_LAYER=$W/glassine-layer
cc -O2 -o $GLASSINE_DEPLOY_LAYER /p/src/glassine-layer.c || { echo "FAIL glassine-layer does not build"; exit 1; }
. /p/lib/glassine-state.sh
. /p/lib/glassine-root.sh
fails=0
ok() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi; }
P=media/glassine
loop() {
    LOOP=$(losetup -f) || return 1
    [ -b "$LOOP" ] || mknod "$LOOP" b 7 "${LOOP#/dev/loop}" || return 1
    losetup "$LOOP" "$1"
}
truncate -s 512M $W/sys.img; mkfs.btrfs -q $W/sys.img
truncate -s 600M $W/ud.img; mke2fs -q -F -t ext4 $W/ud.img
loop $W/sys.img; SD=$LOOP; loop $W/ud.img; UDEV=$LOOP
mkdir -p $W/sysmnt $W/udmnt $W/run
mount -t btrfs "$SD" $W/sysmnt && mount -t ext4 "$UDEV" $W/udmnt || { echo "FAIL cannot mount"; exit 1; }
S=$W/sysmnt U=$W/udmnt/$P
mkdir -p $S/bases $S/state $U/deployments
cat > $W/deploy.conf <<CONF
SYSTEM_DEV=$SD
SYSTEM_MNT=$S
USERDATA_DEV=$UDEV
USERDATA_MNT=$W/udmnt
USERDATA_PREFIX=$P
RUN_DIR=$W/run
CONF
export GLASSINE_DEPLOY_CONF=$W/deploy.conf GLASSINE_DEPLOY_LIB=/p/lib/glassine-state.sh
st() { $G status --porcelain | sed -n 2p | tr '\t' '\n' | sed -n "s/^$1=//p"; }

# two bases: a small real Alpine with less; b2 only differs by a marker
btrfs -q subvolume create $S/bases/b1; X=$S/bases/b1
mkdir -p $X/etc/apk/keys; cp -a /etc/apk/keys/. $X/etc/apk/keys/; cp /etc/apk/repositories $X/etc/apk/
apk --root $X --initdb --no-progress -q add alpine-baselayout busybox busybox-binsh apk-tools alpine-keys musl less >/dev/null 2>&1 || { echo "FAIL the base does not build"; exit 1; }
printf 'root:*:1::::::\n' > $X/etc/shadow; mkdir -p $X/usr/share/glassine; echo /etc/hostname > $X/usr/share/glassine/migrate.list
# a package's own list in each base: b1's names state the running system has, b2's
# names state of a package that comes with the update
mkdir -p $X/usr/share/glassine/migrate.d; echo /etc/old-pkg-state > $X/usr/share/glassine/migrate.d/old.list
btrfs property set -ts $X ro true
btrfs -q subvolume snapshot $X $S/bases/b2; echo two > $S/bases/b2/etc/base-marker
echo /var/lib/new-pkg-state > $S/bases/b2/usr/share/glassine/migrate.d/new.list; btrfs property set -ts $S/bases/b2 ro true
echo version=1 > $S/state/format
printf 'current=c1\nprevious=\ncandidate=\ntries=0\n' > $S/state/deploy
D=$U/deployments/c1; mkdir -p $D/build $D/switch $D/work; printf 'base=b1\nkind=install\n' > $D/meta
# b2 and b3 take turns as the staged base; a kept deployment on b2 (the last failed one)
# keeps b2 when a stage on b3 removes the unused bases
mkdir -p $U/deployments/hold; printf 'base=b2\nkind=update\n' > $U/deployments/hold/meta; gs_update $S/state/deploy failed=hold

# the running deployment: its merged root, as the running system sees it
R=$W/root; gr_mount_overlay $R "$S/bases/b1" $D/switch $D/work || { echo "FAIL no overlay"; exit 1; }
echo c1 > $W/run/booted; export GLASSINE_DEPLOY_ROOT=$R
mount --bind /dev $R/dev; mount -t proc proc $R/proc; cp /etc/resolv.conf $R/etc/resolv.conf
ua() { chroot $R /sbin/apk --no-progress --cache-dir /var/cache/apk "$@" >/dev/null 2>&1; }
newest() { for i in "$U"/deployments/*; do case "${i##*/}" in c1|hold) ;; *) echo "${i##*/}" ;; esac; done; }
clear_staged() { for i in $(newest); do rm -rf "${U:?}/deployments/$i"; done; gs_update $S/state/deploy staged= candidate= tries=0; }
nomnt() { ! grep -q "replay\." /proc/mounts && ! for i in "$W"/run/replay.*; do [ -e "$i" ] && echo x; done | grep -q x; }

ok "nothing changed: stage has an empty build layer, no replay" "$G stage b2 --yes >$W/o 2>&1 && ! grep -q replaying $W/o && [ -z \"\$(ls -A $U/deployments/\$(st staged)/build)\" ]"
clear_staged

mkdir -p $R/var/cache/apk; ua update; ua add tree; ua del less
ok "the user's change on the running system" "[ -x $R/usr/bin/tree ] && ! grep -qx 'P:less' $R/lib/apk/db/installed"
ok "stage: replays add and remove" "$G stage b2 --yes >$W/o 2>&1 && grep -q 'add tree' $W/o && grep -q 'remove less' $W/o"
N=$(st staged); B=$U/deployments/$N/build
ok "stage: the package is in the build layer, the live root untouched" "[ -x $B/usr/bin/tree ] && [ -e $R/usr/bin/tree ] && nomnt"
ok "stage: the world of the build layer" "grep -qw tree $B/etc/apk/world && ! grep -qw less $B/etc/apk/world"
ok "stage: no resolv.conf or empty /run left in the build layer" "[ ! -e $B/run/resolv.conf ] && [ -z \"\$(ls -A $B/run 2>/dev/null)\" ]"
ok "packages of the staged deployment: derived the same" "$G packages $N --porcelain | grep -q 'change=added	entry=tree' && $G packages $N --porcelain | grep -q 'change=removed	entry=less'"
echo kept > $R/etc/old-pkg-state; mkdir -p $R/var/lib; echo kept > $R/var/lib/new-pkg-state; echo junk > $R/etc/not-listed
ok "switch: the candidate's root has the replay on the new base" "$G switch >/dev/null 2>&1 && [ \"\$(st candidate)\" = $N ] && gr_merged_ro $S $U/deployments/$N $W/v && [ -x $W/v/usr/bin/tree ] && ! grep -qx 'P:less' $W/v/lib/apk/db/installed && [ \"\$(cat $W/v/etc/base-marker)\" = two ]"
ok "switch: the packages' lists of the old deployment and of the new base are carried, nothing else" "[ \"\$(cat $W/v/etc/old-pkg-state)\" = kept ] && [ \"\$(cat $W/v/var/lib/new-pkg-state)\" = kept ] && [ ! -e $W/v/etc/not-listed ]"
umount $W/v 2>/dev/null; clear_staged; rm -f $R/etc/old-pkg-state $R/var/lib/new-pkg-state $R/etc/not-listed

ok "--no-replay: the bare base" "$G stage b2 --no-replay --yes >/dev/null 2>&1 && [ -z \"\$(ls -A $U/deployments/\$(st staged)/build)\" ]"
clear_staged

ok "offline: the cached package and lists do it" "unshare -n $G stage b2 --yes >$W/o 2>&1 && [ -x $U/deployments/\$(st staged)/build/usr/bin/tree ]"
clear_staged

cp $R/etc/apk/world $W/world; echo nonesuch-package-x >> $R/etc/apk/world
ok "a package that no longer resolves: exit 7, nothing staged, nothing left" "$G stage b2 --yes >$W/o 2>&1; [ \$? = 7 ] && [ -z \"\$(st staged)\" ] && [ -z \"\$(newest)\" ] && nomnt && grep -q 'without NAME' $W/o"
ok "--without NAME: staged without it" "$G stage b2 --without nonesuch-package-x --yes >$W/o 2>&1 && grep -q 'leaving out nonesuch-package-x' $W/o && [ -x $U/deployments/\$(st staged)/build/usr/bin/tree ]"
clear_staged; cp $W/world $R/etc/apk/world

# an entry the user changed (here a version constraint; on a device, a local file's
# checksum pin): the plain base entry shows as removed, the changed one as added.
# --without keeps the base's entry, the package stays
ua add 'less>=0.1'
ok "--without NAME of a changed entry: the base's entry stays, the package stays" "$G stage b2 --without less --yes >$W/o 2>&1 && grep -q 'keeping the base.s less' $W/o && ! grep -q 'remove less' $W/o && gr_merged_ro $S $U/deployments/\$(st staged) $W/v && grep -qx less $W/v/etc/apk/world && grep -qx 'P:less' $W/v/lib/apk/db/installed"
umount $W/v 2>/dev/null; clear_staged; ua del less; cp $W/world $R/etc/apk/world

# exact pins (name=version, an earlier `apk add name=version`): a new base that has that
# version or a newer one takes over, its own entry stays (a pin never takes a package
# below the base it is replayed on)
ua add less; cp $R/etc/apk/world $W/world
LV=$(awk -F: '$1 == "P" { p = $2 } $1 == "V" && p == "less" { print $2; exit }' $R/lib/apk/db/installed)
ua add "less=$LV"
ok "a pin the new base has (equal): it goes, said, the base's entry stays, nothing removed" "grep -qx \"less=$LV\" $R/etc/apk/world && $G stage b2 --yes >$W/o 2>&1 && grep -q \"your pin less=$LV goes\" $W/o && ! grep -q 'remove less' $W/o && gr_merged_ro $S $U/deployments/\$(st staged) $W/v && grep -qx less $W/v/etc/apk/world && ! grep -q '^less=' $W/v/etc/apk/world && grep -A1 -x 'P:less' $W/v/lib/apk/db/installed | grep -qx \"V:$LV\""
umount $W/v 2>/dev/null; clear_staged
sed -i "s/^less=.*/less=0.1-r0/" $R/etc/apk/world
ok "a pin below the new base: it goes, staged (no exit 7, nothing goes down)" "$G stage b2 --yes >$W/o 2>&1 && grep -q 'your pin less=0.1-r0 goes' $W/o && [ -n \"\$(st staged)\" ]"
clear_staged
sed -i "s/^less=.*/less=999.0-r0/" $R/etc/apk/world
ok "a pin above the new base: replayed (here it doesn't resolve: exit 7, nothing staged)" "$G stage b2 --yes >$W/o 2>&1; [ \$? = 7 ] && ! grep -q 'your pin' $W/o && [ -z \"\$(st staged)\" ] && nomnt"
clear_staged; cp $W/world $R/etc/apk/world
ua add tree; TV=$(awk -F: '$1 == "P" { p = $2 } $1 == "V" && p == "tree" { print $2; exit }' $R/lib/apk/db/installed); ua add "tree=$TV"
ok "a pin of a package the new base doesn't have: replayed as it is" "$G stage b2 --yes >$W/o 2>&1 && ! grep -q 'your pin' $W/o && grep -qx \"tree=$TV\" $U/deployments/\$(st staged)/build/etc/apk/world"
clear_staged; cp $W/world $R/etc/apk/world
# a base whose package is newer than what the replay makes of it (here b3 says its less
# is 9999.0-r0, the user's entry less<9999 asks for less): not silently, exit 7
btrfs -q subvolume snapshot $S/bases/b1 $S/bases/b3
sed -i '/^P:less$/,/^$/s/^V:.*/V:9999.0-r0/' $S/bases/b3/lib/apk/db/installed; btrfs property set -ts $S/bases/b3 ro true
ua add 'less<9999'
ok "a replay that takes a package below the new base's version: exit 7, named, nothing staged" "$G stage b3 --yes >$W/o 2>&1; [ \$? = 7 ] && grep -q 'goes below base b3: less 9999.0-r0 -> ' $W/o && [ -z \"\$(st staged)\" ] && nomnt"
ok "... --accept-downgrades: staged" "$G stage b3 --accept-downgrades --yes >/dev/null 2>&1 && [ -n \"\$(st staged)\" ]"
clear_staged; ua add less; cp $W/world $R/etc/apk/world

echo '@mine http://127.0.0.1:9/nothing' >> $R/etc/apk/repositories
ok "a repository the user added comes along" "$G stage b2 --yes >$W/o 2>&1 && grep -qF '@mine http://127.0.0.1:9/nothing' $U/deployments/\$(st staged)/build/etc/apk/repositories"
clear_staged; sed -i '/@mine/d' $R/etc/apk/repositories

cp $R/lib/apk/db/installed $W/inst
sed -i '/^P:busybox$/,/^$/s/^V:.*/V:99.0-r0/' $R/lib/apk/db/installed
ok "a version that would go down: exit 7, named, nothing staged" "$G stage b2 --yes >$W/o 2>&1; [ \$? = 7 ] && grep -q 'goes down: busybox 99.0-r0' $W/o && [ -z \"\$(st staged)\" ] && nomnt"
ok "--accept-downgrades: staged" "$G stage b2 --accept-downgrades --yes >/dev/null 2>&1 && [ -n \"\$(st staged)\" ]"
clear_staged; cp $W/inst $R/lib/apk/db/installed

# a replay staged from a deployment that is not the booted one (the recovery): its view is
# read-only, the cache must still be writable (apk update and the downloads)
echo recovery > $W/run/booted; rm -rf $R/var/cache/apk/*
ok "not the booted deployment: the replay downloads into a writable cache and installs" "$G stage b2 --yes >$W/o 2>&1 && grep -q 'add tree' $W/o && [ -x $U/deployments/\$(st staged)/build/usr/bin/tree ] && nomnt"
ok "not the booted deployment: no cache directory left in the new deployment, none mounted" "[ ! -e $U/deployments/\$(st staged)/apk-cache ] && ! grep -q 'apk-cache' /proc/mounts"
clear_staged; echo c1 > $W/run/booted

# the user's own repository keys come along; one the new base lists as retired doesn't, also
# not under another name. b4: b1 with such a list
ls /etc/apk/keys/*.pub | head -n 1 > $W/k; { cat "$(cat $W/k)"; echo; } > $R/etc/apk/keys/mine.rsa.pub; { cat "$(cat $W/k)"; echo; echo; } > $R/etc/apk/keys/old.rsa.pub
cp $R/etc/apk/keys/old.rsa.pub $R/etc/apk/keys/renamed.rsa.pub
ok "keys: without a list every key of the system before comes along" "$G stage b2 --yes >$W/o 2>&1 && [ -e $U/deployments/\$(st staged)/build/etc/apk/keys/mine.rsa.pub ] && [ -e $U/deployments/\$(st staged)/build/etc/apk/keys/old.rsa.pub ]"
clear_staged; btrfs -q subvolume snapshot $S/bases/b1 $S/bases/b4
{ echo '# retired'; echo "$(sha256sum < $R/etc/apk/keys/old.rsa.pub | cut -d ' ' -f 1)  glassine-old"; } > $S/bases/b4/usr/share/glassine/retired-apk-keys; btrfs property set -ts $S/bases/b4 ro true
ok "keys: a retired one stays behind, said, the user's own comes along" "$G stage b4 --yes >$W/o 2>&1 && B=$U/deployments/\$(st staged)/build && [ -x \$B/usr/bin/tree ] && [ -e \$B/etc/apk/keys/mine.rsa.pub ] && [ ! -e \$B/etc/apk/keys/old.rsa.pub ] && [ ! -e \$B/etc/apk/keys/renamed.rsa.pub ] && grep -q 'leaving out the retired package key old.rsa.pub' $W/o"
clear_staged; rm -f $R/etc/apk/keys/mine.rsa.pub $R/etc/apk/keys/old.rsa.pub $R/etc/apk/keys/renamed.rsa.pub

. /p/test/replay/room.sh

umount $R/proc $R/dev $R; umount $S $W/udmnt; losetup -d $SD; losetup -d $UDEV; cd /; umount $W
echo "$fails failed"
[ "$fails" = 0 ]
