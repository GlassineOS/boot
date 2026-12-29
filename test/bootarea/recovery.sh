# shellcheck shell=sh
# shellcheck disable=SC2016,SC2034,SC2154  # sourced by inner.sh: its functions and variables; hooks are code
# The recovery image in the area (docs/boot-partition.md, "The recovery image"):
# `bootarea make --recovery`, `recovery install` with a cut at every write, room, and
# the request for it.
RB="$B recovery install"
mkrec() {   # mkrec DIR KIB: an input directory, its initrd KIB KiB
    mkdir -p $1
    { printf MZ; head -c 204800 /dev/urandom; } > $1/vmlinuz
    head -c $(($2 * 1024)) /dev/urandom > $1/initrd
    { printf '\320\015\376\355'; head -c 4096 /dev/urandom; } > $1/dtb
    recman $1
}
recman() {  # recman DIR [DEVICE [CMDLINE]]: recovery.manifest of the files there
    printf 'format=1\nrelease=7.9.0-rec\ndevice=%s\ncmdline=%s\nkernel_sha256=%s\ninitrd_sha256=%s\ndtb_sha256=%s\n' \
        "${2:-dev1}" "${3-quiet panic=10}" "$(sha $1/vmlinuz)" "$(sha $1/initrd)" "$(sha $1/dtb)" > $1/recovery.manifest
}
mkrec $W/rec1 8000; mkrec $W/rec2 9000; mkrec $W/rec-huge 22000; mkrec $W/rec-wide 18000
p1sha() { sync; blockdev --flushbufs $P1; sha $P1; }
ls_area() { area 1; ls $W/m/glassine/$1 2>/dev/null | tr '\n' ' '; unarea; }
# rec_ok: the recovery the record names (partition 1) checks as the loader checks it
rec_ok() { area 1 && $M recovery-ok $W/m "$($M get $W/m recovery)" "$($M get $W/m recovery_rec)"; _r=$?; unarea; return $_r; }
set_ok() { area 1 && $M set-ok $W/m "$($M get $W/m $1)" "$($M get $W/m ${1}_rec)"; _r=$?; unarea; return $_r; }

# --- make with the recovery ------------------------------------------------------------------
printf 'current=7.0.0-a\ncurrent_img=%s\n' $SET1 > $K
bad() { rm -rf "${W:?}/bad"; cp -r $W/rec1 $W/bad; }
ok "make --recovery: an image that is not valid: nothing written" "H=\$(p1sha); bad; echo x >> $W/bad/initrd; ! $MK PARTUUID=$ID1 $a --default-slot --force --recovery $W/bad 2>$W/err && grep -q \"doesn't match\" $W/err && [ \$(p1sha) = \$H ] && no_loops"
ok "make: --key recovery= is the tool's own" "! $MK PARTUUID=$ID1 $a --default-slot --force --key recovery=1 2>$W/err && grep -q 'writes this key itself' $W/err"
ok "make --recovery: set and image in the area, both slots name them" "$MK PARTUUID=$ID1 $a --default-slot --force --recovery $W/rec1 2>$W/err && no_loops && rec_ok && set_ok default && area 1 && cmp -s $W/m/glassine/loader.a $W/m/glassine/loader.b && cmp -s $W/m/glassine/recovery/\$($M get $W/m recovery)/initrd $W/rec1/initrd; r=\$?; unarea; [ \$r = 0 ]"
R1=$(rec recovery)
ok "the recovery's set.rec: the manifest's base, the identities, its own id" "area 1 && grep -qx 'cmdline=quiet panic=10 glassine.system=PARTUUID=$SU glassine.userdata=PARTUUID=$UU glassine.img=$R1' $W/m/glassine/recovery/$R1/set.rec && grep -qx release=7.9.0-rec $W/m/glassine/recovery/$R1/set.rec; r=\$?; unarea; [ \$r = 0 ]"
ok "make --recovery on the second partition: glassine.boot= in the image's command line too" "$MK PARTUUID=$ID2 $a --force --recovery $W/rec1 2>$W/err && area 2 && grep -q '^cmdline=quiet panic=10 glassine.boot=PARTUUID=$ID2 ' $W/m/glassine/recovery/\$($M get $W/m recovery)/set.rec; r=\$?; unarea; [ \$r = 0 ]"

