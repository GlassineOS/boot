# Kernel artifacts: what a build hands to a device

Status: **agreed design; partly implemented.** Built and host-tested
([specs/004](../specs/004-kernel-records/spec.md), phases 1 and 2): the kernel
records, `glassine-bootimg` `install`, `status`, `cancel`,
`retry`, `accept`, `rollback`, the default-slot write, the interlocks with
`glassine-deploy` and `glassine-hibernate`, the trial in the initramfs, and `promote`
(finishing a cut write, `requested`, the verdict, a deferred install), the `uefi`
hand-off ([boot-partition.md](boot-partition.md), `test/bootpart`), the `blocklist`
hand-off ([blocklist.md](blocklist.md), `lib/glassine-blocklist`), `glassine-deploy
receive --boot`, the `boot/` part of `bases remove` and the removal of unused module sets
(`test/deploy`, `test/root`), and the device data seed on `DEVICE_PART` with the firmware
bind ([boot.md](boot.md)). Run on a device: the `blocklist` hand-off on the Note Air
(2026-12-10: a candidate tried and accepted; the broken-kernel cases are hub#57). Also
built: the feature table (`conf/kernel-features`, `lib/glassine-kernel-features`, hub#108),
the coverage check in `install` and exit 8 for an uncovered deployment in `select`,
`rollback`, `stage` and `reset` (`test/features`, `test/bootimg`, `test/deploy`). Not
built: everything under "Not covered here". It builds on
`glassine-deploy`'s `receive --modules`, `stage` and `bases remove`. A device takes kernel
updates only through its hand-off (below). Once implemented, `images` builds to
this page and the tools here consume it. Changes go through this repository
first ([constitution](../.specify/memory/constitution.md), principle IV).

A device boots four things with separate lifecycles: a **kernel**, a **device tree**, an
**initramfs** and a **base**. This page says how each is named, what travels with it,
where the device keeps it, which records tie them together, and which combinations may
boot. It doesn't say how they are built.

This page covers the **deployments** layout. A **plain** root has no system partition:
there `glassine-bootimg` keeps its state in `/var/lib/glassine-bootimg` and packs from
board.conf's `KERNEL`, `DTB`, `INITRAMFS`, as today.

## The four artifacts

| Artifact | Built from | Identity | On the device (system partition) |
|---|---|---|---|
| kernel | kernel source + config, per SoC (per device only if a device needs its own config) | its **release** (below) | `modules/<release>/`: image, modules, firmware |
| device tree | the kernel source's board files, per device | `<device>@<sha256-16>` of the `.dtb` | `boot/dtb/<device>@<sha256-16>.dtb` |
| initramfs | this repository (`build-initramfs.sh`) and the tools it installs | `<commit12>@<sha256-16>`: this repository's commit and the file's content | `boot/initramfs/<commit12>@<sha256-16>.cpio.gz` |
| base | `images` stages | `<base-id>` | `bases/<base-id>/` ([deployments.md](deployments.md)) |

Each has its own place, so a new initramfs, a device tree for a new device or a fixed
device tree reaches a device without a new kernel (within the rules under "Which
combinations boot"), and a new kernel without a new initramfs.

The kernel is **device-level** ([decision 0010](https://github.com/GlassineOS/docs/blob/main/docs/decisions/0010-root-and-deployments.md)):
the device selects one kernel, and every deployment boots under it. So a base never
contains a kernel, modules, or firmware tied to a kernel release, and is never built for
one. Kernel and deployment each have their own records, tries and rollback, kept apart
(below): one trial at a time, and a kernel trial never touches a deployment's tries.

## Kernel release

The release (`uname -r`) ties a kernel image to its modules, so **two different builds
never share one**. The build sets it from the effective inputs, so a stateless build gets
it right whatever the clone has (tags or not):

```
<KERNELVERSION>-<flavor>.<cfg6>-g<commit12>
```

- The build sets `LOCALVERSION=-<flavor>.<cfg6>-g<commit12>` itself, with
  `CONFIG_LOCALVERSION_AUTO` off and `CONFIG_LOCALVERSION` empty. `scripts/setlocalversion`
  then appends nothing.
- `<flavor>` names the SoC (`sdm660`), never a device or a person. One kernel serves every
  device on a SoC. Its configuration has three parts: the SoC's own (SoC and PMIC support),
  GlassineOS's (policy, the same on every SoC), and each device's board drivers, **as modules
  only** (built in only where a driver is needed before modules can load, with the reason
  beside it). A device's drivers don't make a flavor of their own: the other devices on the
  SoC carry its modules and never load them, and adding a device's drivers changes the
  configuration, so the release, for all of them. A device whose configuration needs more
  than its own drivers (a different SoC option) gets its own flavor, named after what differs,
  never after the device.
  The recovery's kernel (`specs/008-recovery`, FR-014) is the one flavor named after a
  role: `<soc>recovery`, from the same source, with everything built in, no modules and
  no firmware. It lives only in the recovery image, never on the system partition, so
  the rules below for `modules/<release>/` and the board drivers as modules don't apply
  to it.
- `<cfg6>`: the first 6 hex digits of the sha256 of these bytes, in this order: the final
  `.config` as the build left it, then three lines, each ended by a newline:
  - `builder=<image>@sha256:<64 hex>`: the builder image as the build pins it, by the
    digest of the platform manifest it runs (not of a multi-platform index);
  - `firmware=<value>`: `kernel.manifest`'s `firmware` value;
  - `layout=<N>`: the build's tree layout version, a number the build bumps with any
    change in how it makes `modules/<release>/` from the compile (strip flags, depmod,
    which files it keeps).

  So everything in `modules/<release>/` follows from the release: a firmware bump or a
  packaging change makes a new release, never a different tree under an old one.
- `<commit12>`: the kernel source commit. A build from changed sources is refused: a
  local tree is checked with `git status`, a fetched source by checking that `HEAD` is the
  pinned commit and the worktree has no changes.
- The packer checks the string inside the kernel image (`--expect-release`, already in
  `lib/glassine-bootimg-pack`).
- Nothing sorts releases: `state/kernel` names them explicitly.

A modules subvolume, once received, is never replaced: `glassine-deploy receive --modules`
refuses a name that exists.

### A distribution's kernel

A kernel may also be a distribution's package, installed unchanged (a PC's: Alpine's
`linux-lts`). It has the same tree, record, lifecycle and checks as a kernel built here,
except:

- **Its release is the package's own** `uname -r` (`6.18.63-0-lts`), not the form above.
  The distribution's release string carries its package revision, so two builds of the
  package don't share one. There is no `<cfg6>`: nothing is configured or compiled, and
  the tree is the package's files as it installed them (modules, depmod's files), with
  only the image renamed and `build`/`source` links removed.
- **Its firmware and microcode move only with it.** The release doesn't name the
  firmware, so the build keeps the rule itself: the firmware and microcode packages are
  locked with the kernel package, and their versions change only in the same step that
  changes the kernel package's version. A build whose tree would differ from one
  already published under the same release fails. So everything in
  `modules/<release>/` still follows from the release, and a device never sees two
  trees under one name (`receive --modules` refuses a name that exists).
- **`source=<distribution>:<package>=<version>`** (`source=alpine:linux-lts=6.18.63-r0`)
  in `kernel.manifest`, in place of `URL@COMMIT`. `builder`, `layout` and
  `config_sha256` are empty.
- **Its image is named by `image`** in the record: `vmlinuz` for an x86 EFI stub, which
  UEFI firmware starts as an application. A hand-off kind takes only the image it can
  start: the kinds with a packed boot image take `Image.gz` and refuse another (but
  `bootpart-test` also takes a 32-bit ARM `zImage`,
  [016](../specs/016-numbered-boot-slots/spec.md)), the
  `uefi` kind takes an EFI stub ([004](../specs/004-kernel-records/spec.md), FR-018).
- **Its firmware is the distribution's firmware packages**, as the build installed them
  at their locked versions: `firmware/` holds their files, with the license files of
  their source beside them, and `firmware=` lists every one. A package's symbolic links
  become hard links to their targets, because a kernel's tree holds only files and
  directories; each name is a file of its own in the lists.
- **Its CPU microcode is in `microcode/`**: the early microcode archives of the
  distribution's packages (`intel-ucode.img`, `amd-ucode.img`), uncompressed, with their
  licenses. The kernel loads microcode only early, so a kernel set puts them first in
  its initramfs ([boot-partition.md](boot-partition.md#files)). Nothing binds
  `microcode/` in the booted system. Its files are in the modules list.
- **Its storage and file-system drivers are modules**, so its kernel sets carry its
  boot modules ([boot.md](boot.md#boot-modules)).

## On the system partition

```
system partition (btrfs, top level)
├── modules/<release>/            read-only subvolume, received
│   ├── kernel/ …, modules.*      modules_install output, stripped; depmod run at build (-b)
│   ├── firmware/                 redistributable firmware this kernel needs (below)
│   ├── microcode/                early CPU microcode archives, where the kernel ships
│   │                             them (a distribution's kernel)
│   ├── Image.gz                  gzip -n, so its checksum is stable (or the
│   │                             image the record's `image` names: `vmlinuz`)
│   └── kernel.manifest
└── boot/                         plain directory, written under state/.lock
    ├── dtb/<device>@<id>.dtb             + <device>@<id>.manifest
    └── initramfs/<commit12>@<id>.cpio.gz + <commit12>@<id>.manifest
```

`boot/` files are named by their content, so a file once written never changes; a new
device tree or initramfs is a new file, added by `glassine-deploy receive --boot FILE`.
Their manifests hold only facts about the bytes, so the same bytes give the same
file and manifest, whichever build made them, and receiving an existing name is a no-op.

`receive --boot FILE`:

- **FILE** is `<device>@<id>.dtb` or `<commit12>@<id>.cpio.gz`, as a build's
  `boot/dtb/` and `boot/initramfs/` hold them, with its manifest beside it
  (`<device>@<id>.manifest`, `<commit12>@<id>.manifest`). The name's ending says where it
  goes. `--sha256 HEX` checks the file first, as for a stream.
- **Identity.** It is refused, with nothing written, unless `<id>` is the first 16 hex
  digits of the file's sha256, the manifest's `sha256` is the file's, the manifest's
  `format` is `1`, and the manifest's `commit` starts with `<commit12>` (12 hex digits)
  or its `device` is `<device>`. A newer manifest format is exit 3.
- **Writing.** The file first, then its manifest, each as `<name>.new`: written with
  fsync, read back from the disk and compared with the sha256 it must have, renamed,
  synced. A read-back that differs removes the `.new` and fails (exit 1). A receive
  starts by removing the `.new` files in `boot/` (a cut receive's), under `state/.lock`.
  So a cut receive leaves nothing, or the file without its manifest; neither is a
  received file (`glassine-bootimg install` needs both), and receiving it again completes
  it.
- **An existing name:** the same bytes (file and manifest) is a no-op; a file or a
  manifest with other bytes is refused and kept (exit 1).
- Like `receive`, it takes `state/.lock` and refuses while userdata holds a hibernated
  session (exit 4, `--discard-hibernation`). It needs no btrfs-progs.

A file may be removed only when no kernel record names it (`state/kernel`'s
`deferred_dtb` and `deferred_initramfs` included) and it was received
before the last `glassine-bootimg install` (so a file received for an install that hasn't
happened yet stays). `bases remove` does this after it removed the base, and so does the
removal of unused bases ([deployments.md](deployments.md#unused-bases)):

- the names it keeps are `dtb` and `initramfs` of every image record in
  `state/bootimg/`, and `deferred_dtb` and `deferred_initramfs`; an initramfs is also kept
  when a record names only its commit12 (a record from before the id);
- "received before the last install" is the file's modification time (the receive's
  write; the rename keeps it) older than the newest `staged` of those records, both
  read in UTC as `YYYY-MM-DDTHH:MM:SSZ`. With no record nothing is removed;
- a record it can't read, or one without a `staged` time, removes nothing;
- it removes a file's manifest first, then the file, so a cut removal leaves a file
  without a manifest, which the next removal takes.

At boot the initramfs (after `gr_boot`, through the merged root, whose upper is on
userdata, or the tmpfs on a bare boot) makes the mount points, then binds:

- `modules/<release>` on `/lib/modules/<release>`
- `modules/<release>/firmware` on `/lib/firmware/updates`

The kernel's built-in search order puts `/lib/firmware/updates` ahead of `/lib/firmware`,
so nothing goes on the command line for it, and the base needs no knowledge of the release.
The base ships only the empty directories `/lib/modules/` and `/lib/firmware/updates/`
(no files under the latter: the bind hides them). `gr_modules` makes
`/lib/modules/<release>` through the merged root, so the base needs no directory for
the release. A missing subvolume is logged loudly; the boot continues without modules,
and a kernel trial fails its verdict. Packages can't
install modules into the read-only bind: out-of-tree modules are built with the kernel.

**Firmware tied to the kernel** (for example GPU microcode the driver depends on) comes from
`linux-firmware` at a pinned version with pinned checksums and goes in `firmware/`.

## Device data: files from the device itself

Some files can only come from the device: the panel's waveform, signed firmware read from
its own partitions (GPU zap shader, radio and DSP images). They are **never** in an
artifact; a build check enforces that by content, not only by name.

**The list.** A device package names its files in `/usr/share/glassine/device-data.list`
(in the root, so the initramfs reads it from the assembled root before it touches
`DEVICE_PART`). No list, or a list with no entries, means the device has no device data:
no step at boot, nothing in the log, `DEVICE_PART` untouched. The format (`format=1`):

```
format=1
# NAME                          SOURCE (PART:/PATH, read read-only)   [CHECK]
waveform.wbf                    sysa:/waveform/panel.wbf              wbf
firmware/vendor/gpu_zap.*       sysa:/image/gpu_zap.*
firmware/vendor/board.bin       vend:/BOARD.BIN
```

- `NAME`: the path in the seed. Relative, may hold directories and differ from the
  source's file name; no `.` or `..` parts, no hidden (dot) parts, not `manifest`.
- `NAME.*` with `PATH.*`: a split image, a `.mdt` and the parts `NAME.bNN` it needs,
  resolved the way the kernel's mdt loader (`drivers/soc/qcom/mdt_loader.c`) resolves it:
  from the `.mdt`'s ELF program headers (32- or 64-bit). The segment at index `NN` (two
  digits, as the loader requests it) needs `.bNN` when it is loadable as the loader counts
  it (`PT_LOAD`, not the hash segment, `p_memsz` > 0), has `p_filesz` > 0, and isn't wholly
  inside the `.mdt` file itself (`p_offset + p_filesz` > the `.mdt`'s size). A `.mdt` that
  isn't ELF, or a needed part that is missing, fails the entry as a whole, and nothing of
  it is added. Parts the headers don't need are not copied. Each resolved file is a line of
  the manifest on its own.
- A path on a vfat source is written in lower case: the source is mounted with
  `shortname=lower`, so an 8.3-only name such as `MODEM.MDT` reads as `modem.mdt`, and
  with the kernel's `utf8` I/O character set (Alpine's default) vfat is case-sensitive, so
  `/MODEM.MDT` would not be found.
- `CHECK`: `wbf` (a waveform: at least 256 bytes, the 32-bit length at offset 4 is the
  file's size); `none` when left out.
- A source on `DEVICE_PART` itself makes the list invalid; so does any malformed line, or
  a name twice. Nothing is seeded from an invalid list until it is fixed. A list of a
  newer format is refused (exit 3).
- The list never names `DEVICE_PART`; that is the board key's. A list on a board without
  `DEVICE_PART` is said once per boot (by the seed service) and otherwise ignored.

**The seed.** The files are copied once from the device's own storage into a seed,
checked, and from then on read only from the seed (refreshed only on request). Nothing
depends on the original partitions afterwards. The seed lives on a partition of its own,
the board's `DEVICE_PART` (ext4), so it survives a reformat of the system partition, a
format of userdata and every deployment reset, and the initramfs and the recovery can read
it without either:

```
DEVICE_PART (ext4; GlassineOS otherwise only reads it)
└── glassine/
    ├── manifest             format=1, then one line per file: NAME SOURCE SHA256
    ├── waveform.wbf
    └── firmware/            device firmware, by the names drivers request
```

A manifest line whose file is missing is not held, but its sha256 stays recorded: a source
that now gives other bytes is taken only on a refresh. The seed **verifies** when every
file it holds matches its line and it holds no file the manifest doesn't name (a cut-off
write's temp file, anything unverified); it is **complete** for a list when, in addition,
every entry is held (a split image: its `.mdt` and every part the seed's own `.mdt`
needs; no source is read). Files the seed holds that the list no longer names
stay.

On a device with an A/B layout whose B slot belongs to GlassineOS, `DEVICE_PART` can be
the B slot's vendor partition: a clone of the stock vendor partition, already a source of
device files. Its stock files stay untouched; only `glassine/` is added. Writing it breaks
that partition's Android verity, which matters only if Android ever booted from it.

**At boot (initramfs, `gd_boot` in `lib/glassine-device.sh`).** In the deployments layout,
after `gr_carry` has put the tmpfs on the new root's `/run`, and only when the root's list
names files and the board has `DEVICE_PART`:

1. `dumpe2fs -h` on `DEVICE_PART`: not ext4, or its journal needs recovery: nothing is
   mounted (the seed service replays it).
2. `debugfs -R 'stat /glassine/manifest'`, without mounting: no manifest, no seed yet.
3. `DEVICE_PART` mounted `ro,noload` (no journal replay, nothing written) on
   `$NEWROOT/run/glassine/device-part`, and the seed verified with `sha256sum` (about
   33 MB on the first device; under a second per boot is the target, accepted for never
   exposing an unverified file). If it verifies, complete or not, `glassine/` is bound
   read-only on `$NEWROOT/run/glassine/device` and the firmware path set (below).
4. Otherwise nothing is bound and nothing stays mounted.

Each step is logged as `device data: ...`; when `dumpe2fs` can't read the partition, the
line carries its own reason.

A soft start (`docs/boot.md`, "Soft start") runs the same step from the kept assembly,
which holds busybox and the boot libraries but no e2fsprogs. There steps 1 and 2 are
left out: `DEVICE_PART` is mounted `ro,noload` straight away, a missing
`glassine/manifest` means no seed yet, and the verification decides as in step 3. The
partition was unmounted cleanly by the session that just ended, and a view that misses
journalled writes doesn't verify, so nothing unverified is ever bound.

**The firmware path.** Firmware in the seed is under `firmware/`. When it is bound, the
kernel searches it before its own paths, on every boot: from `firmware_class.path` on the
board's command line, or, when the command line lacks it, from
`/sys/module/firmware_class/parameters/path`, which the initramfs writes when it binds the
seed and the seed service writes when it binds it, without a trailing newline (the kernel
keeps the value verbatim). So `firmware/` must never hold a name the kernel's `firmware/`
provides (the device's own older GPU microcode would win over the pinned one): the seed
fill refuses an entry whose name the running kernel release's `kernel.manifest` firmware
list provides, and `glassine-bootimg install` refuses a kernel release whose firmware list
names a file the bound seed holds; both name the clash. Drivers that request firmware
before `switch_root` find neither path: they stay modules, or defer.

**The seed service.** `boot` ships the tool (`glassine-device-seed`) and its OpenRC
service (`glassine-device-seed`, for sysinit, before the device manager's coldplug); the
image builder adds the service to sysinit, the device package ships only its list. Without
list entries the service does nothing and says nothing. When the initramfs bound a
complete seed and no entry clashes with the kernel's firmware, it only sets the firmware
path. Otherwise:

1. If `DEVICE_PART`'s journal needs recovery: one read-write mount and unmount replays it.
2. `DEVICE_PART` mounted `ro,noload`; each entry the seed holds is kept, each it lacks (or
   whose copy doesn't verify) is read from its source, read-only: an ext4 source with
   `debugfs -R dump` (no mount, no journal replay), vfat mounted `ro,shortname=lower`,
   btrfs
   `ro,rescue=nologreplay`. Each file is checked (`CHECK`). A source that can't be read,
   or that gives other bytes than the manifest records, leaves the entry out (the seed is
   incomplete, retried at every boot), and a copy that doesn't verify goes.
3. Only if something changed: `DEVICE_PART` mounted read-write, files written as temp
   files and renamed, the manifest written last, unmounted.
4. Mounted `ro,noload` again and, if the seed verifies, bound read-only on
   `/run/glassine/device`, the firmware path set.

`glassine-device-seed status` lists each entry as `ok` or `missing` (exit 0 = complete).
`glassine-device-seed refresh` asks for a refresh at the next boot (every file read again,
changed sources taken): `DEVICE_PART` can't be mounted read-write while any mount
namespace holds a read-only mount of it, and at boot the service runs before any of them.
`refresh --now` does it right away (a boot or the recovery); its request stands until it
finishes; a source that can't be read keeps the seed's copy and the request. Exit: 0
complete (or no device data), 1 incomplete or a refresh not finished (what verifies is bound), 2
usage or an invalid list, 3 a list format newer than the tool.

`glassine-hibernate` refuses (exit 3) while `DEVICE_PART` is mounted read-write.

The seed never holds a device's live state (a radio's file systems, calibration data that
changes at run time); the services that own them read those at run time.

**Failure and escape:** a write cut off before the manifest's rename leaves the old
manifest and a temp manifest (and maybe new files in place): the seed doesn't verify, so
nothing is bound, and the next boot's service removes the temp files and copies again what
doesn't match (a cut refresh is done again in full, its request still standing). Cut off
after the rename, the journal may need recovery: the service replays it and verifies.
Nothing unverified is ever bound. The daemons and the recovery read the original sources
meanwhile. The recovery can remove `glassine/`; the stock files on `DEVICE_PART` stay. A
seed write never touches the original sources.

- **Daemons** read their file paths from configuration (for the panel: `waveform=` in
  `/etc/glassine/epd.conf`), never a fixed path in the base.
- **The recovery** reads the seed first (mounted `ro,noload`) and falls back to the
  original sources. It never needs the system partition for this.
- **Not a backup:** the seed protects against resets and reformats, not against losing the
  device's storage. Before any stock partition the seed came from is retired or reused,
  the installer must have copied the device's own partitions to a backup off the device.

## Kernel records, trials and hand-off

As decision 0010 sets out: the kernels are kept on the device's storage with a try counter
and a fallback; records, selection, tries and acceptance are the same on every device; only
the **hand-off** to the bootloader differs. All of it on the system partition, written
through `gs_write` under `state/.lock`:

```
state/kernel                 the device's kernel state (keys below)
state/bootimg/<id>.img       a packed image, where the hand-off needs one (on `uefi`:
                             the kernel set's assembled initramfs)
state/bootimg/<id>.dtb       on `uefi` with a device tree: the set's `dtb`
state/bootimg/<id>.manifest  its record (below)
```

`state/kernel` keeps today's meaning of `current` and `previous` (releases) and adds keys
(no format bump):

| Key | Meaning |
|---|---|
| `current`, `previous` | releases (unchanged) |
| `current_img`, `previous_img` | their image ids |
| `candidate`, `candidate_img` | the kernel on trial, or empty |
| `tries` | boots the candidate has left (0–1) |
| `failed`, `failed_img` | the last candidate that failed, and `reason` in its image record |
| `deferred` | a release waiting for its install: it arrived during a trial, or while a deployment was a candidate or staged |
| `deferred_dtb`, `deferred_initramfs` | the device tree (`<device>@<id>`) and initramfs (`<commit12>@<id>`) that deferred install was checked with, and installs with |
| `requested` | the `candidate_img` that `reboot-test` asked for (the bootloader, or the loader's request); cleared at the next boot. A boot that isn't the candidate's while `tries=1` means the trial never started: the candidate is failed, with the hand-off's reason |
| `writing`, `writing_op` | the image a command is writing to the default slot, and which command (`accept`, `rollback` or `repair`); set before the write, cleared after the state write that completes it. A boot of that image is a finishing boot (below) |

Per image, in `state/bootimg/<id>.manifest`: `release`, `size`, `sha256`, `staged` (UTC),
`reason` (why it failed), plus the boot record fields below. These replace today's files
under `/var/lib/glassine-bootimg` (`pending`, `failed`, `current`, `deferred`, `prev`,
`prev.img`), which were per deployment.

Writers: `glassine-bootimg` (install, accept, rollback, retry, cancel) and the initramfs (one try).

In an image record, `reason` is `no-boot` (the trial never reached the initramfs),
`no-verdict` (it ended before promote's check), `default slot write` (accept's write
failed and the old image went back), or the health check's own. `seeded=1` marks the
record of the first `current_img`: after the migration nothing names the running image,
so the first accept or `rollback` records the default slot's image, if it is a boot
image with a `glassine.img=` whose kernel is release `current`. Its record names
`device`, `kernel` (= `current`) and the `boot/` files the image was packed from, found
by their bytes: `dtb`, the `boot/dtb/<DEVICE>@<id>.dtb` that is the tail of the
image's kernel area (the packer appends it), and `initramfs`, the
`boot/initramfs/<commit12>@<id>.cpio.gz` that starts its ramdisk; each only with its
manifest beside it, else empty. On a fresh installation the pool brings exactly those
files ([images](https://github.com/GlassineOS/images) `pool-image`), so the seed names
them and `bases remove` keeps them.

On `uefi` the image is the set's assembled `initrd`, and the record also has
`kernel_sha256`, `kernel_size` (of `modules/<release>/vmlinuz`) and `set_rec` (the
sha256 of the set's `set.rec`, which is made again from the record byte for byte);
`cmdline` is the set's whole command line. A set with a device tree
([boot-partition.md](boot-partition.md#a-fat-area-behind-a-base-layer)) also has `dtb`,
`dtb_sha256` and `dtb_size`. The record of the first `current_img` is the
installer's default set, recorded at the first install, accept or rollback when the
loader record's default set checks: its `initrd` copied, the rest from its `set.rec`,
`seeded=1`, and `current` its release when it was empty.

`glassine-bootimg` exits 0 done, 1 error, 2 usage, 3 the state format (or a record) is
newer than the tool, 6 busy (`state/.lock` held).

**One trial at a time.** "A kernel candidate is set" means from `install` until the
candidate is accepted, failed or cancelled, not only during the trial boot.
`glassine-bootimg cancel` drops it: clears `candidate`, `candidate_img` and `tries`,
leaves the default boot alone (on `bootpart-test` the default slot isn't touched), and
keeps the files for a later `install`.

- While a kernel candidate is set: `select`, `stage` and `reset` refuse (exit 8, the
  message names `glassine-bootimg cancel`), and the shutdown switch leaves a staged
  deployment staged (it switches at a later shutdown).
- **The escape routes always work:** `reset --now` and `rollback` (the recovery's) run
  `glassine-bootimg cancel` first and say so. A broken deployment never waits for a kernel
  trial.
- `cancel` is also allowed during the trial boot itself: promote then finds no candidate,
  the next boot is the old kernel again, and `glassine-hibernate` refuses until then
  because the selected kernel isn't the running one.
- While a deployment is a candidate or staged: `install` doesn't refuse, it puts the
  release in `deferred`, and `glassine-bootimg-promote` installs it automatically after
  that deployment is accepted or failed. `install` checks the device tree and the
  initramfs first, so a deferral is never one it would refuse. `reboot-test` and
  `retry` refuse then, so no kernel trial starts.

The same release may be `current` and `candidate` with different `_img` ids (a new device
tree or initramfs for the running kernel).

**A kernel trial:**

1. The initramfs reads `state/kernel` before `gr_resume`, with the system partition
   mounted `ro,rescue=nologreplay` (boot.md rule 1). A boot whose `glassine.img=` on the
   command line equals `writing` is a **finishing boot**: a default-slot write was
   started, and its state write didn't happen. Otherwise, the boot is the candidate
   kernel's trial when `glassine.img=` equals `candidate_img`. Neither resumes a
   hibernated session.
2. After the system partition is read-write and locked, a trial takes the try
   (`tries=0`). A finishing boot takes none: an accept's candidate is already at
   `tries=0`.
3. Both boot **current** (the deployment), without picking a candidate and without
   taking a deployment try (`gr_boot` gets a mode for this).
4. `glassine-deploy-accept` doesn't run on either. `glassine-bootimg-promote` (OpenRC,
   last):
   - On a trial, it checks the boot and accepts the kernel (`current` ← candidate, the
     old one to `previous`). The check includes the system the trial ran: the current
     deployment, not a bare boot or a fallback, with the kernel's modules bound. A trial that fails, hangs or ends before the check leaves
     the candidate at `tries=0`: the next boot is the old kernel, and it marks the
     candidate failed.
   - **Whenever `writing` is set,** on a finishing boot or on any other boot, it first
     compares the sha256 of the default slot's first `size` bytes with the manifest of
     the image `writing` names. `glassine.img=` alone doesn't show that the slot was
     written: on `bootpart-test`, the test slot boots the same image while the default
     slot may still be cut. If they don't match, it writes the default slot again from
     `state/bootimg/<writing>.img`, and if that fails, `writing` stays and `status` says
     the default slot can't boot.
   - Once the default slot matches, it completes what `writing_op` names, with no new
     health check (an accept's check ran in its trial):
     - `accept`: `current` ← candidate, the old one to `previous`, and the candidate keys
       and `requested` are cleared;
     - `rollback`: `current` and `previous` swap;
     - `repair`: a candidate, if one is set, is cancelled.

     Then `writing` and `writing_op` are cleared.

   How each hand-off writes the default slot is its own
   ([blocklist.md](blocklist.md) for `blocklist`).

**Hand-off** (board key `HANDOFF`): how the bootloader gets the selected kernel.

| Value | How | Boards |
|---|---|---|
| `bootpart-test` | the candidate's image written to a one-shot test slot, the default slot written on accept (today's `glassine-bootimg`) | boards with a spare slot; never the recovery partition (`install` refuses a `TEST_DEV` named `recovery`) |
| `blocklist` | a cold boot of a kernel file whose storage blocks the bootloader reads: the candidate is the loader's trial, a `request=trial` in the loader record, and the loader answers its parent bootloader with `set:<id>`; the default slot written on accept | the Note Air (planned; [blocklist.md](blocklist.md), [hub#53](https://github.com/GlassineOS/hub/issues/53)) |
| `uefi` | the candidate's kernel set written to the boot partition next to the default set, a one-shot request in the loader record, the default set changed by one write of that record ([boot-partition.md](boot-partition.md)) | a PC that starts from UEFI ([010](../specs/010-uefi-deployments/spec.md)), and a device whose FAT area is behind a base layer ([boot-partition.md](boot-partition.md#a-fat-area-behind-a-base-layer), [018](../specs/018-loader-below-uefi/spec.md)) |
| `kexec`, `hardboot` | from a minimal loader / a warm reset into a staged image | not specified here |
| empty | none: `install` refuses ("kernel updates are paused") | the Note Air today |

The records, the trial and acceptance above are the same for every value.

## Records

Every record is `key=value`, one per line, the format of the state files
([deployments.md](deployments.md#state-files)); the first line is `format=<N>` (this page:
1). Unknown keys are ignored; a missing key is empty. A change of a key's meaning bumps
`format`; a reader refuses a newer format.

**`kernel.manifest`** (`modules/<release>/`)

| Key | Meaning |
|---|---|
| `release` | the release |
| `source` | `URL@COMMIT`, or `<distribution>:<package>=<version>` for a distribution's kernel |
| `image` | the kernel image's file name in `modules/<release>/`: `Image.gz` (also when absent), `zImage` (32-bit ARM, `bootpart-test` only) or `vmlinuz` |
| `builder` | the builder image, `<image>@sha256:<64 hex>`, as `<cfg6>` uses it |
| `layout` | the build's tree layout version, as `<cfg6>` uses it |
| `config_sha256` | of the final `.config` |
| `image_sha256` | of the image (`Image.gz`, or the one `image` names) |
| `modules_sha256` | of the modules list (below) |
| `firmware` | space-separated `name@sha256-16` of the files under `firmware/`, `name` relative to `firmware/`, sorted by bytes. In a `name`, a `%` is written `%25` and a space `%20` (in that order; a reader undoes `%20`, then `%25`), so a name never holds a space |
| `provides` | features built in, from this repository's table (below) |
| `features` | the version of that table used |

The **modules list** is one line `<path> <sha256>` per regular file under
`modules/<release>/` except the image, `kernel.manifest` and everything under
`firmware/` (those have their own keys); `<path>` is relative to `modules/<release>/`,
without a leading `./`; lines sorted by bytes (`LC_ALL=C sort`), each ended by a newline.
The tree holds no symlinks or other special files (the build removes `modules_install`'s
`build` and `source` links, and turns a firmware package's links into hard links);
finding one fails the build. Hard links are regular files: each name has its own line
in the modules list or its own entry in `firmware`.

A kernel record says nothing about device trees. Which tree a device boots with which
kernel is named by the device's update (below, "Build outputs"), so a tree for a new
device, or a fixed tree, ships without a new kernel release: for an installed kernel it
becomes a candidate with the same release and its own image, and goes through a trial.

**dtb manifest** (`boot/dtb/<device>@<id>.manifest`): `device`, `sha256`.

**initramfs manifest** (`boot/initramfs/<commit12>@<id>.manifest`): `commit` (this
repository's, full), `sha256`, `state_format` (newest it writes), `needs`, `features`. The
name carries the content as well as the commit because the bytes also depend on the tools
the build installs (busybox, e2fsprogs), which `images` locks: a lock refresh gives a new
name, never different bytes under an old one.

**boot record** (in `state/bootimg/<id>.manifest`): `id` (the `glassine.img=` value),
`device`, `kernel` (release), `dtb` (identity), `initramfs` (identity), `cmdline`,
`board` (sha256 of the `board.conf` the header fields came from).

**Base manifest:** `/usr/share/glassine/base.manifest` in the base tree, defined here,
`key=value` like the other records: `format` (`1`), `base` (the base id, the same as the
subvolume's name), `version`, `locks`, `needs`, `features`. The image builder writes it
into the base before the subvolume is made read-only.

- `version`: the base's image version, as the image builder sets it (GlassineOS/images
  calls it a calendar version, `YYYY.MM.DD`); letters, digits and `._+~-`, at most 32
  characters. It names the base to people (the start menu's labels, `glassine-deploy
  list`); nothing compares or sorts it. A base without one is named by its
  distribution's `VERSION_ID`.

- `locks`: the package set the base was built from, as the sha256 (64 hex) of the
  concatenation, over the stages of the target's chain in build order, of the stage's
  name, a newline, and its lock file's bytes. A stage's lock is its whole installed set
  (`name=version`, sorted), so equal `locks` mean the same chain and the same packages.

**Feature names** are this repository's: a versioned table (`conf/kernel-features`, first
line `features=<N>`) maps each name to the config options that provide it (`btrfs` =
`CONFIG_BTRFS_FS=y`, `overlayfs` = `CONFIG_OVERLAY_FS=y`, `zram-writeback` =
`CONFIG_ZRAM_WRITEBACK=y`, …). The build derives `provides` from `.config` with it; nobody
writes it by hand. **A name keeps its meaning forever:** a new feature gets a new name, a
dropped one is never reused, and `features` only counts additions. The checks compare
names, never versions: a name the older side's table doesn't know counts as not provided.
So a kernel and a base built with different table versions still compare.

**The table's format** is one line per feature, after `features=<N>`: `NAME OPTION=VALUE
[OPTION=VALUE ...]`. `OPTION` is a kernel config option (`CONFIG_...`), `VALUE` is `y`
(built in), `m` (a module) or `y|m`; every condition on the line must hold in the `.config`,
and an option the `.config` doesn't set holds no value. Blank lines and `#` comments are
ignored. `lib/glassine-kernel-features derive TABLE CONFIG` prints the manifest's
`provides=` (names in table order) and `features=` lines, `check TABLE` validates the
table; `images` runs `derive` on the final `.config`. A base's `needs` are names from the
same table, which `images` takes from the stages of the base's chain, and its
`features` is the table version of the initramfs build in the same image.

## Which combinations boot

A boot image is **valid** when:

1. the kernel's `provides` covers the initramfs's `needs`;
2. it fits the board's limits: the image `PART_SIZE`, the ramdisk (initramfs and
   board.conf) `RAMDISK_MAX` when the board sets it.

Nothing checks that a device tree and a kernel belong together: the device-tree ABI only
promises that newer kernels accept older trees, so the trial (every install is one) is
what proves the pair. The build pairs them from one kernel commit.

A kernel **covers** a deployment when its `provides` covers the base's `needs` and its
subvolume is on the system partition.

A kernel manifest with no `features=` value (absent, or empty as `images` wrote it before
the table existed) **predates the table**: what it provides is unknown, so it counts as
covering every base, in `glassine-deploy` and in `glassine-bootimg install` alike. Only a
manifest with `features=N` can fail to cover, by a `provides` that lacks a name the base
needs. A kernel manifest that is missing altogether covers nothing that needs a feature.

Checked by:

- the build, when it packs (1–2);
- `glassine-bootimg install`, before the hand-off: 1–2, and that the kernel covers the
  deployments that will boot next (current, and a staged one). `previous` isn't required:
  an old deployment never blocks a kernel update; going back to it is checked when it is
  selected. If the current kernel doesn't cover it (exit 8), the way back is
  `glassine-bootimg rollback` first (the previous kernel's modules are kept), then the
  deployment's. The modules are checked
  at `<system>/modules/<release>`, not under `/lib/modules`, where a new release can't
  appear until it boots;
- `glassine-deploy select` (and so `rollback`) and `stage`/`reset`: refuse a deployment
  the current kernel doesn't cover, with a new exit code 8 ("not covered by the current
  kernel"). The same exit code covers a set kernel candidate (above), except for
  `rollback` and `reset --now`, which cancel it first.

## Packing

Where the hand-off needs a boot image, `lib/glassine-bootimg-pack` packs it on the device
with header fields from `board.conf`.
`images` keeps each device's target description, and its boot section **is** that
`board.conf`, verbatim; nothing is taken from a reference image. In the deployments layout
the packer takes the kernel from `modules/<release>/Image.gz` (or `zImage`) and the device
tree and initramfs from `boot/`, not from the base. The device tree is appended to either.
A zImage's release is read from its compressed payload (gzip, xz, or lzo through `lzop`),
which must be complete. The command line is held to `CMDLINE_MAX` and `CMDLINE_MAX_WORDS`
([boot.md](boot.md#board-keys)); the partition identities are in the image's board.conf,
not on the command line.

On a device with numbered slots ([016](../specs/016-numbered-boot-slots/spec.md); nothing
of it has run on the device, and the bootloader's one-time start of the second partition
is **not yet shown on hardware**), `DEFAULT_DEV` and `TEST_DEV` are two partitions, the
reason in `TEST_REBOOT_REASON` starts the second once, and both must start at or after
`WRITE_MIN_SECTOR`. A cut write of the default slot leaves such a device unable to start
on its own.

On `uefi` the image is a kernel set, and nothing is packed into a boot image: the set's
initramfs is one file made of the kernel's microcode archives
(`modules/<release>/microcode/`), the initramfs from `boot/`, the board's configuration
and, where the kernel builds boot-time drivers as modules, that kernel's boot-modules
archive, made from `modules/<release>/` with `build-boot-modules.sh`
([boot.md](boot.md#boot-modules)), in that order
([boot-partition.md](boot-partition.md#a-kernel-set)). The parts have no record of their
own: the image record's checksum covers the assembled file, which is kept as
`state/bootimg/<id>.img`. The initramfs file in `boot/` is the same for every kernel.

## Order on the device

1. `glassine-deploy receive --modules` (the kernel's subvolume), and `receive --boot` for
   a device tree or initramfs the device doesn't have yet.
2. `glassine-bootimg install <release> [--dtb <device>@<id>] [--initramfs <commit12>@<id>]`:
   checks, makes it the candidate, hands it off. An update passes all three from the
   device's `select/<device>` (below). Without the flags, the device tree and the
   initramfs are the ones in `current_img`'s boot record; with no `current_img` yet (a
   fresh installation, before the first accept seeds it), the ones the default slot's
   image was packed from, found as the seed finds them (nothing is written for that);
   neither there: refused, naming the flag. Board key `DEVICE` is required, and a device tree for another device is
   refused. Names must have their form: `<device>@<hex>` and `<hex>@<hex>` (a bare hex
   initramfs commit is accepted from records written before the id).
3. The trial, then accept (writes `state/kernel`). A module set stays as long as its
   kernel can start ([below](#which-kernels-can-start)); the others go by themselves
   ([deployments.md](deployments.md#unused-module-sets)).
4. Accept runs inside the trial, where no hibernation image can exist, so it never waits.
   A `rollback` changes the selected kernel while the system runs; until the next reboot
   the selected kernel isn't the running one, and a resume under it would be cancelled.
   So `glassine-hibernate` refuses (exit 3, with that reason) while `state/kernel` selects
   another kernel than the running one, and during a trial.

## Which kernels can start

`glassine-bootimg kernels` prints every kernel this board can still start, one line
`<release> <role>` each (a release may come more than once). It only reads and takes no
lock, so `glassine-deploy` runs it while it holds `state/.lock`, to keep those kernels'
module sets ([deployments.md](deployments.md#unused-module-sets)):

| Role | The kernel |
|---|---|
| `running` | `uname -r` (in the recovery that is the recovery's own kernel) |
| `current`, `previous`, `candidate`, `failed`, `deferred` | the release `state/kernel` names (a failed one: `retry` gives it a trial again) |
| `current_img`, `previous_img`, `candidate_img`, `failed_img`, `writing` | the `release` of the image record the key names |
| `default-slot` | not `uefi`: the kernel in the default slot's boot image (header version 0 to 2), read from the slot's own bytes: the kernel area, gunzipped when it is gzip, its `Linux version <release> ` string. So a kernel that reached the slot without a record (before the first accept seeds one, or written by hand) counts |
| `test-slot` | `bootpart-test`: the same for the test slot, when it holds a boot image |
| `blocklist` | `blocklist`: the release of the image the block-list record names |
| `set:<id>` | `uefi`: the `release` of every kernel set on the boot partition (`glassine/sets/<id>/set.rec`; a directory without one is a cut write the loader doesn't start). The loader may start any set a slot names, and a set needn't have a record (the installer's default before the seed). The recovery image isn't listed: its kernel uses no module set |

Without `state/kernel` on a board that isn't `uefi` (no kernel was ever installed
through `glassine-bootimg`, so nothing is recorded), it lists the running kernel and
the boot chain's only. On `uefi` the records come with the install, so a missing file
there is a loss.

It exits 1, naming what it couldn't read, when `state/kernel` is missing on `uefi` or
can't be read, an image key
names a record without a release, the default slot holds no boot image or one whose
kernel release can't be read (another compression, another header version, a cut write),
the default slot's kernel has no module set on the system partition (its only
protection where no record names it, so a release that matches no set is taken as
misread), the test slot holds such an image, the block-list record can't be read or names an image
without a release, the boot partition can't be mounted or a set's `set.rec` names no
release, `DEFAULT_DEV` is empty on a board without `uefi`, or `HANDOFF` is unknown. Then
nothing it printed is the whole list. The plain layout has no `kernels` (usage, exit 2).

On the Note Air today (no hand-off, `state/kernel` absent or naming nothing until the first
kernel update goes through `glassine-bootimg`) the kernels that can start are the
running one and the default slot's. Its recovery partition's kernel is not counted: the board
names no key for it, and the recovery's kernel uses no module set (everything built in).

## What the user sees

`glassine-bootimg status` is the interface. In this layout it prints `format=1`, then
`state=` (`none`, `candidate`, `trial`, `finishing`, `writing` or `failed`), then each key
of `state/kernel` that is set (except `deferred_dtb` and `deferred_initramfs`, the deferred
install's inputs), `reason=` for a failed candidate, and `default_slot=bad`
while `writing` is set and the default slot doesn't hold that image. The shell reads it
and notifies:

- once, when a kernel is the candidate and waits for its trial reboot, with a restart
  action (`glassine-bootimg reboot-test`);
- when a trial failed, with its `reason`.

A successful accept needs no message.

## Deployment meta

`kernel=` in a deployment's `meta`: the release it last booted under, written at accept;
informational only (`glassine-deploy list` already prints it). Kept so a per-deployment
kernel (with a kexec loader) is a loader change, not a format change: an empty value means
"the device's default".

## Interface additions

| Where | What |
|---|---|
| `glassine-deploy` | `receive --boot FILE` ("On the system partition"; an existing name is a no-op); exit 8 for `select`/`stage`/`reset`; `reset --now` and `rollback` cancel a kernel candidate first; `switch` leaves a deployment staged while a kernel candidate is set; `bases remove` also removes unused `boot/` files; unused module sets go by themselves, `bases` lists their kernels ("Which kernels can start") |
| `glassine-bootimg` | kernel records, trial and accept on the system partition in the deployments layout; `kernels` ("Which kernels can start"); `install` defers during a deployment trial or with a staged deployment; `cancel` (new); `status` `format=1`; `rollback --limit` (`uefi`: the rollback after the loader's limit, 010 FR-013) |
| initramfs | the kernel trial (boots current, no deployment try, no accept); the `DEVICE_PART` mount, verified before it is bound |
| `glassine-hibernate` | exit 3 while another kernel than the running one is selected, during a kernel trial, and while `DEVICE_PART` is read-write |
| `board.conf` | `DEVICE_PART`, `HANDOFF`, `BOOT_FORM`, `RAMDISK_MAX`; `KERNEL`, `DTB`, `INITRAMFS` only for the plain layout |

## When this is implemented

What changes with it:

- [deployments.md](deployments.md): the on-disk layout (`modules/<release>/` contents,
  `boot/`), `state/kernel` keys, `state/bootimg/`, `kernel=` in the meta table, the
  interface additions and exit 8.
- [boot.md](boot.md): `DEVICE_PART` and `HANDOFF` in the board keys; the boot steps (the
  two binds, `DEVICE_PART` after `gr_carry`, the kernel trial); its line that the Note Air
  uses `plain`, which is out of date.
- `initramfs/init` (`TRIES=1` and `ID=` from `/var/lib/glassine-bootimg`, and the "no staged
  test boot in this layout" path), `lib/glassine-root.sh` (a
  `gr_boot` mode that boots current without a try; the `DEVICE_PART` mount),
  `openrc/glassine-deploy-accept` (skips a kernel trial), `sbin/glassine-bootimg` (`ST`, `MODS`, the inputs it packs from),
  README.md (Kernel updates),
  `conf/board.conf.example`.
- docs.glassine.org, Boot flow: vendor partitions are mounted read-only without replaying a
  journal, except the seed's read-write copy.

## Build outputs

What a build of these artifacts hands on (to publishing, an installer, a device's update)
mirrors the system partition:

```
modules/<release>/                     as on the system partition
boot/dtb/<device>@<id>.dtb             + .manifest
boot/initramfs/<commit12>@<id>.cpio.gz + .manifest
bootimg/<id>.img                       a packed image per device (installers, first flash)
bootimg/<id>.manifest                  its boot record (the fields of an image record that
                                       don't depend on the device's state)
select/<device>                        the device's update (below)
```

`select/<device>` is a record (`format=1`): `device`, `kernel` (release), `dtb`
(`<device>@<id>`), `initramfs` (`<commit12>@<id>`). It is the only place a device tree is
paired with a kernel. A device's update compares it with the boot record of
`current_img` and, if one is set, of `candidate_img` (`kernel`, `dtb`, `initramfs`).
When either already matches, there is nothing to do: `install` would refuse an image that
is the current one already. Otherwise the update receives what the record names that the
device doesn't have, then runs `glassine-bootimg install <kernel> --dtb <dtb> --initramfs
<initramfs>`.

## Not covered here

- The boot partition of a PC: its layout, the loader record, a kernel set's files and
  the splash store are in [boot-partition.md](boot-partition.md).
- The kexec loader (it consumes the same layout and records).
- How `images` builds these, signing and publishing.
