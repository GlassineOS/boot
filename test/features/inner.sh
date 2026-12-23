#!/bin/sh
set -u
W=/w; mkdir -p $W
F=/p/lib/glassine-kernel-features T=/p/conf/kernel-features
fails=0
ok() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fails=$((fails + 1)); fi; }
tbl() { printf '%s\n' "$@" > $W/t; }
cfg() { printf '%s\n' "$@" > $W/c; }
ok "the shipped table is valid and starts with features=<N>" "[ \"\$(sh $F check $T)\" = \"\$(grep -m 1 -x 'features=[1-9][0-9]*' $T)\" ]"
ok "every name of the shipped table is lower case words" "! grep -v '^#' $T | awk 'NF > 1 { print \$1 }' | grep -v '^[a-z0-9][a-z0-9-]*\$'"
tbl 'features=3' '# a comment' 'btrfs CONFIG_BTRFS_FS=y|m' 'zram-wb CONFIG_ZRAM=y|m CONFIG_ZRAM_WRITEBACK=y   # tail' 'builtin CONFIG_FOO=y'
cfg 'CONFIG_BTRFS_FS=m' 'CONFIG_ZRAM=y' 'CONFIG_ZRAM_WRITEBACK=y' 'CONFIG_FOO=m'
ok "derive: y|m takes a module, an AND takes both, y refuses m; table order, features= the version" "[ \"\$(sh $F derive $W/t $W/c)\" = 'provides=btrfs zram-wb
features=3' ]"
cfg '# CONFIG_BTRFS_FS is not set' 'CONFIG_ZRAM=y' 'CONFIG_FOO=y' 'CONFIG_ZRAM_WRITEBACK=m'
ok "derive: an option not set, or m where y is wanted: not provided" "[ \"\$(sh $F derive $W/t $W/c)\" = 'provides=builtin
features=3' ]"
cfg 'CONFIG_ZRAM=y'
ok "derive: an AND with one option missing: not provided; nothing provided: an empty provides=" "[ \"\$(sh $F derive $W/t $W/c)\" = 'provides=
features=3' ]"
cfg 'CONFIG_BTRFS_FS_POSIX_ACL=y'
ok "derive: an option that only starts like the wanted one doesn't count" "[ \"\$(sh $F derive $W/t $W/c | head -n 1)\" = 'provides=' ]"
ok "derive: the shipped table on an empty config: no feature, the version" "printf '' > $W/c; sh $F derive $T $W/c | grep -qx 'provides=' && sh $F derive $T $W/c | grep -qx \"\$(grep -m 1 '^features=' $T)\""
ok "derive: the shipped table on a config with btrfs and overlay built in" "printf 'CONFIG_BTRFS_FS=y\nCONFIG_OVERLAY_FS=y\n' > $W/c; sh $F derive $T $W/c | grep -qx 'provides=btrfs overlayfs'"
bad() { printf '%s\n' "$2" > $W/b; ok "check: $1 refused" "! sh $F check $W/b 2>$W/err && [ -s $W/err ]"; }
bad "no features= line" 'btrfs CONFIG_BTRFS_FS=y'
bad "features=0" 'features=0'
bad "features= not first" "$(printf 'btrfs CONFIG_X=y\nfeatures=1')"
bad "a name twice" "$(printf 'features=1\na CONFIG_X=y\na CONFIG_Y=y')"
bad "a bad name" "$(printf 'features=1\nBad CONFIG_X=y')"
bad "a name with no condition" "$(printf 'features=1\nbtrfs')"
bad "a condition that is no option" "$(printf 'features=1\nbtrfs BTRFS=y')"
bad "a value of n" "$(printf 'features=1\nbtrfs CONFIG_X=n')"
bad "an empty file" ""
ok "an unreadable table or config: exit 1; a bad command or argument count: exit 2" "sh $F check $W/none 2>/dev/null; a=\$?; sh $F derive $T $W/none 2>/dev/null; b=\$?; sh $F frob $T 2>/dev/null; c=\$?; sh $F derive $T 2>/dev/null; [ \$a\$b\$c\$? = 1122 ]"
[ $fails = 0 ] && echo "0 failed" || { echo "$fails FAILED"; exit 1; }
