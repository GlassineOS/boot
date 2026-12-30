# SPDX-License-Identifier: GPL-2.0-or-later
# shellcheck disable=SC2034,SC2154  # variables shared with glassine-kernel.sh and glassine-bootpart.sh
# glassine-bootarea.sh: `glassine-bootimg bootarea make|base` and `recovery install`, for a board whose boot
# partition holds a base image at its start and a FAT area from BOOT_OFFSET on
# (docs/boot-partition.md, "A FAT area behind a base layer", "Making the area"). Sourced
# by gk_main of glassine-kernel.sh, which it uses (with glassine-bootpart.sh): the set
# is assembled as `install` assembles one, the image written as a default slot is.
#
# make   a new FAT16/FAT32 file system (label GLASSINE) in the area, the set of REL and
#        both slots of the loader record (with --splash the loader's default start
#        picture, \glassine\splash\default.gspl), everything read back, then read again after a
#        remount. The slots are written last, so a cut leaves no record that names
#        something unwritten. state/kernel is not changed: the first start of the set
#        records it (gk_ue_convert).
# base   an Android boot image at the partition's start, below BOOT_OFFSET, its first
#        4096 bytes written last, read back; the area is not touched.
# recovery install
#        the recovery image of a directory (docs/boot-partition.md, "The recovery
#        image") into the running start's area, the old one removed once the new one
#        is named. Room, when there is none beside the old one: the previous kernel
#        set is taken out, never the default one, and written back afterwards when it
#        fits.
#
# Refused before the first byte: a target that is no partition, not on the system
# partition's disk, the system, data or device partition, one that starts before
# WRITE_MIN_SECTOR or is mounted; the default slot (BOOT_PART, DEFAULT_DEV, or the one
# this start came from) without --default-slot.

gk_area_usage() {
    echo "usage: glassine-bootimg bootarea make DEV|PARTUUID=ID --set REL --dtb DEVICE@ID [--initramfs COMMIT12@ID] [--recovery DIR] [--splash FILE] [--key K=V]... [--force] [--default-slot]" >&2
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

# --- the recovery image --------------------------------------------------------------
# gk_rec_input WHAT DIR: the recovery image of the directory DIR, checked: vmlinuz,
# initrd, dtb and recovery.manifest (docs/boot-partition.md, "The recovery image",
# "The input"). Sets RC_DIR, RC_REL, RC_BASE, RC_KS RC_KZ RC_IS RC_IZ RC_DS RC_DZ and
# RC_NEED (KiB). Dies on an image that is not valid, before anything is written.
gk_rec_input() {
    RC_DIR=$2
    _im=$RC_DIR/recovery.manifest
    [ -r "$_im" ] && [ -f "$_im" ] || die "$1: $RC_DIR has no recovery.manifest"
    [ "$(sed -n 1p "$_im")" = format=1 ] || die "$1: $_im: the first line is not format=1"
    for _ik in release device cmdline kernel_sha256 initrd_sha256 dtb_sha256; do
        [ "$(grep -c "^$_ik=" "$_im")" = 1 ] || die "$1: $_im: $_ik= is not there exactly once"
    done
    RC_REL=$(gs_kv "$_im" release) RC_BASE=$(gs_kv "$_im" cmdline)
    case $RC_REL in ''|.*|*[!A-Za-z0-9._+-]*) die "$1: $_im: '$RC_REL' is not a kernel release" ;; esac
    [ "$(gs_kv "$_im" device)" = "$DEVICE" ] || die "$1: the image is for the device '$(gs_kv "$_im" device)', this one is '$DEVICE'"
    case " $RC_BASE " in *" glassine.boot="*) die "$1: $_im: the command line holds glassine.boot=, which the tool adds" ;; esac
    _e=$(gp_base_ok "$RC_BASE" 2>&1) || die "$1: $_im: $_e"
    for _if in vmlinuz initrd dtb; do
        [ -f "$RC_DIR/$_if" ] && [ -r "$RC_DIR/$_if" ] && [ -s "$RC_DIR/$_if" ] || die "$1: $RC_DIR/$_if is missing or empty"
    done
    RC_KS=$(gk_sha "$RC_DIR/vmlinuz") RC_IS=$(gk_sha "$RC_DIR/initrd") RC_DS=$(gk_sha "$RC_DIR/dtb")
    [ "$RC_KS" = "$(gs_kv "$_im" kernel_sha256)" ] || die "$1: vmlinuz doesn't match the manifest's kernel_sha256"
    [ "$RC_IS" = "$(gs_kv "$_im" initrd_sha256)" ] || die "$1: initrd doesn't match the manifest's initrd_sha256"
    [ "$RC_DS" = "$(gs_kv "$_im" dtb_sha256)" ] || die "$1: dtb doesn't match the manifest's dtb_sha256"
    gk_ue_stub "$RC_DIR/vmlinuz" || die "$1: vmlinuz is not an EFI stub (it doesn't start MZ): the loader can't start it"
    RC_KZ=$(stat -L -c %s "$RC_DIR/vmlinuz") RC_IZ=$(stat -L -c %s "$RC_DIR/initrd") RC_DZ=$(stat -L -c %s "$RC_DIR/dtb")
    [ "$RC_DZ" -le 1048576 ] || die "$1: dtb is larger than 1048576 bytes, the most the loader takes"
    [ "$(od -An -tx1 -N 4 "$RC_DIR/dtb" | tr -d ' \n')" = d00dfeed ] || die "$1: dtb is not a flattened device tree"
    RC_NEED=$(((RC_KZ + RC_IZ + RC_DZ) / 1024 + 64))
}

