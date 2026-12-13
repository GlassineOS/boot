#!/bin/sh
# Host test of a kexec trial boot (docs/boot.md, "Trial boots"): gr_boot_trial on a real
# btrfs system partition attached read-only, the merged root it makes (/home, /var and
# /etc on the tmpfs upper, userdata never opened), gr_carry's marker, the return
# service and the masked power daemons the init places (trial_inject, taken from the
# init), and the refusals and no-ops of every tool that writes a state or boot record.
# Needs a privileged container (loop devices, mounts).
#   test.sh            exit 0 = all checks pass
set -eu
D=$(cd "$(dirname "$0")" && pwd)
P=$(cd "$D/../.." && pwd)
docker run --rm --privileged -v "$P":/p:ro alpine:3.22 sh -c 'apk add -q btrfs-progs e2fsprogs >/dev/null 2>&1; sh /p/test/trial/inner.sh'
