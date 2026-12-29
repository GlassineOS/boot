#!/bin/sh
# /sbin/init of test/qemu/armv7-loader.sh's base: an agent on the console. It says
# QTEST READY, then runs the lines the test sends, one "ID COMMAND" per line, and ends
# each with "QTEST END ID STATUS". The test decides what happens; every write on the
# disk is made by the device's own tools.
exec > /dev/console 2>&1
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
dmesg -n 1
mount -t tmpfs tmpfs /tmp
modprobe loop; modprobe vfat; modprobe nls_cp437; modprobe nls_iso8859_1
# shellcheck disable=SC2034  # BP2: used by the commands the driver sends
SYS=/run/glassine/system BP1=/dev/vda1 BP2=/dev/vda2 OFF=8388608
# the orderly restart, with a reason or without one, as the bootloader's stand-in hears it
printf '#!/bin/sh\necho "QTEST REBOOT-REASON $1"\nsync; reboot -f\n' > /run/reboot-clean; chmod 755 /run/reboot-clean
kv() { sed -n "s/^$1=//p" $SYS/state/kernel; }
running() { sed -n 's/.*glassine\.img=\([0-9a-f]*\).*/\1/p' /proc/cmdline; }
# what the area of partition DEV holds, by the loader's rules: "default=ID previous=ID
# trial=ID request=R unmarked=N recovery=ID", and every set and image it names checked
area() {
    _d=${1:-$BP1} _m=/run/qtest-area; mkdir -p $_m
    _l=$(losetup -f) && losetup -r -o $OFF "$_l" "$_d" && mount -t vfat -o ro "$_l" $_m || return 1
    _lm="python3 -I /usr/lib/glassine-bootimg/loader_model.py" _r=0 _out=''
    for _k in default previous trial; do
        _i=$($_lm get $_m $_k); _out="$_out$_k=$_i "
        [ -z "$_i" ] || $_lm set-ok $_m "$_i" "$($_lm get $_m ${_k}_rec)" || { _r=1; echo "set $_i ($_k) does not check"; }
    done
    _i=$($_lm get $_m recovery); _out="${_out}recovery=$_i "
    [ -z "$_i" ] || $_lm recovery-ok $_m "$_i" "$($_lm get $_m recovery_rec)" || { _r=1; echo "recovery $_i does not check"; }
    echo "AREA ${_out}request=$($_lm get $_m request) unmarked=$($_lm get $_m unmarked) started_why=$($_lm get $_m started_why)"
    umount $_m; losetup -d "$_l"
    return $_r
}
# what the boot-success step and the kernel verdict do on a settled start
# (the check of an uptime of 90 s is left out: the checks are stood in for)
healthy() { glassine-deploy-accept && GLASSINE_BI_HEALTH=true glassine-bootimg promote; }
# a power cut at the Nth write of the loader's files: the hook waits to be killed
cut_at() {
    echo "$1" > /run/qtest-cut
    export GLASSINE_BI_TEST=1
    CUT='n=$(cat /run/qtest-cut); echo $((n - 1)) > /run/qtest-cut; [ "$n" != 0 ] || { echo "QTEST CUT" > /dev/console; sleep 100000; }'
    export GLASSINE_BI_AFTER_SETFILE="$CUT" GLASSINE_BI_AFTER_SLOT="$CUT"
}
export GLASSINE_BI_REBOOT_CLEAN=/run/reboot-clean
# `reboot recovery` as the device does it, without init's shutdown
reboot_recovery() { sync; GLASSINE_INIT_REBOOT="reboot -f" glassine-reboot-clean recovery; }
stty -echo < /dev/console
echo "QTEST READY $(uname -r) $(cat /proc/cmdline)"
while read -r id cmd < /dev/console; do
    ( eval "$cmd" ) < /dev/null
    echo "QTEST END $id $?"
done
while :; do sleep 100; done
