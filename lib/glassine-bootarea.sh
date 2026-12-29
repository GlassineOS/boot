# SPDX-License-Identifier: GPL-2.0-or-later
# shellcheck disable=SC2034,SC2154  # variables shared with glassine-kernel.sh and glassine-bootpart.sh
# glassine-bootarea.sh: `glassine-bootimg bootarea make|base`, for a board whose boot
# partition holds a base image at its start and a FAT area from BOOT_OFFSET on
# (docs/boot-partition.md, "A FAT area behind a base layer", "Making the area"). Sourced
# by gk_main of glassine-kernel.sh, which it uses (with glassine-bootpart.sh): the set
# is assembled as `install` assembles one, the image written as a default slot is.
#
# make   a new FAT16/FAT32 file system (label GLASSINE) in the area, the set of REL and
#        both slots of the loader record, everything read back, then read again after a
#        remount. The slots are written last, so a cut leaves no record that names
#        something unwritten. state/kernel is not changed: the first start of the set
#        records it (gk_ue_convert).
# base   an Android boot image at the partition's start, below BOOT_OFFSET, its first
#        4096 bytes written last, read back; the area is not touched.
#
# Refused before the first byte: a target that is no partition, not on the system
# partition's disk, the system, data or device partition, one that starts before
# WRITE_MIN_SECTOR or is mounted; the default slot (BOOT_PART, DEFAULT_DEV, or the one
# this start came from) without --default-slot.

gk_area_usage() {
    echo "usage: glassine-bootimg bootarea make DEV|PARTUUID=ID --set REL --dtb DEVICE@ID [--initramfs COMMIT12@ID] [--key K=V]... [--force] [--default-slot]" >&2
    echo "       glassine-bootimg bootarea base DEV|PARTUUID=ID IMAGE [--default-slot]" >&2
    exit 2
}

# gk_area_id KEY BOARDVALUE: the identity of the partition KEY names on the command
# line, else the board's PARTUUID= value; 1 = neither
gk_area_id() {
    gp_cmdpart "$1" "$CMDLINE" && return 0
    case $2 in PARTUUID=*) ;; *) return 1 ;; esac
    _ai=$(printf '%s' "${2#PARTUUID=}" | tr A-F a-f)
    gp_id_ok "$_ai" || return 1
    echo "$_ai"
}
gk_area_low() { printf '%s' "$1" | tr A-Z a-z; }

