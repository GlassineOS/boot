#!/bin/sh
# Runs in the privileged Alpine container (test.sh). See test.sh.
set -u
W=/w; mkdir -p $W && mount -t tmpfs -o size=1g tmpfs $W
G=/p/sbin/glassine-deploy
. /p/lib/glassine-state.sh
fails=0
ok() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi; }
P=media/glassine
PORT=18099
loop() {
    LOOP=$(losetup -f) || return 1
    [ -b "$LOOP" ] || mknod "$LOOP" b 7 "${LOOP#/dev/loop}" || return 1
    losetup "$LOOP" "$1"
}

# ---- the publisher: a pool with bases b1..b4 (b2 on b1, ...), a full stream of each and a delta
# of each on its parent, www/ served over HTTP
truncate -s 512M $W/pub.img; mkfs.btrfs -q $W/pub.img; loop $W/pub.img; PL=$LOOP
mkdir -p $W/pub $W/www; mount -t btrfs "$PL" $W/pub || { echo "FAIL publisher pool"; exit 1; }
mkbase() { # NAME PARENT
    if [ -n "$2" ]; then btrfs -q subvolume snapshot $W/pub/$2 $W/pub/$1; btrfs property set -ts $W/pub/$1 ro false
    else btrfs -q subvolume create $W/pub/$1; fi
    mkdir -p $W/pub/$1/etc; printf 'root:x:0:0::/root:/bin/sh\n' > $W/pub/$1/etc/passwd; echo "$1" > $W/pub/$1/etc/marker
    dd if=/dev/urandom of=$W/pub/$1/blob bs=1k count=${3:-256} 2>/dev/null
    # kb: a base that needs a kernel feature (its base.manifest, as the images' build writes it)
    [ "$1" != kb ] || { mkdir -p $W/pub/kb/usr/share/glassine; printf 'format=1\nneeds=feat-x\n' > $W/pub/kb/usr/share/glassine/base.manifest; }
    btrfs property set -ts $W/pub/$1 ro true
    btrfs send -q -f $W/www/$1.full $W/pub/$1
    [ -z "$2" ] || btrfs send -q -p $W/pub/$2 -f $W/www/$1.delta $W/pub/$1
}
mkbase b1 '' 64; mkbase b2 b1 3072; mkbase b3 b2 64; mkbase b4 b3 64
mkbase off0 '' 64
mkbase kb '' 64
pu() { btrfs subvolume show $W/pub/$1 | sed -n 's/^[[:space:]]*UUID:[[:space:]]*//p' | head -n 1; }
parent_of() { case $1 in b2) echo b1 ;; b3) echo b2 ;; b4) echo b3 ;; *) echo ;; esac; }

minisign -G -W -f -p $W/k.pub -s $W/k.sec >/dev/null 2>&1
minisign -G -W -f -p $W/bad.pub -s $W/bad.sec >/dev/null 2>&1
URL=http://127.0.0.1:$PORT
ent() { # NAME FULL(yes|no) : one channel entry
    _e="{\"base\":\"$1\",\"uuid\":\"$(pu $1)\",\"parent\":\"$(parent_of $1)\""
    if [ -f $W/www/$1.delta ]; then
        _e="$_e,\"delta\":{\"url\":\"$URL/$1.delta\",\"size\":$(stat -c %s $W/www/$1.delta),\"sha256\":\"$(sha256sum $W/www/$1.delta | cut -d ' ' -f 1)\"}"
    fi
    if [ "$2" = yes ]; then
        _e="$_e,\"full\":{\"url\":\"$URL/$1.full\",\"size\":$(stat -c %s $W/www/$1.full),\"sha256\":\"$(sha256sum $W/www/$1.full | cut -d ' ' -f 1)\"}"
    fi
    printf '%s}' "$_e"
}
chan() { # SERIAL NAMES… (newest first): signs with k.sec
    _s=$1; shift; _l='' _first=yes
    for _n in "$@"; do _l="$_l${_l:+,}$(ent $_n $_first)"; _first=no; done
    printf '{"format":1,"target":"testdev","channel":"stable","serial":%s,"published":"2026-12-11T00:00:00Z","bases":[%s]}\n' "$_s" "$_l" > $W/www/channel.json
    rm -f $W/www/channel.json.minisig
    minisign -S -s $W/k.sec -m $W/www/channel.json -x $W/www/channel.json.minisig >/dev/null 2>&1
}
python3 /p/test/update/server.py $W/www $PORT $W/http.log & SRV=$!
sleep 1

