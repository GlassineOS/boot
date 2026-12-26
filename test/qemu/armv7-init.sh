#!/bin/sh
# /sbin/init of test/qemu/armv7.sh's base: one step per boot (qtest.step=), the
# device's own glassine-bootimg, one QTEST line per check, then a restart.
exec > /dev/console 2>&1
export PATH=/usr/sbin:/usr/bin:/sbin:/bin
fails=0
ok() { if eval "$2"; then echo "QTEST ok $1"; else echo "QTEST FAIL $1"; fails=$((fails + 1)); fi; }
STEP=$(sed -n 's/.*qtest\.step=\([0-9]*\).*/\1/p' /proc/cmdline)
K=/run/glassine/system/state/kernel
kv() { sed -n "s/^$1=//p" $K; }
# the old kernel is linux-virt's, the new one linux-lts's
case $(uname -r) in *-virt) RUN=old ;; *-lts) RUN=new ;; esac
rel() { for m in /run/glassine/system/modules/*-"$1"; do echo "${m##*/}"; done; }
# shellcheck disable=SC2034  # OLD: read by install_ through eval
OLD=$(rel virt) NEW=$(rel lts)
# the orderly restart with a reason, as the bootloader's stand-in hears it
printf '#!/bin/sh\necho "QTEST REBOOT-REASON $1"\nsync; reboot -f\n' > /run/reboot-clean; chmod 755 /run/reboot-clean
export GLASSINE_BI_REBOOT_CLEAN=/run/reboot-clean
BI=glassine-bootimg
done_() {   # done_ [trial]: end the step: ask for the trial (which restarts), or restart
    echo "QTEST checks: $fails failed"
    [ $fails = 0 ] && echo "QTEST DONE"
    sync
    if [ "${1:-}" = trial ] && [ $fails = 0 ]; then $BI reboot-test; echo "QTEST FAIL reboot-test returned"; fi
    reboot -f
}
install_() {    # install_ WHICH INITRAMFS
    ok "install the $1 kernel with start disk $2" "$BI install $(eval echo \$"$1") --dtb reader@aaaa --initramfs $2"
    ok "the trial slot written, state candidate" "$BI status | grep -qx state=candidate"
}
sleep 1
ok "/ is the deployment, the system partition found by its identity" "[ \"\$(cat /run/glassine/booted)\" = d1 ] && dmesg | grep -q 'root partition PARTUUID=5a0c3e7d-03 is /dev/vda3'"
ok "a 32-bit ARM userland" "[ -e /lib/ld-musl-armhf.so.1 ]"
case $STEP in
1)  ok "the installed (old) kernel runs" "[ $RUN = old ]"
    install_ NEW c1; done_ trial ;;
2)  ok "the trial runs the new kernel" "[ $RUN = new ]"
    ok "the trial is healthy: accepted" "GLASSINE_BI_HEALTH=true $BI promote"
    ok "the new kernel is current, the old one previous" "[ \"\$(kv current)\" = $NEW ] && [ -z \"\$(kv candidate)\" ] && [ -n \"\$(kv previous_img)\" ]"
    ok "kernels: the default slot holds the new one" "$BI kernels | grep -qx '$NEW default-slot'"
    done_ ;;
3)  ok "the next start is the new kernel" "[ $RUN = new ]"
    $BI promote || :
    install_ OLD c2; done_ trial ;;
5)  ok "after the panic the new kernel still starts" "[ $RUN = new ]"
    $BI promote || :
    ok "the panicked trial is recorded as failed" "[ -n \"\$(kv failed_img)\" ] && [ -z \"\$(kv candidate_img)\" ] && [ \"\$(kv current)\" = $NEW ]"
    install_ OLD c3; done_ trial ;;
7)  ok "after the failed start the new kernel still starts" "[ $RUN = new ]"
    $BI promote || :
    ok "that trial is recorded as failed" "[ -n \"\$(kv failed_img)\" ] && [ -z \"\$(kv candidate_img)\" ]"
    install_ OLD c1; done_ trial ;;
8)  ok "the trial runs the old kernel" "[ $RUN = old ]"
    GLASSINE_BI_HEALTH=false $BI promote || :
    ok "unhealthy: failed, not accepted" "[ -n \"\$(kv failed_img)\" ] && [ \"\$(kv current)\" = $NEW ]"
    done_ ;;
9)  ok "the new kernel still starts" "[ $RUN = new ]"
    ok "state failed, no candidate, current the new kernel" "$BI status | grep -qx state=failed && [ \"\$(kv current)\" = $NEW ]"
    done_ ;;
*)  ok "no step $STEP is expected to reach the system" false; done_ ;;
esac