# gk_rec_make WHAT BASE SYS UD OUT: the image's set.rec for the base command line BASE
# and this installation's partitions, in OUT; sets RC_ID and RC_REC (its sha256)
gk_rec_make() {
    RC_ID=$(gp_set_id "$RC_KS" "$RC_IS" "$2" "$RC_DS")
    _ic="${2:+$2 }glassine.system=PARTUUID=$3 glassine.userdata=PARTUUID=$4 glassine.img=$RC_ID"
    [ ${#_ic} -le "$GP_CMDLINE_MAX" ] || die "$1: the recovery's command line would be ${#_ic} bytes, more than $GP_CMDLINE_MAX"
    gp_set_rec "$5" "$RC_ID" "$RC_REL" "$RC_KS" "$RC_KZ" "$RC_IS" "$RC_IZ" "$_ic" '' "$RC_DS" "$RC_DZ" || die "$1: cannot make set.rec"
    RC_REC=$(gk_sha "$5")
}

# gk_rec_write SETREC: the image's directory written on the area mounted at GK_BP
# (each file .new, synced, read back, renamed; set.rec last) and checked as the loader
# checks it. 1 = not (GP_WHY); no directory is left of it.
gk_rec_write() {
    _wd=${GK_BP:?}/glassine/recovery/${RC_ID:?}
    rm -rf "${_wd:?}"
    if mkdir -p "$_wd" && gp_put "$RC_DIR/vmlinuz" "$_wd/vmlinuz" && gp_put "$RC_DIR/initrd" "$_wd/initrd" &&
        gp_put "$RC_DIR/dtb" "$_wd/dtb" && gp_put "$1" "$_wd/set.rec" && gp_set_check "$GK_BP" "$RC_ID" "$RC_REC" recovery; then
        sync
        return 0
    fi
    rm -rf "${_wd:?}"; sync
    return 1
}

gk_recovery_usage() {
    echo "usage: glassine-bootimg recovery install DIR" >&2
    exit 2
}

gk_recovery() {
    [ $# = 2 ] && [ "$1" = install ] || gk_recovery_usage
    gk_rec_install "$2"
}

# gk_rec_back: the previous kernel set, taken out of the record for room (by this run,
# or by one a power cut ended), written back from the system partition and named
# again. Only beside what is there: nothing is removed for it. state/kernel agrees
# afterwards: where the set can't come back at all, previous and previous_img are
# cleared. 1 = not written (a write failed): state/kernel keeps it, the same command
# writes it later.
gk_rec_back() {
    gp_in_use "$GK_BP" || return 1
    _bp=$(k previous_img) _bd=$(gp_get "$GP_REC" default)
    [ -n "$_bp" ] && [ -z "$(gp_get "$GP_REC" previous)" ] || return 0
    [ "$_bp" != "$_bd" ] && [ "$(k current_img)" = "$_bd" ] && [ "$(run_id)" = "$_bd" ] || return 0
    gk_ue_is_set "$_bp" || return 0
    _br=$(man "$_bp" release) _why=''
    _bk=$(gk_ue_kfile "$_br")
    if ! gk_img_ok "$_bp"; then _why="its image on the system partition is gone or damaged"
    elif [ ! -r "$_bk" ] || [ "$(gk_sha "$_bk")" != "$(man "$_bp" kernel_sha256)" ]; then _why="its kernel on the system partition is gone"
    elif [ -n "$(man "$_bp" dtb_sha256)" ] && [ "$(gk_sha "$BI/$_bp.dtb" 2>/dev/null)" != "$(man "$_bp" dtb_sha256)" ]; then _why="its device tree on the system partition is gone or damaged"
    elif ! gp_set_check "$GK_BP" "$_bp" "$(man "$_bp" set_rec)"; then
        _bz=$(man "$_bp" dtb_size)
        [ "$(gk_ue_free)" -ge $((($(man "$_bp" kernel_size) + $(man "$_bp" size) + ${_bz:-0}) / 1024 + 80)) ] || gk_ue_reclaim || :
        [ "$(gk_ue_free)" -ge $((($(man "$_bp" kernel_size) + $(man "$_bp" size) + ${_bz:-0}) / 1024 + 80)) ] ||
            _why="there is no room for it beside the recovery image"
    fi
    if [ -n "$_why" ]; then
        kset previous= previous_img=
        gk_prune
        log "recovery install: the previous kernel set $_bp can't be written back: $_why"
        echo "glassine-bootimg: there is no previous kernel now ($_br, set $_bp: $_why)."
        return 0
    fi
    if gk_ue_put_set "$_bp" && gp_write "$GK_BP" "previous=$_bp" "previous_rec=$(man "$_bp" set_rec)"; then
        log "recovery install: the previous kernel set $_bp written back"
        echo "glassine-bootimg: the previous kernel set $_bp ($_br) is back."
        return 0
    fi
    log "recovery install: the previous kernel set $_bp could not be written back ($GP_WHY)"
    echo "glassine-bootimg: the previous kernel set $_bp could not be written back ($GP_WHY): run this command again."
    return 1
}

# gk_rec_fail MESSAGE: refused or failed after the previous set may have gone: it is
# written back first
gk_rec_fail() {
    # a new image no slot names goes first, so it takes no room from the set
    if gp_in_use "$GK_BP" && [ "$(gp_get "$GP_REC" recovery)" != "$RC_ID" ] &&
        { [ ! -r "$GP_OREC" ] || [ "$(gp_get "$GP_OREC" recovery)" != "$RC_ID" ]; }; then
        rm -rf "${GK_BP:?}/glassine/recovery/${RC_ID:?}"; sync
    fi
    gk_rec_back || :
    die "recovery install: $1"
}

# gk_rec_room: RC_NEED KiB free beside the image that is there. What no slot names
# goes first (gk_rec_install); then the previous kernel set, only when that makes
# enough room, this start runs the default set and that one checks. Dies otherwise,
# nothing taken out.
gk_rec_room() {
    _mf=$(gk_ue_free)
    [ "$_mf" -lt "$RC_NEED" ] || return 0
    if gk_ue_reclaim; then
        _mf=$(gk_ue_free)
        [ "$_mf" -lt "$RC_NEED" ] || return 0
    fi
    # a removal cut between its two writes: the older slot still names a set that the
    # record in use doesn't. Finished first
    for _mk in default previous trial; do
        [ -r "$GP_OREC" ] || break
        _mo=$(gp_get "$GP_OREC" $_mk)
        [ -n "$_mo" ] && [ -d "$GK_BP/glassine/sets/$_mo" ] || continue
        case " $(gp_get "$GP_REC" default) $(gp_get "$GP_REC" previous) $(gp_get "$GP_REC" trial) " in *" $_mo "*) continue ;; esac
        GK_UE_KEEP_REC=$RC_ID gk_ue_settle || gk_rec_fail "the loader record could not be written ($GP_WHY)"
        gp_in_use "$GK_BP" || gk_rec_fail "$GP_WHY"
        _mf=$(gk_ue_free)
        [ "$_mf" -lt "$RC_NEED" ] || return 0
        break
    done
    _md=$(gp_get "$GP_REC" default) _mp=$(gp_get "$GP_REC" previous) _mg=$_mf
    [ -z "$_mp" ] || [ "$_mp" = "$_md" ] || [ ! -d "$GK_BP/glassine/sets/$_mp" ] ||
        _mg=$((_mf + $(du -sk "$GK_BP/glassine/sets/$_mp" | cut -f1)))
    [ "$_mg" -ge "$RC_NEED" ] && [ "$_mg" != "$_mf" ] ||
        die "recovery install: no room: the area has $_mf KiB free, the image needs $RC_NEED KiB beside the one that is there, and taking the previous kernel set out would not make that: nothing changed"
    [ -n "$_md" ] && [ "$(run_id)" = "$_md" ] ||
        die "recovery install: no room without the previous kernel set, and this start doesn't run the default one ($_md): nothing changed"
    gp_set_check "$GK_BP" "$_md" "$(gp_get "$GP_REC" default_rec)" ||
        die "recovery install: no room without the previous kernel set, and the default one doesn't check ($GP_WHY): nothing changed"
    log "recovery install: no room: the previous kernel set $_mp is taken out"
    echo "glassine-bootimg: the previous kernel set $_mp is taken out to make room for the recovery."
    GK_UE_KEEP_REC=$RC_ID gk_ue_settle previous= previous_rec= || gk_rec_fail "the loader record could not be written ($GP_WHY)"
    [ "$(gk_ue_free)" -ge "$RC_NEED" ] || gk_rec_fail "no room for the image, even without the previous kernel set"
}

gk_rec_install() {
    [ "$HANDOFF" = uefi ] && [ -n "${BOOT_OFFSET:-}" ] ||
        die "recovery install: $BOARD is not of a board with a FAT area (HANDOFF=uefi and BOOT_OFFSET)"
    gk_open rw
    ! gp_second "$CMDLINE" "$BOOT_PART" ||
        die "recovery install: this start came from the second boot partition (glassine.boot=): the recovery is updated on a start from the first"
    [ -z "$(k writing)$(k candidate_img)$(k deferred)" ] ||
        die "recovery install: a kernel candidate, a deferred install or an unfinished write is pending (glassine-bootimg status): nothing written"
    _su=$(gk_cmdpart glassine.system) && _uu=$(gk_cmdpart glassine.userdata) ||
        die "recovery install: this boot's command line doesn't name the system partition and userdata by their identities"
    _at=$TMP/glassine-bootimg.area.$$
    gk_rec_input "recovery install" "$1"
    gk_rec_make "recovery install" "$RC_BASE" "$_su" "$_uu" "$_at.set.rec"
    gk_ue_mount || die "recovery install: the boot partition can't be mounted; nothing written"
    gk_ue_in_use "recovery install"
    [ -z "$(gp_get "$GP_REC" trial)" ] && [ "$(gp_get "$GP_REC" request)" != trial ] ||
        die "recovery install: the loader record names a kernel trial: nothing written (glassine-bootimg cancel)"
    case " $(gp_names | tr '\n' ' ') $(k current_img) $(k previous_img) $(k failed_img) " in
    *" $RC_ID "*) die "recovery install: the image's id $RC_ID is a kernel set's: nothing written" ;;
    esac
    GK_UE_KEEP=''

    # the rest of a cut write first
    { gp_sweep "$GK_BP"; gp_sweep_recovery "$GK_BP" "$RC_ID"; } | while read -r _sw; do log "removed from the boot partition: $_sw"; done

    _did=''
    if [ "$(gp_get "$GP_REC" recovery)" != "$RC_ID" ] ||
        ! gp_set_check "$GK_BP" "$RC_ID" "$(gp_get "$GP_REC" recovery_rec)" recovery; then
        # whole already (a cut before the record): kept
        if ! gp_set_check "$GK_BP" "$RC_ID" "$RC_REC" recovery; then
            rm -rf "${GK_BP:?}/glassine/recovery/${RC_ID:?}"; sync
            gk_rec_room
            gk_rec_write "$_at.set.rec" || gk_rec_fail "$GP_WHY: the image is not written, the one that was there stays"
        fi
        gp_write "$GK_BP" "recovery=$RC_ID" "recovery_rec=$RC_REC" ||
            gk_rec_fail "the loader record could not be written ($GP_WHY)"
        _did=1
    fi
    # both slots name it before the old one goes ("Before files are removed")
    gp_in_use "$GK_BP" || die "recovery install: $GP_WHY"
    if [ "$GP_BOTH" != 1 ] || [ "$(gp_get "$GP_OREC" recovery)" != "$RC_ID" ]; then
        gp_write "$GK_BP" || die "recovery install: the loader record could not be written a second time ($GP_WHY): the old image stays until the next run"
        gp_in_use "$GK_BP" && [ "$GP_BOTH" = 1 ] || die "recovery install: only one slot of the loader record is valid: the old image stays"
        _did=1
    fi
    { gp_sweep_recovery "$GK_BP"; } | while read -r _sw; do log "removed from the boot partition: $_sw"; done
    _back=0; gk_rec_back || _back=1
    gk_ue_umount
    if [ -n "$_did" ]; then
        log "recovery install: the recovery image $RC_ID (kernel $RC_REL)"
        echo "glassine-bootimg: the recovery image $RC_ID (kernel $RC_REL) is installed."
    else
        echo "glassine-bootimg: the recovery image $RC_ID is installed already."
    fi
    return $_back
}

# gk_area_record KEYS OUT: the first loader record (seq=1), a slot's 16384 bytes
gk_area_record() {
    {
        printf 'format=1\nseq=1\ndefault=%s\ndefault_rec=%s\nprevious=\nprevious_rec=\ntrial=\ntrial_rec=\nrequest=\nunmarked=0\nstarted=\nstarted_why=\ndeploys=0\n' \
            "$_id" "$(gk_sha "$_at.set.rec")"
        [ -z "$_recdir" ] || printf 'recovery=%s\nrecovery_rec=%s\n' "$RC_ID" "$RC_REC"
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
    [ -z "$_recdir" ] || gp_set_check "$1" "$RC_ID" "$RC_REC" recovery || return 1
    [ -z "$_splash" ] || [ "$(gp_read "$1/glassine/splash/default.gspl" "$(stat -c %s "$_at.splash")" | sha256sum | cut -d' ' -f1)" = "$(gk_sha "$_at.splash")" ] ||
        { GP_WHY="the start picture doesn't read back"; return 1; }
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
    _rel='' _dtb='' _ird='' _recdir='' _splash='' _force=0 _def=0
    _at=$TMP/glassine-bootimg.area.$$
    : > "$_at.keys" || die "cannot write in $TMP"
    while [ $# -gt 0 ]; do
        case $1 in
        --set|--dtb|--initramfs|--recovery|--splash|--key) [ $# -ge 2 ] || gk_area_usage ;;
        esac
        case $1 in
        --set) _rel=$2; shift ;;
        --dtb) _dtb=$2; shift ;;
        --initramfs) _ird=$2; shift ;;
        --recovery) _recdir=$2; shift ;;
        --splash) _splash=$2; shift ;;
        --key)
            case $2 in *=*) ;; *) die "bootarea make: --key takes KEY=VALUE" ;; esac
            case ${2%%=*} in
            ''|*[!a-z0-9_]*) die "bootarea make: bad key in '$2'" ;;
            format|seq|check|default|default_rec|previous|previous_rec|trial|trial_rec|recovery|recovery_rec|request|unmarked|started|started_why|deploys)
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
    [ -z "$_recdir" ] || gk_rec_input "bootarea make" "$_recdir"

    _sneed=0
    if [ -n "$_splash" ]; then
        [ -f "$_splash" ] && [ -r "$_splash" ] || die "bootarea make: cannot read $_splash"
        cp "$_splash" "$_at.splash" || die "bootarea make: cannot write in $TMP"
        gr_splash_ok "$_at.splash" splash-default || die "bootarea make: $_splash: $GR_WHY: nothing written"
        _sneed=$(($(stat -c %s "$_at.splash") / 1024 + 8))
    fi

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
    _rneed=0
    if [ -n "$_recdir" ]; then
        _rbase=$RC_BASE
        [ "$AR_ID" = "$(gk_area_low "${BOOT_PART#PARTUUID=}")" ] || _rbase="${_rbase:+$_rbase }glassine.boot=PARTUUID=$AR_ID"
        gk_rec_make "bootarea make" "$_rbase" "$AR_SYS" "$AR_UD" "$_at.rec.set"
        [ "$RC_ID" != "$_id" ] || die "bootarea make: the recovery image and the kernel set have the same id $_id"
        _rneed=$RC_NEED
    fi
    gk_area_record "$_at.keys" "$_at.slot" || die "bootarea make: the loader record doesn't fit a slot"
    _need=$(((_kz + _iz + _dz) / 1024 + 128))
    _area=$((($(gk_devsize "$AR_DEV") - BOOT_OFFSET) / 1024))
    [ "$_area" -ge "$((_need + _rneed + _sneed + 256))" ] || die "bootarea make: the area is $_area KiB, the set needs $_need KiB$([ -z "$_recdir" ] || echo ", the recovery $_rneed KiB") and the file system more: nothing written"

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
    [ "$_free" -ge $((_need + _rneed + _sneed)) ] || die "bootarea make: the area has $_free KiB free, the set$([ -z "$_recdir" ] || echo " and the recovery") need $((_need + _rneed + _sneed)) KiB"
    [ "$_free" -ge $((2 * _need + _rneed + _sneed)) ] ||
        log "bootarea make: the area has room for one set of this size, not two: a kernel install would not fit"
    gp_put "$_kf" "$_sd/vmlinuz" && gp_put "$_at.initrd" "$_sd/initrd" && gp_put "$_df" "$_sd/dtb" && gp_put "$_at.set.rec" "$_sd/set.rec" &&
        gp_set_check "$GK_BP" "$_id" "$(gk_sha "$_at.set.rec")" || die "bootarea make: $GP_WHY: no loader record written"
    [ -z "$_recdir" ] || gk_rec_write "$_at.rec.set" || die "bootarea make: $GP_WHY: no loader record written"
    if [ -n "$_splash" ]; then
        mkdir -p "$GK_BP/glassine/splash" && gp_put "$_at.splash" "$GK_BP/glassine/splash/default.gspl" ||
            die "bootarea make: the start picture: $GP_WHY: no loader record written"
    fi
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
    log "bootarea make: $_spec (PARTUUID=$AR_ID): a FAT$_bits area with set $_id (release $_rel, dtb $_dtb) as the default${_recdir:+, recovery $RC_ID}${_splash:+, a start picture}"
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
