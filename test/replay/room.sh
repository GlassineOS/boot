# The room a replay takes (specs/015-update-room), sourced by inner.sh: $R is the
# running root of deployment c1, $D its directory, b2 the new base.
view() {
    mkdir -p $W/v2 && mount -t overlay overlay -o "ro,lowerdir=$U/deployments/$1/build:$S/bases/b2" $W/v2 || return 1
    python3 -I /p/test/replay/view.py $W/v2 > "$2"; _vr=$?
    umount $W/v2; return $_vr
}
# the running deployment's own files with their times: nothing may change them
live() { ( cd $D && find build switch/usr switch/lib switch/etc -type f 2>/dev/null | sort | while read -r f; do stat -c '%n %a %u:%g %s %Y' "$f"; sha256sum < "$f"; done ) | sha256sum; }
free_k() { df -Pk "$1" | awk 'NR == 2 { print $4 }'; }
leave() { rm -f $W/udmnt/junk; sync; fallocate -l $(( ($(free_k $W/udmnt) - $1) * 1024 )) $W/udmnt/junk; }
stage() { GLASSINE_DEPLOY_STEP_K=$1 $G stage b2 --yes >$W/o 2>&1; }

# packages with users, scripts and triggers; then as after an update: the running
# deployment has them in its build layer
ua add git less dbus mandoc shadow python3 perl
umount $R/proc $R/dev; umount $R; mkdir -p $D/build
$GLASSINE_DEPLOY_LAYER merge $D/switch $D/build $S/bases/b1 || echo "FAIL cannot merge"
rm -rf $D/work $D/switch    # a new stack needs a new upper
gr_mount_overlay $R "$D/build:$S/bases/b1" $D/switch $D/work; mount --bind /dev $R/dev; mount -t proc proc $R/proc
rm -f $D/build/var/cache/apk/*.apk; L0=$(live)

ok "room: in one go, as the reference" "stage 0 && view \$(st staged) $W/v.one && grep -q usr/bin/git $W/v.one"
clear_staged
ok "room: in steps of one package each: staged" "stage 1 && ! grep -q 'again in one go' $W/o"
N=$(st staged); B=$U/deployments/$N/build
ok "room: the same files, owners, modes and database as in one go" "view $N $W/v.st && cmp $W/v.one $W/v.st"
cmp -s $W/v.one $W/v.st || diff $W/v.one $W/v.st | cut -c 1-200 | head -20
ok "room: the running deployment's files are shared, and said" "grep -q 'files (.* KiB) are the running' $W/o && [ \$(stat -c %i $B/usr/bin/git) = \$(stat -c %i $D/build/usr/bin/git) ]"
us=$($GLASSINE_DEPLOY_LAYER usage $U/deployments/$N); all=${us%% *}; all=${all#kib=} own=${us##*own=}
echo "     the new layer: $all KiB, $own KiB of its own"
ok "room: the new layer costs less than a fifth of its size" "[ $((own * 5)) -lt $all ]"
ok "room: list: own_kib says it" "$G list --porcelain | grep \"id=$N\" | grep -q \"own_kib=$own\""
ok "room: no download, no step left behind, nothing mounted" "[ ! -e $U/deployments/$N/apk-cache ] && [ ! -e $U/deployments/$N/step ] && [ ! -e $U/deployments/$N/step-work ] && [ -z \"\$(find $U/deployments -name '*.apk')\" ] && nomnt"
ok "room: the running deployment's files are unchanged" "[ \"\$(live)\" = \"$L0\" ]"
gr_mount_overlay $W/v3 "$B:$S/bases/b2" $U/deployments/$N/switch $U/deployments/$N/work
printf x | dd of=$W/v3/usr/bin/git bs=1 seek=100 conv=notrunc 2>/dev/null; chmod 600 $W/v3/usr/bin/less; umount $W/v3
ok "room: a write in the new one doesn't reach the running one" "[ \"\$(live)\" = \"$L0\" ]"
clear_staged
ok "room: with the default step size: the same" "$G stage b2 --yes >$W/o 2>&1 && view \$(st staged) $W/v.st && cmp $W/v.one $W/v.st"
clear_staged

printf '#!/bin/sh\n[ "$1" = merge ] && exit 1\nexec %s "$@"\n' $GLASSINE_DEPLOY_LAYER > $W/badlayer; chmod +x $W/badlayer
ok "room: a layer tool that fails here: said, staged in one go, all copies" "GLASSINE_DEPLOY_LAYER=$W/badlayer stage 1 && grep -q 'again in one go' $W/o && view \$(st staged) $W/v.st && cmp $W/v.one $W/v.st && nomnt"
clear_staged; leave 60000
ok "room: the same without the room for copies: exit 5, nothing staged, nothing left" "GLASSINE_DEPLOY_LAYER=$W/badlayer stage 1; [ \$? = 5 ] && [ -z \"\$(st staged)\" ] && [ -z \"\$(newest)\" ] && nomnt"
rm -f $W/udmnt/junk
clear_staged
ok "room: no layer tool at all: staged, all copies" "GLASSINE_DEPLOY_LAYER=/none stage 1 && view \$(st staged) $W/v.st && cmp $W/v.one $W/v.st && [ \$(stat -c %i $U/deployments/\$(st staged)/build/usr/bin/git) != \$(stat -c %i $D/build/usr/bin/git) ]"
clear_staged

# the power goes in the middle: killed at several points, its mounts gone as after a start
powercut() {
    GLASSINE_DEPLOY_STEP_K=1 setsid $G stage b2 --yes >$W/o 2>&1 & _cp=$!
    _cw=0; while [ $_cw -lt 3000 ] && kill -0 $_cp 2>/dev/null; do
        _cn=$(newest | head -n 1); [ -n "$_cn" ] && [ -e "$U/deployments/$_cn/$1" ] && break
        sleep 0.05; _cw=$((_cw + 1))
    done
    kill -9 -- -$_cp 2>/dev/null; wait $_cp 2>/dev/null; sleep 0.2
    for _cm in $(sed -n "s|^[^ ]* \\($W/run/replay[^ ]*\\) .*|\\1|p" /proc/mounts | sort -r); do umount "$_cm" || umount -l "$_cm"; done
    rm -rf $W/run/replay.* $W/run/replay-tmp.*
    [ -n "$_cn" ] && [ -e "$U/deployments/$_cn/$1" ] || { echo "     the stage ended or took too long before $1 was there"; tail -n 3 $W/o; return 1; }
}
for at in step/usr build/usr/bin/git build/usr/bin/python3; do
    ok "room: the power goes ($at is there): nothing staged, the running deployment unchanged" "powercut $at && [ -z \"\$(st staged)\" ] && [ \"\$(live)\" = \"$L0\" ]"
done
ok "room: the next try clears what the cuts left, and works" "stage 1 && [ \$(newest | wc -l) = 1 ] && view \$(st staged) $W/v.st && cmp $W/v.one $W/v.st && [ \"\$(live)\" = \"$L0\" ]"
clear_staged

# a nearly full userdata: what stopped updates before
export GLASSINE_DEPLOY_STEP_K=4096
full=$(du -sk $D/build | cut -f 1); old_need=$((full * 5 / 4 + 16384)); have=$full
echo "     the running layer: $full KiB; a full copy needed $old_need KiB free, here are $have"
leave $have
ok "room: less free than a full copy needs: staged all the same" "$G stage b2 --yes >$W/o 2>&1 && view \$(st staged) $W/v.st && cmp $W/v.one $W/v.st"
grep 'KiB' $W/o | head -3
clear_staged; leave 20000
ok "room: too little even so: exit 5, how much is missing, nothing left" "$G stage b2 --yes >$W/o 2>&1; [ \$? = 5 ] && grep -q 'KiB missing' $W/o && [ -z \"\$(st staged)\" ] && [ -z \"\$(newest)\" ]"

# old AGE META CACHE_K OWN_K: a previous deployment last current AGE seconds ago, with
# an earlier update's download of CACHE_K and files of its own of OWN_K, 20000 KiB free
P1=$U/deployments/p1
newest() { for i in "$U"/deployments/*; do case "${i##*/}" in c1|hold|p1) ;; *) echo "${i##*/}" ;; esac; done; }
old() {
    rm -rf $P1 $W/udmnt/junk; mkdir -p $P1/build/usr $P1/switch/var/cache/apk $P1/work
    printf 'base=b1\nkind=update\ncurrent_until=%s\n%s\n' "$(($(date +%s) - $1))" "$2" > $P1/meta
    dd if=/dev/urandom of=$P1/switch/var/cache/apk/x-1-r0.0.apk bs=1k count=$3 2>/dev/null
    dd if=/dev/urandom of=$P1/build/usr/blob bs=1k count=$4 2>/dev/null
    gs_update $S/state/deploy previous=p1; leave 20000
}
export GLASSINE_DEPLOY_ROOM_FILE=$W/room
old 999999 '' 90000 1000
ok "room: an earlier update's downloads go first, and are enough" "$G stage b2 --yes >$W/o 2>&1 && [ -e $P1/build/usr/blob ] && [ ! -e $P1/switch/var/cache/apk/x-1-r0.0.apk ] && [ \"\$(st previous)\" = p1 ]"
clear_staged; old 999999 '' 10 90000
ok "room: then the previous deployment: gone, said, the state cleared" "$G stage b2 --yes >$W/o 2>&1 && [ ! -e $P1 ] && [ -z \"\$(st previous)\" ] && grep -q 'previous deployment p1 removed: room' $W/o && grep -q '^restore_removed=[0-9]' $W/room && grep -qx short_kib=0 $W/room"
clear_staged; old 999999 pinned=1 10 90000
ok "room: not a pinned one: exit 5, kept" "$G stage b2 --yes >$W/o 2>&1; [ \$? = 5 ] && [ -e $P1/build/usr/blob ] && [ \"\$(st previous)\" = p1 ]"
clear_staged; old 7200 '' 10 90000
ok "room: not in the first days after an update: exit 5, kept" "$G stage b2 --yes >$W/o 2>&1; [ \$? = 5 ] && [ -e $P1/build/usr/blob ]"
clear_staged; old -5000 '' 10 90000
ok "room: a clock that went back: kept" "$G stage b2 --yes >$W/o 2>&1; [ \$? = 5 ] && [ -e $P1/build/usr/blob ]"
clear_staged; old 999999 '' 10 500
ok "room: not when it doesn't make the room: kept, the missing amount said" "$G stage b2 --yes >$W/o 2>&1; [ \$? = 5 ] && [ -e $P1/build/usr/blob ] && grep -q '^short_kib=[1-9]' $W/room && ! grep -q 'restore_removed=[0-9]' $W/room"
ok "room: after all that the running deployment's files are unchanged" "[ \"\$(live)\" = \"$L0\" ] && nomnt"
rm -rf $W/udmnt/junk $P1; gs_update $S/state/deploy previous=; clear_staged; unset GLASSINE_DEPLOY_STEP_K GLASSINE_DEPLOY_ROOM_FILE
