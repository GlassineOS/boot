# SPDX-License-Identifier: GPL-2.0-or-later
# glassine-device.sh: device data (docs/kernel-artifacts.md, "Device data"): the
# list a device ships, the seed on its DEVICE_PART, and the initramfs's step.
# Sourced by glassine-device-seed and by the boot initramfs. busybox ash only.
#
# The list (/usr/share/glassine/device-data.list in the root, format=1): the
# first line "format=1", then one entry per line, "NAME SOURCE [CHECK]"; "#"
# starts a comment. NAME: the path in the seed (relative, no "."/".." parts or
# hidden parts, not "manifest"); NAME.* with a SOURCE ending in .*: a split
# image, a .mdt and the parts .bNN its ELF program headers need (gd_mdt_parts).
# SOURCE: PART:/PATH.
# CHECK: wbf (a waveform header), none when left out.
#
# The seed: glassine/ on DEVICE_PART (ext4): "manifest" (format=1, then one line
# per file: NAME SOURCE SHA256) and the files. A line whose file is missing
# isn't held, but its sha256 stays recorded (a changed source is taken only on
# an explicit refresh). The seed may be bound when every file it holds
# verifies and it holds no file the manifest doesn't name (gd_verify).

GD_LIST_FORMAT=1
GD_MANIFEST_FORMAT=1
gd_log() { echo "glassine-device: $*" >&2; }

# gd_sha FILE: its sha256
gd_sha() { sha256sum < "$1" | cut -d' ' -f1; }