# ---- the device: a system pool (btrfs), userdata (ext4), the running base's root with its
# target and channel key
truncate -s 512M $W/sys.img; mkfs.btrfs -q $W/sys.img
truncate -s 256M $W/ud.img; mke2fs -q -F -t ext4 $W/ud.img
loop $W/sys.img; SD=$LOOP; loop $W/ud.img; UDEV=$LOOP
mkdir -p $W/sysmnt $W/udmnt $W/run $W/root/usr/share/glassine/keys/channel
mount -t btrfs "$SD" $W/sysmnt && mount -t ext4 "$UDEV" $W/udmnt || { echo "FAIL cannot mount"; exit 1; }
S=$W/sysmnt U=$W/udmnt/$P
echo testdev > $W/root/usr/share/glassine/target
cp $W/k.pub $W/root/usr/share/glassine/keys/channel/test.pub
cat > $W/deploy.conf <<CONF
SYSTEM_DEV=$SD
SYSTEM_MNT=$S
USERDATA_DEV=$UDEV
USERDATA_MNT=$W/udmnt
USERDATA_PREFIX=$P
RUN_DIR=$W/run
UPDATE_CHANNEL_URL=$URL/channel.json
CONF
export GLASSINE_DEPLOY_CONF=$W/deploy.conf GLASSINE_DEPLOY_LIB=/p/lib/glassine-state.sh GLASSINE_DEPLOY_ROOT=$W/root
export GLASSINE_DEPLOY_UPDATE_SIG_SLEEP=0 GLASSINE_DEPLOY_POWER=$W/power GLASSINE_DEPLOY_NMCLI=/nonexistent
mkdir -p $S/bases $S/state $U/deployments $W/power
echo c1 > $W/run/booted
st() { $G status --porcelain | sed -n 2p | tr '\t' '\n' | sed -n "s/^$1=//p"; }