# gk_area_target SPEC DEFAULTOK: SPEC is a boot partition that may be written. Sets
# AR_DEV (its node), AR_ID, AR_SYS and AR_UD (the identities of the system partition
# and userdata). Dies otherwise.
gk_area_target() {
    [ "$HANDOFF" = uefi ] && [ -n "${BOOT_OFFSET:-}" ] ||
        die "bootarea: $BOARD is not of a board with a FAT area (HANDOFF=uefi and BOOT_OFFSET)"
    case $BOOT_PART in PARTUUID=*) ;; *) die "bootarea: BOOT_PART in $BOARD is not PARTUUID=<id>" ;; esac
    gp_dev "$1" || die "bootarea: $GP_WHY"
    AR_DEV=$(readlink -f "$GP_SPEC_DEV") && [ -b "$AR_DEV" ] || die "bootarea: $1 is not a block device"
    _ad=$(cd -P "${GLASSINE_BI_SYSBLOCK:-/sys/class/block}/${AR_DEV##*/}" 2>/dev/null && pwd -P) && [ -r "$_ad/start" ] ||
        die "bootarea: $1 is not a partition (a whole disk is never written)"
    AR_ID=$(gp_part_uuid "$_ad") || die "bootarea: the identity of $1 can't be read"
    AR_SYS=$(gk_area_id glassine.system "${ROOT_PART:-}") || die "bootarea: neither this boot nor ROOT_PART in $BOARD names the system partition by its identity"
    AR_UD=$(gk_area_id glassine.userdata "${USERDATA_PART:-}") || die "bootarea: neither this boot nor USERDATA_PART in $BOARD names userdata by its identity"
    [ "$AR_ID" != "$AR_SYS" ] || die "bootarea: $1 is the system partition"
    [ "$AR_ID" != "$AR_UD" ] || die "bootarea: $1 is the data partition"
    [ "partuuid=$AR_ID" != "$(gk_area_low "${DEVICE_PART:-}")" ] || die "bootarea: $1 is the device partition"
    gp_uuid_dev "$AR_SYS" || die "bootarea: the system partition: $GP_WHY"
    _as=$(cd -P "$GP_PDIR/.." && pwd -P)
    [ "${_ad%/*}" = "$_as" ] || die "bootarea: $1 is not on the system partition's disk"
    gp_uuid_dev "$AR_ID" || die "bootarea: $GP_WHY"
    gp_write_ok "$AR_DEV" "${WRITE_MIN_SECTOR:-}" || die "bootarea: $GP_WHY"
    gp_offset_ok "$AR_DEV" "$BOOT_OFFSET" || die "bootarea: $GP_WHY"
    ! awk -v a="$AR_DEV" -v b="$GP_DEV" '$1 == a || $1 == b { f = 1 } END { exit !f }' "${GLASSINE_BI_MOUNTS:-/proc/mounts}" ||
        die "bootarea: $1 is mounted"
    if [ "$2" != 1 ]; then
        _aw=$(gp_cmdkey glassine.boot "$CMDLINE") || _aw=''
        if [ "$AR_ID" = "$(gk_area_low "${BOOT_PART#PARTUUID=}")" ] || [ "partuuid=$AR_ID" = "$(gk_area_low "$_aw")" ] ||
            { [ -n "$DEFDEV" ] && [ "$(readlink -f "$DEFDEV")" = "$AR_DEV" ]; }; then
            die "bootarea: $1 is the default slot (the running start's partition): --default-slot writes it all the same"
        fi
    fi
}

# gk_area_fat DEV: DEV holds a FAT16 or FAT32 file system of 512-byte sectors whose
# type its cluster count gives (FAT16 4085 to 65524 clusters, FAT32 from 65525)
gk_area_fat() {
    [ "$(gp_le "$1" 510 2)" = 43605 ] && [ "$(gp_le "$1" 11 2)" = 512 ] || return 1
    _fc=$(gp_le "$1" 13 1) _fr=$(gp_le "$1" 14 2) _fn=$(gp_le "$1" 16 1) _fe=$(gp_le "$1" 17 2)
    _ft=$(gp_le "$1" 19 2) _f16=$(gp_le "$1" 22 2)
    [ "${_ft:-0}" != 0 ] || _ft=$(gp_le "$1" 32 4)
    _fz=${_f16:-0}; [ "$_fz" != 0 ] || _fz=$(gp_le "$1" 36 4)
    [ "${_fc:-0}" -gt 0 ] || return 1
    _fk=$(((${_ft:-0} - _fr - _fn * _fz - (${_fe:-0} * 32 + 511) / 512) / _fc))
    if [ "${_f16:-0}" != 0 ]; then [ "$_fk" -ge 4085 ] && [ "$_fk" -lt 65525 ]; else [ "$_fk" -ge 65525 ]; fi
}

# gk_area_record KEYS OUT: the first loader record (seq=1), a slot's 16384 bytes
gk_area_record() {
    {
        printf 'format=1\nseq=1\ndefault=%s\ndefault_rec=%s\nprevious=\nprevious_rec=\ntrial=\ntrial_rec=\nrequest=\nunmarked=0\nstarted=\nstarted_why=\ndeploys=0\n' \
            "$_id" "$(gk_sha "$_at.set.rec")"
        cat "$1"
    } > "$2.body" || return 1
    { cat "$2.body"; echo "check=$(gk_sha "$2.body")"; } > "$2.rec"
    _an=$(wc -c < "$2.rec")
    [ "$_an" -le "$GP_SLOT_BYTES" ] || return 1
    { cat "$2.rec"; head -c $((GP_SLOT_BYTES - _an)) /dev/zero | tr '\000' '\n'; } > "$2"
}

# gk_area_holds DIR: the area mounted at DIR holds what was made: the set as the
# loader checks it and both slots, byte for byte
gk_area_holds() {
    gp_set_check "$1" "$_id" "$(gk_sha "$_at.set.rec")" || return 1
    for _as in a b; do
        [ "$(gp_read "$1/glassine/loader.$_as" $GP_SLOT_BYTES | sha256sum | cut -d' ' -f1)" = "$(gk_sha "$_at.slot")" ] &&
            [ "$(wc -c < "$1/glassine/loader.$_as")" = $GP_SLOT_BYTES ] || { GP_WHY="slot $_as doesn't read back"; return 1; }
    done
}

# gk_area_open MODE: the area of AR_DEV mounted (GK_BP), as gk_ue_umount unmounts it
gk_area_open() {
    mkdir -p "$GK_RUN/boot-partition" || return 1
    ! mountpoint -q "$GK_RUN/boot-partition" || { GP_WHY="$GK_RUN/boot-partition is mounted already: another writer?"; return 1; }
    gp_loop "$AR_DEV" "$BOOT_OFFSET" "$1" && gp_loop_mount "$GK_RUN/boot-partition" "$1" || return 1
    GK_BP=$GK_RUN/boot-partition GK_BPMNTD=1
}

gk_area_make() {
    [ $# -ge 1 ] || gk_area_usage
    _spec=$1; shift
    _rel='' _dtb='' _ird='' _force=0 _def=0
    _at=$TMP/glassine-bootimg.area.$$
    : > "$_at.keys" || die "cannot write in $TMP"
    while [ $# -gt 0 ]; do
        case $1 in
        --set|--dtb|--initramfs|--key) [ $# -ge 2 ] || gk_area_usage ;;
        esac
        case $1 in
        --set) _rel=$2; shift ;;
        --dtb) _dtb=$2; shift ;;
        --initramfs) _ird=$2; shift ;;
        --key)
            case $2 in *=*) ;; *) die "bootarea make: --key takes KEY=VALUE" ;; esac
            case ${2%%=*} in
            ''|*[!a-z0-9_]*) die "bootarea make: bad key in '$2'" ;;
            format|seq|check|default|default_rec|previous|previous_rec|trial|trial_rec|request|unmarked|started|started_why|deploys)
                die "bootarea make: --key ${2%%=*}: the tool writes this key itself" ;;
            esac
            case $2 in *"