# gd_list FILE DEVICE_PART: the entries, one per line "NAME SOURCE CHECK".
# 0 = entries printed; 1 = no file, or no entries (no device data); 2 = an
# invalid list (said with gd_log; nothing is seeded from it); 3 = a format
# newer than this code.
gd_list() {
    [ -r "$1" ] || return 1
    _gd_f=$(head -n 1 "$1")
    case $_gd_f in
    "format=$GD_LIST_FORMAT") ;;
    format=*) _gd_v=${_gd_f#format=}
        case $_gd_v in ''|*[!0-9]*) gd_log "$1: bad first line '$_gd_f'"; return 2 ;; esac
        [ "$_gd_v" -gt "$GD_LIST_FORMAT" ] && { gd_log "$1: format $_gd_v is newer than this tool ($GD_LIST_FORMAT)"; return 3; }
        gd_log "$1: unknown format $_gd_v"; return 2 ;;
    *) gd_log "$1: the first line is not format=$GD_LIST_FORMAT"; return 2 ;;
    esac
    _gd_out=$(tail -n +2 "$1" | sed 's/#.*//' | awk -v dp="$2" '
        function bad(m) { if (!err) print "BAD " NR + 1 ": " m; err = 1; exit }
        NF == 0 { next }
        NF > 3 { bad("more than NAME SOURCE CHECK") }
        NF < 2 { bad("a name and a source are needed") }
        {
            n = $1; s = $2; c = (NF == 3 ? $3 : "none")
            if (n ~ /^\// || n ~ /\/$/ || n ~ /\/\//) bad("name " n ": not a relative path")
            k = split(n, p, "/")
            for (i = 1; i <= k; i++) if (p[i] ~ /^\./) bad("name " n ": a . or .. or hidden part")
            if (n == "manifest") bad("name manifest is the seed'"'"'s own")
            if (n !~ /^[A-Za-z0-9._\/+@-]+(\.\*)?$/ || n ~ /\*./) bad("name " n ": bad characters")
            if (s !~ /^[A-Za-z0-9._+-]+:\//) bad("source " s ": not PART:/PATH")
            part = s; sub(/:.*/, "", part); path = s; sub(/^[^:]*:/, "", path)
            if (path ~ /(^|\/)\.\.?(\/|$)/ || path ~ /\/\//) bad("source " s ": . or .. in the path")
            if (path !~ /^[A-Za-z0-9._\/+@-]+(\.\*)?$/ || path ~ /\*./) bad("source " s ": bad characters")
            if ((n ~ /\.\*$/) != (path ~ /\.\*$/)) bad(n ": a split image pattern needs NAME.* and PATH.*")
            if (dp != "" && part == dp) bad(n ": its source is on DEVICE_PART (" dp "), where the seed lives")
            if (c !~ /^[a-z0-9]+$/) bad(n ": bad check " c)
            if (n in seen) bad("name " n " twice")
            seen[n] = 1
            out[++k2] = n " " s " " c
        }
        END { if (!err) for (i = 1; i <= k2; i++) print out[i] }') || return 2
    case $_gd_out in
    BAD*) gd_log "$1: line ${_gd_out#BAD }"; return 2 ;;
    '') return 1 ;;
    esac
    printf '%s\n' "$_gd_out"
}

# gd_part_dev NAME: /dev/<node> of the GPT partition NAME, from sysfs (no udev
# links this early); GD_SYS_BLOCK stands in for /sys/class/block in tests. NAME
# PARTUUID=<id>: the one partition with that identity (gp_dev,
# lib/glassine-bootpart.sh, which the caller sources)
gd_part_dev() {
    case $1 in PARTUUID=*)
        command -v gp_dev >/dev/null || { gd_log "$1: no glassine-bootpart.sh to find it by identity"; return 1; }
        ( GLASSINE_BI_SYSBLOCK=${GD_SYS_BLOCK:-${GLASSINE_BI_SYSBLOCK:-/sys/class/block}}; export GLASSINE_BI_DEVDIR=/dev
          gp_dev "$1" || { gd_log "$GP_WHY"; exit 1; }
          echo "$GP_SPEC_DEV" )
        return ;;
    esac
    for _gd_u in "${GD_SYS_BLOCK:-/sys/class/block}"/*/uevent; do
        grep -qx "PARTNAME=$1" "$_gd_u" 2>/dev/null || continue
        echo "/dev/$(sed -n 's/^DEVNAME=//p' "$_gd_u")"
        return 0
    done
    return 1
}

# gd_mounted_rw DEV [MOUNTS]: DEV is mounted read-write somewhere (MOUNTS:
# /proc/mounts); devices compared by number, whatever node a mount names
gd_mounted_rw() {
    _gd_w=$(stat -L -c %t:%T "$1" 2>/dev/null) || return 1
    while read -r _gd_s _gd_mp _gd_t _gd_o _gd_r; do
        case $_gd_s in /dev/*) ;; *) continue ;; esac
        case ,$_gd_o, in *,rw,*) ;; *) continue ;; esac
        [ "$(stat -L -c %t:%T "$_gd_s" 2>/dev/null)" = "$_gd_w" ] && return 0
    done < "${2:-/proc/mounts}"
    return 1
}

# gd_has_entries FILE: the list exists and names at least one file (a quick
# look: whether the device has device data at all; validity is gd_list's)
gd_has_entries() {
    [ -r "$1" ] || return 1
    tail -n +2 "$1" | sed 's/#.*//' | grep -q '[^[:space:]]'
}

# gd_verify DIR: DIR (a seed's glassine/) may be bound: its manifest is
# format=1, every file a line names that is there matches its sha256, and
# there is no other file (no temp file of a cut-off write, nothing unverified)
gd_verify() {
    [ "$(head -n 1 "$1/manifest" 2>/dev/null)" = "format=$GD_MANIFEST_FORMAT" ] || return 1
    _gd_names=$(tail -n +2 "$1/manifest" | while read -r _gd_n _gd_s _gd_h; do
            [ -n "$_gd_n" ] || continue
            if [ -e "$1/$_gd_n" ] || [ -L "$1/$_gd_n" ]; then
                [ -f "$1/$_gd_n" ] && [ ! -L "$1/$_gd_n" ] && [ "$(gd_sha "$1/$_gd_n")" = "$_gd_h" ] || { echo "/BAD"; exit 1; }
            fi
            echo "$_gd_n"
        done) || return 1
    # every non-directory under DIR is the manifest or a file it names
    (cd "$1" && find . ! -type d) | while read -r _gd_p; do
        _gd_p=${_gd_p#./}
        [ "$_gd_p" = manifest ] && continue
        printf '%s\n' "$_gd_names" | grep -Fxq -- "$_gd_p" || exit 1
    done
}

# gd_held DIR NAME SOURCE: the seed holds NAME from SOURCE: its line, and the
# file there, matching
gd_held() {
    _gd_l=$(awk -v n="$2" 'NR > 1 && $1 == n { print; exit }' "$1/manifest" 2>/dev/null)
    [ -n "$_gd_l" ] || return 1
    set -- "$1" $_gd_l "$3"
    [ "$3" = "$5" ] && [ -f "$1/$2" ] && [ ! -L "$1/$2" ] && [ "$(gd_sha "$1/$2")" = "$4" ]
}

# gd_parts DIR NAMESTEM SOURCESTEM: the lines of a split image in the manifest:
# NAMESTEM.mdt and NAMESTEM.bNN, as "NAME SOURCE SHA256"
gd_parts() {
    awk -v n="$2" -v s="$3" 'NR > 1 {
        if ($1 == n ".mdt" && $2 == s ".mdt") print
        else if (index($1, n ".b") == 1 && substr($1, length(n) + 3) ~ /^[0-9]+$/ && $2 == s substr($1, length(n) + 1)) print
    }' "$1/manifest" 2>/dev/null
}

# gd_mdt_parts MDT: the parts a split image's .mdt needs, as the kernel's mdt
# loader requests them (drivers/soc/qcom/mdt_loader.c): one line per program
# header index NN (two digits, "%02d") of a segment that is loadable as the
# loader counts it (PT_LOAD, not the hash segment, p_memsz > 0), has
# p_filesz > 0, and isn't wholly inside the .mdt itself (p_offset + p_filesz
# > the .mdt's size). ELF32 and ELF64, little-endian. 1 = not such an ELF file.
gd_mdt_parts() {
    [ -f "$1" ] || return 1
    od -A n -t u1 -v "$1" 2>/dev/null | awk '
        { for (i = 1; i <= NF; i++) b[n++] = $i }
        function u(o, k,   v, i) { v = 0; for (i = k - 1; i >= 0; i--) v = v * 256 + b[o + i]; return v }
        END {
            if (n < 52 || b[0] != 127 || b[1] != 69 || b[2] != 76 || b[3] != 70 || b[5] != 1) exit 1
            if (b[4] == 1) { po = u(28, 4); pe = u(42, 2); pn = u(44, 2); if (pe != 32) exit 1 }
            else if (b[4] == 2) { if (n < 64) exit 1; po = u(32, 8); pe = u(54, 2); pn = u(56, 2); if (pe != 56) exit 1 }
            else exit 1
            if (po + pe * pn > n) exit 1
            for (i = 0; i < pn; i++) {
                h = po + i * pe
                if (b[4] == 1) { t = u(h, 4); o = u(h + 4, 4); fs = u(h + 16, 4); ms = u(h + 20, 4); fl = u(h + 24, 4) }
                else { t = u(h, 4); fl = u(h + 4, 4); o = u(h + 8, 8); fs = u(h + 32, 8); ms = u(h + 40, 8) }
                # PT_LOAD = 1; the segment type in flags bits 24-26, 2 = the hash segment
                if (t == 1 && int(fl / 16777216) % 8 != 2 && ms > 0 && fs > 0 && o + fs > n) printf "%02d\n", i
            }
        }'
}

# gd_held_split DIR NAME SOURCE: the seed holds the split image NAME.* from
# SOURCE.*: its .mdt and every part the seed's .mdt needs, all there and
# matching (no source is read)
gd_held_split() {
    _gd_n=${2%.\*} _gd_s=${3%.\*}
    gd_held "$1" "$_gd_n.mdt" "$_gd_s.mdt" || return 1
    _gd_need=$(gd_mdt_parts "$1/$_gd_n.mdt") || return 1
    for _gd_i in $_gd_need; do
        gd_held "$1" "$_gd_n.b$_gd_i" "$_gd_s.b$_gd_i" || return 1
    done
}

# gd_complete DIR ENTRIES: every entry ("NAME SOURCE CHECK" lines) is held
gd_complete() {
    gd_verify "$1" || return 1
    printf '%s\n' "$2" | while read -r _gd_n _gd_s _gd_c; do
        [ -n "$_gd_n" ] || continue
        case $_gd_n in
        *.\*) gd_held_split "$1" "$_gd_n" "$_gd_s" || exit 1 ;;
        *) gd_held "$1" "$_gd_n" "$_gd_s" || exit 1 ;;
        esac
    done
}

