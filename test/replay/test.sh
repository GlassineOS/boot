#!/bin/sh
# Host test of the package replay (glassine-deploy stage): real apk in a chroot of
# the new base, real packages from Alpine's repositories, a btrfs system partition
# and an ext4 userdata as loop devices. Needs a privileged container and network.
#   test.sh            exit 0 = all checks pass
set -eu
D=$(cd "$(dirname "$0")" && pwd)
P=$(cd "$D/../.." && pwd)
# what the replay stores the files with (glassine-layer), on its own first
sh "$D/../layer/test.sh"
# both package managers there are: apk 2 (3.22) and apk 3 (3.24)
for v in ${REPLAY_ALPINE:-3.22 3.24}; do
    echo "== Alpine $v"
    docker run --rm --privileged -v "$P":/p:ro "alpine:$v" sh -c 'apk add -q btrfs-progs e2fsprogs util-linux build-base python3 >/dev/null 2>&1; sh /p/test/replay/inner.sh'
done