# --- two kernel sets, then the refusals ------------------------------------------------------
$MK PARTUUID=$ID1 $a --default-slot --force 2>/dev/null
SET1=$(rec default)
printf 'current=7.0.0-a\ncurrent_img=%s\n' $SET1 > $K
boot $SET1; $B promote 2>/dev/null
mkrel 6.1.0-p 12000; mkrel 6.2.0-d 12000; mkrel 6.3.0-t 12000; mkrel 6.4.0-huge 22000
ok "setup: default and previous of 12 MiB each" "take 6.1.0-p && take 6.2.0-d && [ -n \"\$(rec previous)\" ]"
DEF=$(rec default) PREV=$(rec previous)
boot $DEF
H=$(p1sha) HK=$(sha $K)
no_write() { [ "$(p1sha)" = $H ] && [ "$(sha $K)" = $HK ] && no_loops; }
refused() {   # refused PATTERN DIR: install refused with PATTERN, nothing written
    ! $RB $2 >/dev/null 2>$W/err && grep -q "$1" $W/err && no_write
}
ok "wrong image: no manifest" "bad; rm -f $W/bad/recovery.manifest; refused 'no recovery.manifest' $W/bad"
ok "wrong image: a file missing" "bad; rm -f $W/bad/dtb; refused 'missing or empty' $W/bad"
ok "wrong image: a file that isn't the manifest's (kernel, initrd, dtb)" "bad; printf x >> $W/bad/vmlinuz; refused kernel_sha256 $W/bad && bad && printf x >> $W/bad/initrd && refused initrd_sha256 $W/bad && bad && printf x >> $W/bad/dtb && refused dtb_sha256 $W/bad"
ok "wrong image: another device" "bad; recman $W/bad dev2; refused \"for the device 'dev2'\" $W/bad"
ok "wrong image: no EFI stub, no device tree, a dtb over 1 MiB" "bad; printf XX > $W/bad/vmlinuz; recman $W/bad; refused 'not an EFI stub' $W/bad && bad && echo tree > $W/bad/dtb && recman $W/bad && refused 'not a flattened device tree' $W/bad && bad && head -c 1048577 /dev/urandom > $W/bad/dtb && recman $W/bad && refused 'larger than 1048576' $W/bad"
ok "wrong image: a command line with the tool's own words" "bad; recman $W/bad dev1 'a glassine.img=1'; refused 'added to a kernel set' $W/bad && recman $W/bad dev1 'glassine.boot=PARTUUID=$ID2' && refused 'which the tool adds' $W/bad"
ok "a start from the second partition: refused" "boot $DEF glassine.boot=PARTUUID=$ID2; refused 'second boot partition' $W/rec1; r=\$?; boot $DEF; [ \$r = 0 ]"
ok "an unfinished write pending: refused" "gs_update $K writing=$DEF; H=\$(p1sha) HK=\$(sha $K); refused 'unfinished write' $W/rec1; r=\$?; gs_update $K writing=; [ \$r = 0 ]"
ok "a kernel candidate pending: refused" "gs_update $K candidate=6.3.0-t candidate_img=$PREV; H=\$(p1sha) HK=\$(sha $K); refused 'is pending' $W/rec1; r=\$?; gs_update $K candidate= candidate_img=; [ \$r = 0 ]"
ok "a trial in the loader record alone: refused" "next 1 trial=$PREV trial_rec=x && H=\$(p1sha) HK=\$(sha $K) && refused 'names a kernel trial' $W/rec1; r=\$?; next 1 trial= trial_rec=; [ \$r = 0 ]"
ok "setup: default and previous in the record and on the area" "[ \$(rec default) = $DEF ] && [ \$(rec previous) = $PREV ] && [ \$(kv previous_img) = $PREV ] && set_ok default && set_ok previous"

# --- cuts at every write ---------------------------------------------------------------------
snap() { sync; blockdev --flushbufs $P1; dd if=$P1 of=$W/$1.p1 bs=1M 2>/dev/null; rm -rf "${W:?}/${1:?}.sys"; cp -a $SYS/state $W/$1.sys; }
back() { sync; dd if=$W/$1.p1 of=$P1 bs=1M conv=fsync 2>/dev/null; blockdev --flushbufs $P1; rm -rf "${SYS:?}/state"; cp -a $W/$1.sys $SYS/state; }
# the Nth write of the loader's files is cut: whole, then killed; TORN: half of it lost
CUT='n=$(cat /w/cnt); echo $((n - 1)) > /w/cnt; [ "$n" != 0 ] || { case $TORN:$1 in
    1:*/loader.*) head -c 300 /dev/zero | tr "\000" Z | dd of="$1" bs=1 seek=30 conv=notrunc 2>/dev/null ;;
    1:*) truncate -s $(($(stat -c %s "$1") / 2)) "$1" ;; esac; sync; kill -KILL $$; }; true'