# reset_dev BASE: the device runs BASE (received from its full stream) and nothing else
reset_dev() {
    for b in $S/bases/*; do [ -d "$b" ] && btrfs -q subvolume delete "$b" >/dev/null; done
    rm -rf $U/deployments $U/update $S/state/update $W/run/update-check $W/run/update.*; mkdir -p $U/deployments/c1 $U/deployments/c1/build $U/deployments/c1/switch $U/deployments/c1/work
    btrfs receive -q -f $W/www/$1.full $S/bases
    printf 'base=%s\nkind=install\n' "$1" > $U/deployments/c1/meta
    echo version=1 > $S/state/format
    printf 'current=c1\nprevious=\ncandidate=\ntries=0\nstaged=\n' > $S/state/deploy
    rm -f $W/http.log $W/cut $W/udmnt/junk
}
# snap: what "unchanged" means (state, the bases, the deployments)
snap() { { cat $S/state/deploy; ls $S/bases; ls $U/deployments; } | sha256sum | cut -d ' ' -f 1; }
upd() { $G update "$@" >$W/o 2>$W/e; }
res() { sed -n "s/^$1=//p" $W/run/update-check; }
staged_base() { sed -n 's/^base=//p' "$U/deployments/$(st staged)/meta"; }

# --- one delta
reset_dev b1; chan 10 b2 b1
s0=$(snap)
ok "check: one delta, porcelain" "upd --check --porcelain && grep -q 'type=update.*result=available.*path=deltas.*steps=1' $W/o && grep -q 'type=step.*kind=delta.*base=b2' $W/o"
ok "check: writes nothing" "[ \"\$(snap)\" = $s0 ] && [ ! -e $W/run/update-check ] && [ ! -e $S/state/update ] && [ ! -e $U/update ]"
ok "check --record writes only the result file" "upd --check --record && [ \"\$(res result)\" = available ] && [ \"\$(res steps)\" = 1 ] && [ \"\$(snap)\" = $s0 ] && [ ! -e $S/state/update ]"
ok "update by one delta: staged on b2, b1 kept" "upd --yes && [ \"\$(staged_base)\" = b2 ] && [ -d $S/bases/b2 ] && [ -d $S/bases/b1 ]"
ok "the result file says staged" "[ \"\$(res result)\" = staged ] && [ \"\$(res staged)\" = b2 ] && [ \"\$(res serial)\" = 10 ] && [ \"\$(res mode)\" = manual ]"
ok "the serial is kept in the state, the download is gone" "[ \"\$(gs_kv $S/state/update serial)\" = 10 ] && [ -z \"\$(ls $U/update)\" ]"
ok "nothing new: up to date (staged)" "upd --yes && grep -q 'up to date (staged)' $W/o && [ \"\$(res result)\" = up-to-date ]"

# --- chain of three
reset_dev b1; chan 11 b4 b3 b2 b1
ok "check: three deltas" "upd --check --porcelain && grep -q 'steps=3' $W/o"
ok "update by a chain of three: b4 staged, the deltas fetched in order (b2, b3 are unused afterwards: the clean-up takes them)" "upd --yes && [ \"\$(staged_base)\" = b4 ] && [ \"\$(grep -o 'b[234].delta' $W/http.log | tr '\n' ' ')\" = 'b2.delta b3.delta b4.delta ' ]"
ok "chain: the second run is up to date" "upd --yes && [ \"\$(res result)\" = up-to-date ]"

# --- full stream from off the chain
reset_dev off0; chan 12 b4 b3 b2 b1
ok "check: off the chain = the full stream" "upd --check --porcelain && grep -q 'path=full.*steps=1' $W/o && grep -q 'kind=full' $W/o"
ok "update from off the chain: full b4 staged" "upd --yes && [ \"\$(staged_base)\" = b4 ] && [ -d $S/bases/off0 ]"

# --- resume of an interrupted download
reset_dev b1; chan 13 b2 b1
s0=$(snap)
echo 100000 > $W/cut
upd --yes; rc=$?
ok "interrupted: exit 1, the partial kept, nothing staged" "[ $rc = 1 ] && [ \"\$(snap)\" = $s0 ] && [ -n \"\$(ls $U/update/*.part 2>/dev/null)\" ]"
sz=$(stat -c %s $U/update/*.part 2>/dev/null)
upd --yes
ok "resumed by a range request, then staged" "[ \"\$(staged_base)\" = b2 ] && grep -q \"b2.delta bytes=$sz-\" $W/http.log"

# --- a tampered channel, a channel signed by another key
reset_dev b1; chan 14 b2 b1; s0=$(snap)
sed -i 's/"serial":14/"serial":15/' $W/www/channel.json
upd --yes; rc=$?
ok "tampered channel: exit 10, unchanged" "[ $rc = 10 ] && [ \"\$(snap)\" = $s0 ] && [ ! -e $S/state/update ] && [ \"\$(res reason)\" = signature ]"
ok "tampered channel: fetched 3 times (1 + 2 retries), then refused" "[ \$(grep -c 'GET /channel.json ' $W/http.log) = 3 ]"
chan 14 b2 b1; rm $W/www/channel.json.minisig; minisign -S -s $W/bad.sec -m $W/www/channel.json -x $W/www/channel.json.minisig >/dev/null 2>&1
upd --yes; rc=$?
ok "channel signed by an unknown key: exit 10, unchanged" "[ $rc = 10 ] && [ \"\$(snap)\" = $s0 ]"
cp $W/bad.pub $W/root/usr/share/glassine/keys/channel/new.pub
ok "a second key in the base: the other one verifies" "upd --check && grep -q available $W/o"
rm $W/root/usr/share/glassine/keys/channel/new.pub

# --- the publisher swaps channel.json and its signature one after the other: a new channel beside the old signature
reset_dev b1; chan 19 b2 b1; cp $W/www/channel.json.minisig $W/old.sig
chan 20 b2 b1; cp $W/www/channel.json.minisig $W/new.sig; cp $W/old.sig $W/www/channel.json.minisig
echo $W/new.sig > $W/swapsig
ok "a mismatched pair first, the right one on the retry: accepted, both files refetched" "upd --check && grep -q available $W/o && [ \$(grep -c 'GET /channel.json ' $W/http.log) = 2 ] && [ \$(grep -c 'GET /channel.json.minisig ' $W/http.log) = 2 ]"
rm -f $W/swapsig

# --- a channel for another target
reset_dev b1; chan 14 b2 b1; sed -i 's/testdev/other/' $W/www/channel.json; rm $W/www/channel.json.minisig
minisign -S -s $W/k.sec -m $W/www/channel.json -x $W/www/channel.json.minisig >/dev/null 2>&1
upd --yes; rc=$?
ok "a signed channel of another target: exit 10" "[ $rc = 10 ] && [ \"\$(res reason)\" = wrong-channel ]"

# --- a tampered stream
reset_dev b1; chan 16 b2 b1; s0=$(snap)
cp $W/www/b2.delta $W/b2.delta.good
printf 'X' | dd of=$W/www/b2.delta bs=1 seek=5000 conv=notrunc 2>/dev/null
upd --yes; rc=$?
ok "tampered stream: exit 10, unchanged, no file kept" "[ $rc = 10 ] && [ \"\$(snap)\" = $s0 ] && [ \"\$(res reason)\" = sha256 ] && [ -z \"\$(ls -A $U/update)\" ]"
cp $W/b2.delta.good $W/www/b2.delta

# --- a replayed older channel
reset_dev b1; chan 20 b2 b1; upd --yes
chan 19 b2 b1; reset_dev b1; printf 'serial=20\n' > $S/state/update; s0=$(snap)
upd --yes; rc=$?
ok "replayed older serial: exit 10, unchanged" "[ $rc = 10 ] && [ \"\$(snap)\" = $s0 ] && [ \"\$(res reason)\" = serial ] && [ \"\$(gs_kv $S/state/update serial)\" = 20 ]"
chan 20 b2 b1
ok "the same serial again is fine" "upd --check && grep -q available $W/o"

# --- a stream that receive refuses (valid sha, garbage) and one that is not the base named
reset_dev b1; chan 21 b2 b1; s0=$(snap)
head -c 5000 /dev/urandom > $W/www/b2.delta
chan 21 b2 b1
upd --yes; rc=$?
ok "a stream receive refuses: exit 10, unchanged" "[ $rc = 10 ] && [ \"\$(snap)\" = $s0 ] && [ \"\$(res reason)\" = receive ] && [ -z \"\$(ls -A $U/update)\" ]"
cp $W/b2.delta.good $W/www/b2.delta
reset_dev b1; chan 22 b2 b1
sed -i "s/\"uuid\":\"$(pu b2)\"/\"uuid\":\"$(pu b3)\"/" $W/www/channel.json; rm $W/www/channel.json.minisig
minisign -S -s $W/k.sec -m $W/www/channel.json -x $W/www/channel.json.minisig >/dev/null 2>&1
s0=$(snap)
upd --yes; rc=$?
ok "a base that is not the one the channel names: exit 10, removed again" "[ $rc = 10 ] && [ \"\$(snap)\" = $s0 ]"

# --- no room on userdata
reset_dev b1; chan 23 b2 b1; s0=$(snap)
avail=$(df -Pk $W/udmnt | awk 'NR == 2 { print $4 }')
fallocate -l $(( (avail - 400) * 1024 )) $W/udmnt/junk
upd --yes; rc=$?
ok "no room: exit 5, the missing amount said, unchanged" "[ $rc = 5 ] && grep -q 'KiB missing' $W/e && [ \"\$(snap)\" = $s0 ]"
ok "no room for the download: the result says how much is missing" "[ \"\$(res reason)\" = no-room ] && [ \"\$(res short_kib)\" -gt 0 ]"
rm -f $W/udmnt/junk

# --- no room for the packages: the base is small, the replay isn't
reset_dev b1; chan 23 b2 b1
cd_=$U/deployments/$(gs_kv $S/state/deploy current); mkdir -p $cd_/build/usr $cd_/build/lib/apk/db
dd if=/dev/urandom of=$cd_/build/usr/big bs=1k count=12000 2>/dev/null
printf 'P:big\nV:1-r0\nS:5000000\nI:12000000\n\n' > $cd_/build/lib/apk/db/installed
avail=$(df -Pk $W/udmnt | awk 'NR == 2 { print $4 }'); fallocate -l $(( (avail - 20000) * 1024 )) $W/udmnt/junk
upd --check --record --porcelain; rc=$?
ok "room: a check says before the download what is missing and what the packages weigh" "[ $rc = 0 ] && [ \"\$(res result)\" = available ] && [ \"\$(res short_kib)\" -gt 0 ] && [ \"\$(res package_bytes)\" = 5000000 ]"
mkdir -p $W/shim; printf '#!/bin/sh\necho "$*" >> %s/logged\n' $W > $W/shim/logger
chmod +x $W/shim/logger; rm -f $W/logged
PATH=$W/shim:$PATH upd --yes; rc=$?
ok "room: the stage's exit 5 is no-room with the amount, not 'stage'" "[ $rc = 5 ] && [ \"\$(res reason)\" = no-room ] && [ \"\$(res short_kib)\" -gt 0 ]"
ok "room: the reason is one line in the log" "grep -q 'update failed (no-room, exit 5).*KiB missing' $W/logged"
rm -f $W/udmnt/junk; upd --check --record
ok "room: with room the check says nothing is missing" "[ \"\$(res short_kib)\" = 0 ]"
rm -rf $cd_/build/usr $cd_/build/lib

# --- --auto: waits on a low battery, goes on at a good one or on the charger
reset_dev b1; chan 24 b2 b1; s0=$(snap)
mkdir -p $W/power/BAT0; echo Battery > $W/power/BAT0/type; echo 12 > $W/power/BAT0/capacity; echo Discharging > $W/power/BAT0/status
upd --auto --yes; rc=$?
ok "auto, battery 12 %: waits (exit 0), nothing downloaded" "[ $rc = 0 ] && [ \"\$(res result)\" = waiting ] && [ \"\$(res reason)\" = battery ] && [ \"\$(snap)\" = $s0 ] && ! grep -q '\.delta' $W/http.log"
ok "manual ignores the battery" "upd --yes && [ \"\$(staged_base)\" = b2 ]"
reset_dev b1
cat > $W/nmcli <<'NM'
#!/bin/sh
echo 'yes (guessed)'
NM
chmod +x $W/nmcli
GLASSINE_DEPLOY_NMCLI=$W/nmcli upd --auto --yes
ok "auto on a metered network: waits" "[ \"\$(res reason)\" = metered ] && [ -z \"\$(st staged)\" ]"
echo 80 > $W/power/BAT0/capacity
upd --auto --yes
ok "auto, battery 80 %: updates" "[ \"\$(staged_base)\" = b2 ] && [ \"\$(res mode)\" = auto ]"

# --- unstage: dropping a staged update declines it for --auto
reset_dev b1; chan 30 b2 b1
ok "unstage with nothing staged: exit 0, says so, no declined" "$G unstage --yes >$W/o 2>$W/e; [ \$? = 0 ] && grep -q 'nothing staged' $W/o && [ -z \"\$(gs_kv $S/state/update declined)\" ]"
upd --yes
sid=$(st staged)
ok "unstage: staged cleared, its layers gone, declined = its base" "$G unstage --yes >$W/o 2>$W/e && [ -z \"\$(st staged)\" ] && [ ! -e $U/deployments/$sid ] && [ \"\$(gs_kv $S/state/update declined)\" = b2 ] && [ \"\$(gs_kv $S/state/deploy current)\" = c1 ]"
rm -f $W/http.log
upd --auto --yes; rc=$?
ok "auto skips the declined base: skipped/declined, exit 0, nothing staged, nothing downloaded" "[ $rc = 0 ] && [ \"\$(res result)\" = skipped ] && [ \"\$(res reason)\" = declined ] && [ -z \"\$(st staged)\" ] && ! grep -q '\.delta\|\.full' $W/http.log"
:
ok "check still reports it (declined only holds the periodic job back)" "upd --check --porcelain && grep -q 'result=available' $W/o"
upd --yes
ok "a manual update installs it again and clears declined" "[ \"\$(staged_base)\" = b2 ] && [ -z \"\$(gs_kv $S/state/update declined)\" ]"
$G unstage --yes >/dev/null 2>&1; chan 31 b3 b2 b1
upd --auto --yes
ok "a newer base in the channel stages normally under --auto and clears declined" "[ \"\$(staged_base)\" = b3 ] && [ -z \"\$(gs_kv $S/state/update declined)\" ] && [ \"\$(res result)\" = staged ]"
# a rollback: the base gone back from isn't prepared again by the job, a person can have it
reset_dev b1; chan 41 b2 b1; upd --yes
n=$(st staged); cp -a $U/deployments/$n $U/deployments/n2; sed -i 's/^base=.*/base=b2/' $U/deployments/n2/meta
printf 'current=n2\nprevious=c1\ncandidate=\ntries=0\nstaged=\n' > $S/state/deploy; rm -rf $U/deployments/$n
$G rollback --yes >$W/o 2>$W/e
ok "rollback: previous starts next, the base gone back from is declined" "[ \"\$(st candidate)\" = c1 ] && [ \"\$(gs_kv $S/state/update declined)\" = b2 ]"
printf 'current=c1\nprevious=n2\ncandidate=\ntries=0\nstaged=\n' > $S/state/deploy
upd --auto --yes
ok "after it: the job leaves that update alone" "[ \"\$(res reason)\" = declined ] && [ -z \"\$(st staged)\" ]"
upd --yes
ok "after it: a person gets it" "[ \"\$(staged_base)\" = b2 ]"

# --- no channel for this device: not an error (exit 11), plain words, the detail in the log
reset_dev b1; chan 40 b2 b1
mkdir -p $W/root-old
s0=$(snap)
rc=0; GLASSINE_DEPLOY_ROOT=$W/root-old $G update --check --porcelain >$W/o 2>$W/e || rc=$?
ok "a base without the target marker: exit 11, result unavailable/no-target, nothing on stderr, nothing changed" "[ $rc = 11 ] && grep -q 'result=unavailable' $W/o && grep -q 'reason=no-target' $W/o && grep -q 'exit=11' $W/o && [ ! -s $W/e ] && [ \"\$(snap)\" = $s0 ]"
rc=0; GLASSINE_DEPLOY_ROOT=$W/root-old $G update --check --record >$W/o 2>$W/e || rc=$?
ok "the plain words, without the file names" "grep -qx 'glassine-deploy: no updates are published for this device yet' $W/o && ! grep -q 'usr/share' $W/o $W/e && [ \"\$(res result)\" = unavailable ] && [ \"\$(res exit)\" = 11 ]"
rc=0; GLASSINE_DEPLOY_ROOT=$W/root-old $G update --yes >$W/o 2>$W/e || rc=$?
ok "a manual update says the same, exit 11, nothing staged" "[ $rc = 11 ] && [ -z \"\$(st staged)\" ] && [ \"\$(snap)\" = $s0 ]"
mv $W/www/channel.json $W/www/channel.json.away; mv $W/www/channel.json.minisig $W/www/channel.json.minisig.away
rc=0; upd --check --porcelain || rc=$?
ok "a target whose channel is not published (404): exit 11, unavailable/no-channel" "[ $rc = 11 ] && grep -q 'result=unavailable' $W/o && grep -q 'reason=no-channel' $W/o && [ \"\$(snap)\" = $s0 ]"
rc=0; upd --auto --yes || rc=$?
ok "the periodic job's run says the same (exit 11), nothing downloaded" "[ $rc = 11 ] && [ \"\$(res result)\" = unavailable ] && [ \"\$(res mode)\" = auto ] && [ ! -e $S/state/update ]"
mv $W/www/channel.json.away $W/www/channel.json; mv $W/www/channel.json.minisig.away $W/www/channel.json.minisig
rc=0; sed "s|^UPDATE_CHANNEL_URL=.*|UPDATE_CHANNEL_URL=http://127.0.0.1:1/channel.json|" $W/deploy.conf > $W/deploy.conf.down
GLASSINE_DEPLOY_CONF=$W/deploy.conf.down $G update --check >$W/o 2>$W/e || rc=$?
ok "a server that cannot be reached is still an error (exit 1, network)" "[ $rc = 1 ] && grep -q 'cannot download the channel' $W/e"
upd --check
ok "the published channel is read again once it is there" "grep -q 'update available' $W/o"

# --- the kernel: a base that needs a feature the accepted kernel does not provide is received, not staged
reset_dev b1; chan 41 kb
mkdir -p $S/modules/kt; printf 'format=1\nfeatures=1\nprovides=feat-y\n' > $S/modules/kt/kernel.manifest
printf 'current=kt\nprevious=\n' > $S/state/kernel
rc=0; upd --yes || rc=$?
ok "kernel does not cover the base: exit 8, the base is received, nothing staged" "[ $rc = 8 ] && [ -d $S/bases/kb ] && [ -z \"\$(st staged)\" ] && [ \"\$(res result)\" = waiting ] && [ \"\$(res reason)\" = kernel ] && [ \"\$(res exit)\" = 8 ]"
rm -f $W/http.log; rc=0; upd --yes || rc=$?
ok "the next run does not download the base again and waits the same" "[ $rc = 8 ] && [ -z \"\$(st staged)\" ] && ! grep -q 'kb.full' $W/http.log"
printf 'format=1\nfeatures=1\nprovides=feat-y feat-x\n' > $S/modules/kt/kernel.manifest
rc=0; upd --yes || rc=$?
ok "once the accepted kernel provides it, the base is staged" "[ $rc = 0 ] && [ \"\$(staged_base)\" = kb ] && [ \"\$(res result)\" = staged ]"
rm -rf $S/modules $S/state/kernel

# --- one update at a time
reset_dev b1
( exec 8>>$W/run/update.lock; flock -n 8 && sleep 5 ) & LK=$!
sleep 1
upd --yes; rc=$?
ok "a second update while one runs: exit 6" "[ $rc = 6 ] && [ -z \"\$(st staged)\" ]"
kill $LK 2>/dev/null; wait $LK 2>/dev/null

# --- the periodic job's setting
cat > $W/fake-deploy <<'FD'
#!/bin/sh
echo "$*" >> /w/job.log
FD
chmod +x $W/fake-deploy
runjob() { GLASSINE_DEPLOY=$W/fake-deploy GLASSINE_UPDATE_SETTING=$W/setting GLASSINE_UPDATE_RUN=$W/jobrun sh /p/sbin/glassine-update-check --once; }
rm -f $W/setting $W/job.log; runjob
ok "job: no setting = automatic" "[ \"\$(cat $W/job.log)\" = 'update --auto --yes' ]"
echo notify > $W/setting; rm $W/job.log; runjob
ok "job: notify = check and record" "[ \"\$(cat $W/job.log)\" = 'update --check --record' ]"
echo off > $W/setting; rm $W/job.log; runjob
ok "job: off = nothing" "[ ! -e $W/job.log ]"
echo nonsense > $W/setting; rm -f $W/job.log; runjob
ok "job: an unknown word never downloads" "[ \"\$(cat $W/job.log)\" = 'update --check --record' ]"
# the loop: the first network starts a check, the interval holds the next one back
echo automatic > $W/setting; rm -f $W/job.log $W/jobrun/update-job
GLASSINE_DEPLOY=$W/fake-deploy GLASSINE_UPDATE_SETTING=$W/setting GLASSINE_UPDATE_RUN=$W/jobrun GLASSINE_UPDATE_POLL=1 GLASSINE_UPDATE_NET=true setsid sh /p/sbin/glassine-update-check &
JB=$!; sleep 4
ok "job loop: one check at the first network, not one per poll" "[ \"\$(wc -l < $W/job.log)\" = 1 ]"
kill -TERM $JB 2>/dev/null; sleep 1
ok "job loop: stop ends it" "! kill -0 $JB 2>/dev/null"
# a pass that ends 11 (nothing published) or 8 (waits for a kernel) is a finished check: the next one is an
# interval away, not a retry away; a failure is tried again after the retry time
cat > $W/fake-deploy2 <<'FD'
#!/bin/sh
exit $(cat /w/job.rc)
FD
chmod +x $W/fake-deploy2
for c in 0:21600 11:21600 8:21600 1:60; do
    echo "${c%%:*}" > $W/job.rc; rm -f $W/jobrun/update-job
    GLASSINE_DEPLOY=$W/fake-deploy2 GLASSINE_UPDATE_SETTING=$W/setting GLASSINE_UPDATE_RUN=$W/jobrun GLASSINE_UPDATE_POLL=1 GLASSINE_UPDATE_NET=true GLASSINE_UPDATE_INTERVAL=21600 GLASSINE_UPDATE_RETRY=60 setsid sh /p/sbin/glassine-update-check &
    JB=$!; sleep 3; kill -TERM $JB 2>/dev/null; sleep 1
    n=$(sed -n 's/^next=//p' $W/jobrun/update-job); d=$((n - $(date +%s)))
    ok "job loop: a pass ending ${c%%:*} is next due in ${c##*:} s" "[ $d -le ${c##*:} ] && [ $d -gt $((${c##*:} - 30)) ]"
done

kill $SRV 2>/dev/null
umount $W/sysmnt $W/udmnt $W/pub 2>/dev/null; losetup -d "$SD" "$UDEV" "$PL" 2>/dev/null
echo
[ "$fails" = 0 ] && echo "all update checks pass" || { echo "$fails failed"; exit 1; }
