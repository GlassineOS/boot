#!/bin/sh
# A 32-bit ARM device with numbered boot slots in QEMU (specs/016 SC-003): the real
# initramfs (build-initramfs.sh, built as armv7) and glassine-bootimg on an MBR disk
# (p1 boot, p2 trial, p3 btrfs system, p4 ext4 userdata; partitions by PARTUUID=),
# two real zImage kernels (Alpine's linux-virt as the installed one, linux-lts as
# the new one). This script stands in for the bootloader: each boot takes the
# kernel, ramdisk and command line from the boot image in p1, or in p2 once when the
# guest asked for "recovery" before it restarted, and hands them to QEMU's -kernel
# loader. It says nothing about the device's bootloader, whose one-time start is
# not shown on hardware, nor about its storage or watchdogs.
#   1  p1: the old kernel; installs the new one (p2) and asks for its trial
#   2  p2: the trial is healthy and accepted: p1 gets the new kernel
#   3  p1: the new kernel; installs the old one with a start disk that panics
#   4  p2: panics
#   5  p1: the new kernel; the trial is recorded failed; installs one whose
#      initramfs can't assemble the system
#   6  p2: fails before switch_root and restarts at once
#   7  p1: recorded failed; installs a healthy one
#   8  p2: boots, its health check fails
#   9  p1: the new kernel still, the last one recorded failed
# Every write of the slots is made by the device's own tools in the guest.
#
# Not part of `make check`. Needs Docker, a buildx builder that can build
# linux/arm/v7 (QEMU_BUILDER, default "default") and an image with
# qemu-system-arm (QEMU_IMAGE; else Alpine's package, installed per boot).
# No loop devices, no privileges.
#   armv7.sh OUTDIR     exit 0 = every QTEST check passed; logs in OUTDIR
set -eu
D=$(cd "$(dirname "$0")" && pwd)
P=$(cd "$D/../.." && pwd)
[ $# = 1 ] || { echo "usage: armv7.sh OUTDIR" >&2; exit 2; }
mkdir -p "$1"; OUT=$(cd "$1" && pwd)
CAPS='--memory 4g --cpus 6'
rm -f "$OUT"/boot*.log "$OUT/flag"

# --- the armv7 files: kernels, initramfs, boot modules, the base ------------------
cat > "$OUT/Dockerfile" <<'DOCKERFILE'
FROM alpine:3.22 AS build
RUN apk add -q linux-virt linux-lts kmod busybox-static busybox-extras e2fsprogs e2fsprogs-extra cpio gzip python3
COPY . /p
RUN sh /p/test/qemu/armv7-files.sh /out
FROM scratch
COPY --from=build /out /
DOCKERFILE
docker buildx build --builder "${QEMU_BUILDER:-default}" --platform linux/arm/v7 -f "$OUT/Dockerfile" \
    --output "type=local,dest=$OUT/files" "$P"

# --- the disk ----------------------------------------------------------------------
# shellcheck disable=SC2086  # CAPS
docker run --rm $CAPS -v "$P":/p:ro -v "$OUT":/out alpine:3.22 sh /p/test/qemu/armv7-disk.sh

# --- the boots ----------------------------------------------------------------------
QIMG=${QEMU_IMAGE:-alpine:3.22}
boot() {    # boot N: what the bootloader does, then one start until QEMU ends
    slot=1
    if [ "$(cat "$OUT/flag" 2>/dev/null)" = recovery ]; then slot=2; fi
    rm -f "$OUT/flag"       # cleared before the image is loaded
    echo "--- boot $1: slot $slot"
    # shellcheck disable=SC2086  # CAPS
    docker run --rm $CAPS -v "$P":/p:ro -v "$OUT":/out "$QIMG" sh -c "
        command -v qemu-system-arm >/dev/null || apk add -q qemu-system-arm >/dev/null
        command -v python3 >/dev/null || apk add -q python3 >/dev/null
        python3 -I /p/test/qemu/armv7-slot.py /out/disk.img $slot /tmp/k /tmp/r /tmp/c || exit 3
        timeout ${QTEST_BOOT_TIMEOUT:-600} qemu-system-arm -M virt,highmem=off -cpu cortex-a15 -smp 2 -m 768 -nographic -no-reboot \
            -kernel /tmp/k -initrd /tmp/r -append \"\$(cat /tmp/c) qtest.step=$1\" \
            -drive if=none,id=d,file=/out/disk.img,format=raw -device virtio-blk-device,drive=d" > "$OUT/boot$1.log" 2>&1 || {
        echo "QTEST FAIL boot $1: QEMU ended with an error or the time limit" | tee -a "$OUT/boot$1.log"; }
    grep -a '^QTEST\|glassine-boot:\|Kernel panic' "$OUT/boot$1.log" | sed 's/\r$//' || :
    if grep -aq 'QTEST REBOOT-REASON recovery' "$OUT/boot$1.log"; then echo recovery > "$OUT/flag"; fi
    echo "$slot" > "$OUT/slot$1"
}
ck() {      # ck N PATTERN WHAT: a line the boot must have printed
    if grep -aq "$2" "$OUT/boot$1.log"; then echo "QTEST ok boot $1: $3" | tee -a "$OUT/boot$1.log"
    else echo "QTEST FAIL boot $1: $3" | tee -a "$OUT/boot$1.log"; fi
}
sl() {      # sl N SLOT: which slot the bootloader stand-in started
    if [ "$(cat "$OUT/slot$1")" = "$2" ]; then echo "QTEST ok boot $1: started from slot $2" | tee -a "$OUT/boot$1.log"
    else echo "QTEST FAIL boot $1: started from slot $2" | tee -a "$OUT/boot$1.log"; fi
}
n=1
for s in 1 2 1 2 1 2 1 2 1; do boot $n; sl $n $s; n=$((n + 1)); done
for n in 1 2 3 5 7 8 9; do ck $n 'QTEST DONE' 'the check script ran to its end, nothing failed'; done
ck 4 'Kernel panic' 'the broken start disk panics'
ck 6 'the kernel trial FAILED before switch_root: back to the default slot' 'a trial that fails in the initramfs restarts'
pass=$(cat "$OUT"/boot*.log | grep -ac '^QTEST ok' || true)
fail=$(cat "$OUT"/boot*.log | grep -ac '^QTEST FAIL' || true)
echo "qemu armv7 (numbered slots): $pass ok, $fail FAIL"
[ "$fail" = 0 ] && [ "$pass" -ge 40 ]