export TORN
cutoff() { umount $W/run/boot-partition 2>/dev/null; rm -rf "${SYS:?}/state/.lock.d"; }
# what a start finds: the default set unchanged and whole, a named previous one whole, and
# the recovery the record names (OLD, empty: none yet; or NEW) whole
after_cut() {
    [ "$(rec default)" = $DEF ] && set_ok default || { echo "  default"; return 1; }
    [ -z "$(rec previous)" ] || { [ "$(rec previous)" = $PREV ] && set_ok previous; } || { echo "  previous"; return 1; }
    [ -z "$(rec trial)" ] || return 1
    _n=$(rec recovery)
    case $_n in
    "$1") [ -z "$_n" ] || rec_ok || { echo "  the old recovery"; return 1; } ;;
    "$2") rec_ok || { echo "  the new recovery"; return 1; } ;;
    *) echo "  recovery '$_n'"; return 1 ;;
    esac
}
# the run after a cut: finished, and nothing left over
finished() {
    [ "$(rec recovery)" = $1 ] && rec_ok && [ "$(rec previous)" = $PREV ] && set_ok previous && set_ok default &&
        [ "$(kv previous_img)" = $PREV ] && [ "$(ls_area recovery)" = "$1 " ] && [ "$(ls_area sets | wc -w)" = 2 ] &&
        area 1 || return 1
    _r=0; [ -z "$(find $W/m -name '*.new')" ] || _r=1
    for _s in a b; do [ "$($M slot $W/m/glassine/loader.$_s)" ] && grep -aqx "recovery=$1" $W/m/glassine/loader.$_s || _r=1; done
    unarea; return $_r
}
# cuts NAME OLD NEW DIR: from the snapshot NAME, `recovery install DIR` cut at each write
cuts() {
    for TORN in 0 1; do
        n=0 good=1
        while [ $n -lt 30 ]; do
            back $1; echo $n > /w/cnt
            GLASSINE_BI_AFTER_SETFILE=$CUT GLASSINE_BI_AFTER_SLOT=$CUT $RB $4 >/dev/null 2>$W/err && break
            cutoff
            after_cut "$2" $3 || { good=0; echo "  torn=$TORN cut at write $n: not right"; }
            $RB $4 >/dev/null 2>$W/err && finished $3 && no_loops || { good=0; echo "  torn=$TORN cut at write $n: the next run doesn't finish it"; tail -n 3 $W/err; }
            n=$((n + 1))
        done
        ok "$1, cut at each of its $n writes (torn=$TORN): a start finds what it needs, the next run finishes" "[ $good = 1 ] && [ $n -ge 6 ] && [ $n -lt 30 ]"
    done
}

# installation: no recovery yet; room without taking anything out (12 + 12 + 8 of 40 MiB)
snap install
ok "install: the image in the area, both sets kept, state/kernel unchanged" "$RB $W/rec1 >$W/out 2>$W/err && grep -q 'is installed' $W/out && ! grep -q 'taken out' $W/out && [ \$(sha $K) = \$(sha $W/install.sys/kernel) ] && finished \$(rec recovery) && no_loops"
RA=$(rec recovery)
ok "install: the id is the one bootarea make gave the same image" "[ $RA = $R1 ]"
H=$(p1sha) HK=$(sha $K)
ok "the same image again: said, nothing written" "$RB $W/rec1 >$W/out 2>$W/err && grep -q 'installed already' $W/out && no_write"
cuts install "" $RA $W/rec1

# update: no room beside the old one, the previous set goes and comes back
back install; $RB $W/rec1 >/dev/null 2>&1
snap update
ok "update: says the previous set is taken out and back; the old image gone, state/kernel unchanged" "$RB $W/rec2 >$W/out 2>$W/err && grep -q 'previous kernel set $PREV is taken out' $W/out && grep -q 'previous kernel set $PREV.* is back' $W/out && finished \$(rec recovery) && [ \$(rec recovery) != $RA ] && [ \$(sha $K) = \$(sha $W/update.sys/kernel) ] && no_loops"
RB2=$(rec recovery)
cuts update $RA $RB2 $W/rec2

# read-back mismatch
back update
ok "update: an image file that doesn't read back (both tries): the old image stays, the previous set back" "! GLASSINE_BI_AFTER_SETFILE='case \$1 in */recovery/*/initrd.new) truncate -s 3 \$1 ;; esac' $RB $W/rec2 >/dev/null 2>$W/err && grep -q 'read-back failed' $W/err && [ \$(rec recovery) = $RA ] && finished $RA && no_loops"
back update
ok "update: the record naming it doesn't read back: the old image stays named, the previous set back" "! GLASSINE_BI_AFTER_SLOT='! grep -aqx recovery=$RB2 \$1 || printf ZZZZ | dd of=\$1 bs=1 seek=30 conv=notrunc 2>/dev/null' $RB $W/rec2 >/dev/null 2>$W/err && grep -q 'could not be written' $W/err && [ \$(rec recovery) = $RA ] && finished $RA && no_loops"