"*) die "bootarea make: a value holds a newline" ;; esac
            ! grep -q "^${2%%=*}=" "$_at.keys" || die "bootarea make: --key ${2%%=*} is given twice"
            printf '%s\n' "$2" >> "$_at.keys"; shift ;;
        --force) _force=1 ;;
        --default-slot) _def=1 ;;
        *) gk_area_usage ;;
        esac
        shift
    done
    case $_rel in ''|.*|*[!A-Za-z0-9._+-]*) gk_area_usage ;; esac
    [ -n "$_dtb" ] || gk_area_usage
    gk_open rw
    [ -z "$(k writing)$(k candidate_img)" ] || die "bootarea make: a kernel candidate or an unfinished write is pending (glassine-bootimg status)"
    gk_area_target "$_spec" $_def
    _md=$SYS/modules/$_rel
    [ -r "$_md/kernel.manifest" ] || die "bootarea make: $_md has no kernel.manifest"
    gk_record_ok "$_md/kernel.manifest"
    gk_ue_image "bootarea make" "$_rel"
    _kf=$(gk_ue_kfile "$_rel")
    gk_ue_kver "$_kf" "$_rel" || die "bootarea make: $_kf is not kernel release $_rel"
    gk_dtb_ok "bootarea make" "$_dtb"
    [ -n "$_ird" ] || { _v=$(k current_img); [ -z "$_v" ] || _ird=$(man "$_v" initramfs); }
    [ -n "$_ird" ] || die "bootarea make: no current image names an initramfs; name one with --initramfs COMMIT12@ID"
    gk_rule1 "bootarea make" "$_md" "$_ird"

    # the set, assembled in RAM. A set for another partition than BOOT_PART says so on
    # its command line
    _base=$(gp_board_cmdline "$BOARD" 2>&1) || die "bootarea make: $_base"
    case " $_base " in *" glassine.boot="*) die "bootarea make: CMDLINE in $BOARD holds glassine.boot=, which the tool adds" ;; esac
    [ "$AR_ID" = "$(gk_area_low "${BOOT_PART#PARTUUID=}")" ] || _base="${_base:+$_base }glassine.boot=PARTUUID=$AR_ID"
    _e=$(gp_base_ok "$_base" 2>&1) || die "bootarea make: $_e"
    _o=$(sh "$GK_BOOTMODS" "$_md" "$_at.modules" 2>&1) || die "bootarea make: the boot modules could not be built: $(echo "$_o" | tail -n 1)"
    gp_assemble "$_at.initrd" "$BOARD" "$_irf" "$_md/microcode" "$_at.modules" || die "bootarea make: the initrd could not be assembled"
    _df=$SYS/boot/dtb/$_dtb.dtb
    _ks=$(gk_sha "$_kf") _kz=$(stat -c %s "$_kf") _is=$(gk_sha "$_at.initrd") _iz=$(stat -c %s "$_at.initrd")
    _dh=$(gk_sha "$_df") _dz=$(stat -c %s "$_df")
    _id=$(gp_set_id "$_ks" "$_is" "$_base" "$_dh")
    _cmd="${_base:+$_base }glassine.system=PARTUUID=$AR_SYS glassine.userdata=PARTUUID=$AR_UD glassine.img=$_id"
    [ ${#_cmd} -le "$GP_CMDLINE_MAX" ] || die "bootarea make: the command line would be ${#_cmd} bytes, more than $GP_CMDLINE_MAX"
    gp_set_rec "$_at.set.rec" "$_id" "$_rel" "$_ks" "$_kz" "$_is" "$_iz" "$_cmd" "$_ird" "$_dh" "$_dz" || die "bootarea make: cannot make set.rec"
    gk_area_record "$_at.keys" "$_at.slot" || die "bootarea make: the loader record doesn't fit a slot"
    _need=$(((_kz + _iz + _dz) / 1024 + 128))
    _area=$((($(gk_devsize "$AR_DEV") - BOOT_OFFSET) / 1024))
    [ "$_area" -ge "$((_need + 256))" ] || die "bootarea make: the area is $_area KiB, the set needs $_need KiB and the file system more: nothing written"

    # a record that is there stays, unless --force
    if [ "$_force" != 1 ]; then
        if gk_area_open ro 2>/dev/null; then
            gp_in_use "$GK_BP"; _r=$?
            gk_ue_umount
            [ $_r = 1 ] || die "bootarea make: $_spec holds a loader record already: --force replaces the whole area"
        else
            gp_loop "$AR_DEV" "$BOOT_OFFSET" ro || die "bootarea make: $GP_WHY"
            _r=0; gk_area_fat "$GP_LOOP" || _r=1
            gp_loop_end; exec 8<&-; GP_BDEV=''
            [ $_r = 1 ] || die "bootarea make: the area of $_spec holds a FAT file system that can't be mounted: nothing written (--force replaces it)"
        fi
    fi
    _hs=$(gk_hdr_size "$AR_DEV")
    [ -z "$_hs" ] || [ "$_hs" -le "$BOOT_OFFSET" ] ||
        log "bootarea make: the boot image at the start of $_spec ($_hs bytes) reaches into the area: the partition can't be started until \`bootarea base\` has written the base image"

    _mk=$(command -v mkfs.fat || command -v mkfs.vfat) || die "bootarea make: no mkfs.vfat (dosfstools)"
    _bits=16; [ "$_area" -lt 524288 ] || _bits=32
    gp_loop "$AR_DEV" "$BOOT_OFFSET" rw || die "bootarea make: $GP_WHY"
    "$_mk" -F $_bits -S 512 -n GLASSINE "$GP_LOOP" > "$_at.mkfs" 2>&1 ||
        die "bootarea make: $_mk failed: $(tail -n 1 "$_at.mkfs")"
    gk_area_fat "$GP_LOOP" || die "bootarea make: $_mk did not make a FAT16 or FAT32 file system a reader takes (install dosfstools)"
    sync
    gp_loop_mount "$GK_RUN/boot-partition" rw || die "bootarea make: $GP_WHY"
    GK_BP=$GK_RUN/boot-partition GK_BPMNTD=1
    _sd=$GK_BP/glassine/sets/$_id
    mkdir -p "$_sd" || die "bootarea make: cannot create the set's directory"
    _free=$(gk_ue_free)
    [ "$_free" -ge "$_need" ] || die "bootarea make: the area has $_free KiB free, the set needs $_need KiB"
    [ "$_free" -ge $((2 * _need)) ] ||
        log "bootarea make: the area has room for one set of this size, not two: a kernel install would not fit"
    gp_put "$_kf" "$_sd/vmlinuz" && gp_put "$_at.initrd" "$_sd/initrd" && gp_put "$_df" "$_sd/dtb" && gp_put "$_at.set.rec" "$_sd/set.rec" &&
        gp_set_check "$GK_BP" "$_id" "$(gk_sha "$_at.set.rec")" || die "bootarea make: $GP_WHY: no loader record written"
    for _s in a b; do
        dd if="$_at.slot" of="$GK_BP/glassine/loader.$_s" bs=$GP_SLOT_BYTES count=1 conv=fsync 2>/dev/null ||
            die "bootarea make: slot $_s: the write failed"
        gp_hook GLASSINE_BI_AFTER_SLOT "$GK_BP/glassine/loader.$_s"
        sync
    done
    gk_area_holds "$GK_BP" || die "bootarea make: $GP_WHY"
    gp_close_area || die "bootarea make: $GP_WHY"
    gk_area_open ro || die "bootarea make: the area can't be mounted again: $GP_WHY"
    gk_area_holds "$GK_BP" || die "bootarea make: after a remount: $GP_WHY"
    gp_close_area || die "bootarea make: $GP_WHY"
    log "bootarea make: $_spec (PARTUUID=$AR_ID): a FAT$_bits area with set $_id (release $_rel, dtb $_dtb) as the default"
    echo "glassine-bootimg: the area of $_spec holds set $_id of kernel $_rel."
}

# gp_close_area: gk_area_open's (and make's) mount, unmounted
gp_close_area() {
    GP_DIR=$GK_BP GP_MNTD=1
    gp_close || return 1
    GK_BP='' GK_BPMNTD=''
}

gk_area_base() {
    [ $# -ge 2 ] || gk_area_usage
    _spec=$1 _bi=$2 _def=0; shift 2
    case ${1:-} in --default-slot) _def=1; shift ;; esac
    [ $# = 0 ] || gk_area_usage
    gk_open rw
    gk_area_target "$_spec" $_def
    [ -r "$_bi" ] && [ -f "$_bi" ] || die "bootarea base: cannot read $_bi"
    _bs=$(stat -c %s "$_bi") _bh=$(gk_hdr_size "$_bi")
    [ -n "$_bh" ] && [ "$_bs" -ge 4096 ] && [ "$_bh" -le "$_bs" ] ||
        die "bootarea base: $_bi is not a whole Android boot image (header version 0)"
    [ $(((_bs + 4095) / 4096 * 4096)) -le "$BOOT_OFFSET" ] ||
        die "bootarea base: $_bi ($_bs bytes) does not fit below BOOT_OFFSET=$BOOT_OFFSET"
    gk_put "$_bi" "$AR_DEV" || die "bootarea base: writing $_spec failed: its start may hold no bootable image now"
    log "bootarea base: $_spec (PARTUUID=$AR_ID): $_bi written and read back ($_bs bytes)"
    echo "glassine-bootimg: the base image is written to $_spec."
}

gk_area() {
    case ${1:-} in
    make) shift; gk_area_make "$@" ;;
    base) shift; gk_area_base "$@" ;;
    *) gk_area_usage ;;
    esac
}
