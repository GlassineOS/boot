#!/bin/sh
# A 32-bit ARM device behind a base layer in QEMU (specs/018, docs/boot-partition.md
# "A FAT area behind a base layer"): the real base layer (U-Boot with its `glassine`
# command), the real loader and Alpine's kernels (with the EFI stub), on the MBR disk
# of armv7.sh (p1 boot, p2 trial, p3 btrfs system, p4 ext4 userdata). The driver
# (armv7-loader.py) stands in for the maker's bootloader; every write of the disk is
# made by the device's own tools in the guest.
#   a  a first start the old way; `bootarea make` and `base` on p2, recovery once, the
#      chain from p2; then on p1; an ordinary start through p1
#   b  a new kernel installed, tried, accepted
#   c  trials that panic, fail in the initramfs, hang before userspace, fail health
#   d  the accepted set damaged, and hanging every time
#   e  neither set starts
#   f  power cuts in install, the trial request and accept, at every write and at
#      random moments
#   g  the recovery (a stand-in image): there from `bootarea make`; `reboot recovery`
#      starts it once; both sets damaged lead to it; `recovery install` updates it,
#      with a power cut at every write of the update
# After every start: everything outside the boot area and p3/p4 as before.
#
# Not part of `make check`. Needs Docker, a buildx builder for linux/arm/v7
# (QEMU_BUILDER, default "default"), and three files that are not in this repository:
#   UBOOT=   u-boot.bin of the base layer's emulator build (qemu_arm_defconfig)
#   LOADER=  an armv7 glassine-loader.efi (GlassineOS/loader, make ARCH=armv7)
#   PACK=    the base layer's tools/pack-loader.py
# No loop devices on the host, no privileges.
#   armv7-loader.sh OUTDIR [STEP...]   (a to g, default all; c to f run a and b first,
#                                      g alone starts from the new disk)
# QTEST_OPS names the operations of step f to cut, QTEST_SEED its random moments.
# exit 0 = every check passed, 77 = skipped; logs in OUTDIR/logs
set -eu
D=$(cd "$(dirname "$0")" && pwd)
P=$(cd "$D/../.." && pwd)
[ $# -ge 1 ] || { echo "usage: armv7-loader.sh OUTDIR [STEP...]" >&2; exit 2; }
for v in UBOOT LOADER PACK; do
    eval "f=\${$v:-}"
    # shellcheck disable=SC2154
    [ -r "$f" ] || { echo "armv7-loader.sh: SKIPPED: $v names no file (see the head of this script)"; exit 77; }
done
mkdir -p "$1"; OUT=$(cd "$1" && pwd); shift
CAPS=${QTEST_CAPS:---cpus 5 --memory 6g}
mkdir -p "$OUT/in"
cp "$UBOOT" "$OUT/in/u-boot.bin"; cp "$LOADER" "$OUT/in/loader.efi"; cp "$PACK" "$OUT/in/pack-loader.py"

cat > "$OUT/Dockerfile" <<'DOCKERFILE'
FROM alpine:3.22 AS build
RUN apk add -q linux-virt linux-lts kmod busybox-static busybox-extras e2fsprogs e2fsprogs-extra cpio gzip python3 dosfstools
COPY . /p
RUN sh /p/test/qemu/armv7-files.sh /out && sh /p/test/qemu/armv7-loader-files.sh /out
FROM scratch
COPY --from=build /out /
DOCKERFILE
rm -rf "$OUT/files"
docker buildx build --builder "${QEMU_BUILDER:-default}" --platform linux/arm/v7 -f "$OUT/Dockerfile" \
    --output "type=local,dest=$OUT/files" "$P"

printf 'FROM alpine:3.22\nRUN apk add -q qemu-system-arm python3 dtc coreutils\n' | docker build -q -t glassine-qtest-loader - >/dev/null
run() {     # run ARGS: the driver
    # shellcheck disable=SC2086  # CAPS
    docker run --rm $CAPS -v "$P":/p:ro -v "$OUT":/out -v "$OUT/in":/in:ro -e QTEST_SEED="${QTEST_SEED:-}" -e QTEST_OPS="${QTEST_OPS:-install request promote}" \
        glassine-qtest-loader python3 -B /p/test/qemu/armv7-loader.py "$@"
}
run images /out
# shellcheck disable=SC2086  # CAPS
docker run --rm $CAPS -v "$P":/p:ro -v "$OUT":/out -e QTEST_STARTS="c1 c2 c3 $(for n in 1 2 3 4 5 6 7; do printf '00000000000%s@1 ' $n; done)" \
    -e QTEST_DISK_HOOK=/p/test/qemu/armv7-loader-disk.sh alpine:3.22 sh /p/test/qemu/armv7-disk.sh
run run /out "$@"