# no room
# clusters a power cut left allocated with no file (here: one chain, marked in both
# tables by hand)
orphan() {  # orphan KIB
    AL=$(losetup -f) && losetup -o $OFF $AL $P1 && python3 - $AL $1 <<'X'
import os, struct, sys
f = os.open(sys.argv[1], os.O_RDWR)
b = os.pread(f, 512, 0)
ss, spc, res, nfat, spf = struct.unpack_from('<H', b, 11)[0], b[13], struct.unpack_from('<H', b, 14)[0], b[16], struct.unpack_from('<H', b, 22)[0]
fat = bytearray(os.pread(f, spf * ss, res * ss))
todo = int(sys.argv[2]) * 1024 // (spc * ss)
prev = 0xffff
for i in range(len(fat) // 2 - 1, 1, -1):
    if todo and not struct.unpack_from('<H', fat, 2 * i)[0] and i < (os.lseek(f, 0, 2) // ss - 200) // spc:
        struct.pack_into('<H', fat, 2 * i, prev)
        prev = i
        todo -= 1
for n in range(nfat):
    os.pwrite(f, fat, (res + n * spf) * ss)
os.fsync(f)
X
    _r=$?; losetup -d $AL; sync; return $_r
}
free1() { area 1; df -Pk $W/m | awk 'NR == 2 { print $4 }'; unarea; }
back update
ok "clusters lost to a cut are freed where the room is short: the update finishes" "F=\$(free1) && orphan 6000 && [ \$(free1) -lt \$((F - 5000)) ] && $RB $W/rec2 >$W/out 2>$W/err && finished $RB2 && [ \$(free1) -gt 1000 ] && area 1 && ! ls $W/m/*.REC >/dev/null 2>&1; r=\$?; unarea; [ \$r = 0 ] && no_loops"
back update
ok "a kernel install frees them too" "$B install 6.3.0-t --initramfs c1@1 >/dev/null 2>$W/err && $B cancel >/dev/null 2>&1 && orphan 14000 && $B install 6.3.0-t --initramfs c1@1 >/dev/null 2>$W/err && set_ok trial && rec_ok && no_loops"

back update
H=$(p1sha) HK=$(sha $K)
ok "no room even without the previous set: refused, nothing changed" "refused 'nothing changed' $W/rec-huge"
ok "no room, on a start that doesn't run the default set: the previous one stays" "boot $PREV; refused \"doesn't run the default\" $W/rec2; r=\$?; boot $DEF; [ \$r = 0 ]"
spoil() { AL=$(losetup -f) && losetup -o $OFF $AL $P1 && mount -t vfat $AL $W/m && printf XXXX | dd of=$W/m/glassine/$1 bs=1 seek=1000 conv=notrunc 2>/dev/null; umount $W/m; losetup -d $AL; }
ok "no room, the default set damaged: the previous one stays" "spoil sets/$DEF/vmlinuz; H=\$(p1sha); refused \"doesn't check\" $W/rec2"
back update
ok "the previous set can't come back beside a larger image: said, state/kernel agrees" "$RB $W/rec-wide >$W/out 2>$W/err && grep -q 'there is no previous kernel now' $W/out && rec_ok && [ -z \"\$(rec previous)\" ] && [ -z \"\$(kv previous_img)\" ] && set_ok default && [ \"\$(ls_area sets)\" = '$DEF ' ] && ! $B rollback >/dev/null 2>$W/err && no_loops"
back update
ok "the previous kernel gone from the system partition: the set goes, said, state/kernel agrees" "mv $SYS/modules/6.1.0-p $W/kept && $RB $W/rec2 >$W/out 2>$W/err && grep -q 'no previous kernel now' $W/out && [ -z \"\$(kv previous_img)\" ] && [ -z \"\$(rec previous)\" ] && rec_ok; r=\$?; mv $W/kept $SYS/modules/6.1.0-p; [ \$r = 0 ] && no_loops"

# --- the kernel writers beside the recovery ---------------------------------------------------
back update
ok "a kernel install takes the previous set, never the recovery" "$B install 6.3.0-t --initramfs c1@1 >/dev/null 2>$W/err && [ \$(rec recovery) = $RA ] && rec_ok && set_ok trial && set_ok default && [ -z \"\$(rec previous)\" ] && no_loops"
ok "cancel, then rollback writes the previous set again beside the recovery" "$B cancel >/dev/null 2>&1 && $B rollback >/dev/null 2>$W/err && [ \$(rec default) = $PREV ] && [ \$(rec previous) = $DEF ] && rec_ok && set_ok default && set_ok previous && $B rollback >/dev/null 2>$W/err && [ \$(rec default) = $DEF ] && no_loops"
ok "a kernel that only fits without the recovery: refused, saying what the recovery takes" "! $B install 6.4.0-huge --initramfs c1@1 >/dev/null 2>$W/err && grep -q 'the recovery image, which stays, takes' $W/err && [ \$(rec recovery) = $RA ] && rec_ok && set_ok default && no_loops"
back update
ok "a cut update's rest goes when a kernel install needs the room" "! GLASSINE_BI_AFTER_SETFILE='case \$1 in */recovery/*/dtb.new) kill -KILL \$\$ ;; esac' $RB $W/rec2 >/dev/null 2>&1; cutoff; $B install 6.3.0-t --initramfs c1@1 >/dev/null 2>$W/err && [ \"\$(ls_area recovery)\" = '$RA ' ] && rec_ok && set_ok trial && no_loops"

# --- the request, and the marks with a recovery there ------------------------------------------
back update
LM="sh /p/sbin/glassine-loader-mark"
RC="env GLASSINE_LOADER_MARK=/p/sbin/glassine-loader-mark GLASSINE_INIT_REBOOT=true GLASSINE_REBOOT_REASON_FILE=$W/reason GLASSINE_SHUTDOWN_RECORD=$W/shutdown sh /p/sbin/glassine-reboot-clean"
lm4() { $LM request recovery 2>$W/err; [ $? = 4 ] && grep -q "$1" $W/err && no_loops; }
ok "reboot recovery: the request in the record, both slots, no reason for the bootloader" "$RC recovery 2>$W/err && [ \$(rec request) = recovery ] && [ ! -e $W/reason ] && no_loops && $LM request clear 2>$W/err"
rm -f $W/shutdown
H=$(p1sha)
ok "request recovery on a start from the second partition: 4, said, nothing written" "boot $DEF glassine.boot=PARTUUID=$ID2; $LM can-request recovery 2>$W/err; [ \$? = 4 ] && grep -q 'second boot partition' $W/err && lm4 'second boot partition' && [ \$(p1sha) = $H ]; r=\$?; boot $DEF; [ \$r = 0 ]"
ok "reboot recovery on such a start: no reboot, the reason said, none for the bootloader" "boot $DEF glassine.boot=PARTUUID=$ID2; ! $RC recovery 2>$W/err && grep -q 'second boot partition' $W/err && grep -q 'no reboot' $W/err && [ ! -e $W/reason ] && [ ! -e $W/shutdown ]; r=\$?; boot $DEF; [ \$r = 0 ]"
ok "request recovery with a kernel trial requested: 4 (not the bootloader's reason)" "next 1 request=trial && lm4 'kernel trial'; r=\$?; next 1 request=; [ \$r = 0 ]"
ok "request recovery while another writer holds the state: 4" "flock $SYS/state/.lock sleep 4 & sleep 1; LOCK_WAIT=1 $LM request recovery 2>$W/err; r=\$?; wait; [ \$r = 4 ]"
ok "request recovery with a damaged image: 4, nothing written" "spoil recovery/$RA/initrd; H=\$(p1sha); lm4 \"doesn't check\" && [ \$(p1sha) = \$H ]"
ok "a damaged image is written again by the same command" "$RB $W/rec1 >$W/out 2>$W/err && grep -q 'is installed' $W/out && rec_ok && no_loops"
ok "request recovery with no image in the record: 4" "next 1 recovery= recovery_rec= && next 1 && lm4 'no recovery image is installed'"
back update
ok "a start of the recovery: the shutdown step leaves the count, promote no verdict" "boot $RA && next 1 unmarked=2 started=$DEF started_why=default && rm -f $W/run/loader-marked && $LM shutdown 2>$W/err && [ \$(rec unmarked) = 2 ] && H=\$(sha $K) && $B promote 2>>$W/err; [ \$(sha $K) = \$H ] && [ -z \"\$(rec trial)\" ] && no_loops"
ok "the healthy mark with a recovery there: unmarked=0, the recovery as it was" "boot $DEF && $LM healthy 2>$W/err && [ \$(rec unmarked) = 0 ] && [ \$(rec recovery) = $RA ] && rec_ok && no_loops"