# gd_fw_path SEEDDIR CMDLINE PARAM: the kernel searches SEEDDIR/firmware first:
# its path written to the firmware loader's parameter, with no newline (the
# kernel keeps the value verbatim), unless the command line sets
# firmware_class.path itself or the seed has no firmware/. SEEDDIR as the
# booted system sees it (/run/glassine/device). 0 = set or not needed.
gd_fw_path() {
    [ -d "$1/firmware" ] || return 0
    grep -q 'firmware_class\.path=' "$2" 2>/dev/null && return 0
    printf '%s' "${4:-$1}/firmware" > "$3"
}

# gd_boot ROOT DEV CMDLINE PARAM: the initramfs's step, after gr_carry (ROOT/run
# is the new root's tmpfs). Only called with a list that names files (FR-002).
# DEV: DEVICE_PART's node. Its journal needing recovery, no seed, or a seed
# that doesn't verify: nothing is bound (the seed service fills and binds it).
# Otherwise DEV ro,noload on ROOT/run/glassine/device-part, its glassine/ bound
# read-only on ROOT/run/glassine/device, and the firmware path set.
# Without dumpe2fs and debugfs (a soft start runs from the kept assembly: busybox
# and the boot libraries only, 013 FR-025) the journal is not checked: DEV is
# mounted the same way, and the seed's verification decides (a view that misses
# journalled writes doesn't verify, so nothing is bound).
gd_boot() {
    _gd_m=$1/run/glassine/device-part _gd_d=$1/run/glassine/device _gd_e2=1
    command -v dumpe2fs >/dev/null 2>&1 && command -v debugfs >/dev/null 2>&1 || _gd_e2=0
    if [ $_gd_e2 = 1 ]; then
        # a private directory (mktemp -d, mode 0700), no fixed names in /tmp
        _gd_t=$(mktemp -d "${GD_TMP:-/tmp}/gd.XXXXXX" 2>/dev/null) || { gd_log "no private temporary directory: nothing bound"; return 0; }
        if ! dumpe2fs -h "$2" > "$_gd_t/dumpe2fs" 2>"$_gd_t/err"; then
            gd_log "$2 can't be read as ext4 ($(grep -v '^dumpe2fs [0-9]' "$_gd_t/err" | head -n 1)): nothing bound"; rm -rf "$_gd_t"; return 0
        fi
        if grep -q '^Filesystem features:.*needs_recovery' "$_gd_t/dumpe2fs"; then
            gd_log "the journal of $2 needs recovery: nothing bound (the seed service replays it)"; rm -rf "$_gd_t"; return 0
        fi
        rm -rf "$_gd_t"
        debugfs -R 'stat /glassine/manifest' "$2" 2>/dev/null | grep -q '^Inode:' ||
            { gd_log "no seed on $2 yet (the seed service makes it)"; return 0; }
    fi
    mkdir -p "$_gd_m" "$_gd_d" && mount -t ext4 -o ro,noload "$2" "$_gd_m" ||
        { gd_log "cannot mount $2 read-only: nothing bound"; return 0; }
    if [ $_gd_e2 = 0 ] && [ ! -f "$_gd_m/glassine/manifest" ]; then
        umount "$_gd_m"
        gd_log "no seed on $2 yet (the seed service makes it)"; return 0
    fi
    if ! gd_verify "$_gd_m/glassine"; then
        umount "$_gd_m"
        gd_log "the seed on $2 doesn't verify: nothing bound (the seed service repairs it)"; return 0
    fi
    if ! { mount --bind "$_gd_m/glassine" "$_gd_d" && mount -o remount,bind,ro "$_gd_d"; }; then
        umount "$_gd_d" 2>/dev/null; umount "$_gd_m"
        gd_log "cannot bind the seed: nothing bound"; return 0
    fi
    if gd_fw_path "$_gd_d" "$3" "$4" /run/glassine/device; then
        gd_log "seed bound on /run/glassine/device$([ -d "$_gd_d/firmware" ] && echo ', firmware path set')"
    else gd_log "seed bound on /run/glassine/device; the firmware path could not be set"; fi
}
