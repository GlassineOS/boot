# Boot: the initramfs and its layouts

`initramfs/init` is PID 1 of the boot image. It has two roles (default and test) and
two root layouts. Roles, developer mode and hooks are described at the top of
`initramfs/init` and in the [README](../README.md). This page covers the root
layouts and the hibernation step.

Status of the deployments layout: built and host-tested ([testing.md](testing.md));
**not yet run on hardware**. The Note Air's board configuration still uses `plain`.

## Board keys

From `conf/board.conf.example` (shipped as `/etc/glassine-boot/board.conf` in the
image):

| Key | Default | Meaning |
|---|---|---|
| `ROOT_PART` | — | the root (plain) or the system partition (deployments): its GPT name, or `PARTUUID=<id>` ("Partitions by identity") |
| `ROOT_FSTYPE` | `ext4` | its file system |
| `ROOT_LAYOUT` | `plain` | `plain` or `deployments` |
| `USERDATA_PART` | — | userdata (deployments): GPT name or `PARTUUID=<id>` |
| `USERDATA_PREFIX` | `media/glassine` | the directory on userdata, the same value as deploy.conf's |
| `HANDOFF` | empty | how a new kernel reaches the bootloader in the deployments layout: `bootpart-test`, `blocklist` (no board sets it yet: [blocklist.md](blocklist.md#board-keys)), `uefi` (a PC: [boot-partition.md](boot-partition.md)), empty = kernel updates paused ([kernel-artifacts.md](kernel-artifacts.md)) |
| `BOOT_FORM` | empty | where the loader record is: empty, the FAT boot partition with `HANDOFF=uefi` and none otherwise; `raw`, the raw boot partition of a machine whose parent bootloader starts the loader ([boot-partition.md](boot-partition.md#the-running-systems-writer), specs/012); never with `HANDOFF=uefi` |
| `BOOT_PART` | `glassine-boot` | the GPT name of the boot partition; with `HANDOFF=uefi` also `PARTUUID=<id>` (an MBR disk, [boot-partition.md](boot-partition.md#a-fat-area-behind-a-base-layer)) |
| `BOOT_OFFSET` | empty | where the FAT area starts in the boot partition, bytes; empty: the whole partition. With it the area holds two kernel sets and the recovery image (`glassine-bootimg recovery install`), and `reboot recovery` writes the loader's request, never the bootloader's `TEST_REBOOT_REASON` ([boot-partition.md](boot-partition.md#a-fat-area-behind-a-base-layer)) |
| `BLOCKLIST_RECORD_PART`, `BLOCKLIST_ABL_PART`, `BLOCKLIST_ABL_SHA256` | — | the `blocklist` hand-off, which also needs `BOOT_FORM=raw` ([blocklist.md](blocklist.md#board-keys)) |
| `DEVICE` | — | the device name of the board's device trees (`<device>@<id>`), for `glassine-bootimg install` |
| `DEVMODE_ADDR`, `DEVMODE_NETMASK`, `DEVMODE_DHCP_START`, `DEVMODE_DHCP_END`, `USB_VENDOR`, `USB_PRODUCT`, `USB_MANUFACTURER` | — | developer mode (`glassine.devmode=usb` only): the USB network's address and developer range, in the initramfs (telnet, HTTP) and in the booted system (`glassine-devmode`: SSH with the developer folder's keys; README, "Developer mode") |
| `WATCHDOGS` | `/dev/watchdog:20` | the hardware watchdogs, `DEVICE:SECONDS` space-separated: the initramfs starts a busybox watchdog daemon for each (petting every 5 s; a device whose driver still probes gets 3 s); the soft restart (`glassine-restart`, `soft`) and the hibernation step keep or stop every one of them (`lib/glassine-watchdog.sh`) |
| `WRITE_MIN_SECTOR` | empty | the lowest first sector (512 bytes) a slot or userdata may start at: nothing before it, and nothing that isn't a partition, is written by `glassine-bootimg` or formatted by the first start; empty = no bound ([016](../specs/016-numbered-boot-slots/spec.md) FR-011) |
| `CMDLINE_MAX`, `CMDLINE_MAX_WORDS` | empty | the bootloader's limits of a boot image's command line, in characters (inclusive) and words, `glassine.img=` counted: the packer refuses a longer one, and with either set a `;`, `$`, quote or backslash |
| `DEVICE_PART` | empty | GPT name or `PARTUUID=<id>` of the ext4 partition that holds the device seed (`glassine/`); empty = no device data ([kernel-artifacts.md](kernel-artifacts.md#device-data-files-from-the-device-itself)) |

### Partitions by identity

A partition table without names (MBR) has no `PARTNAME` and no `by-partlabel`. There
`ROOT_PART`, `USERDATA_PART`, `DEVICE_PART`, `DEFAULT_DEV`, `TEST_DEV` and deploy.conf's
`SYSTEM_DEV`/`USERDATA_DEV` take `PARTUUID=<id>` (the last four also the path
`/dev/disk/by-partuuid/<id>`, resolved without udev). `<id>` is a GPT unique partition
GUID, or the MBR form `<8 hex disk signature>-<2 hex partition number>`, as the kernel
writes it. It is read from the uevent's `PARTUUID=`, else from the disk's own table, and
must name exactly one partition. Whoever writes the MBR picks the signature: a fixed one
makes the identities the same on every unit, so they can stand in board.conf.

`BOOT_PART` of the raw form and the `blocklist` hand-off's partitions are found by GPT name only, and
`glassine-slot` works on GPT A/B slots: they don't serve such a device.

The booted system reads the same keys from `/etc/glassine-bootimg/board.conf`, which the
image builder installs (the seed tool takes `DEVICE_PART` from there, `glassine-devmode`
the developer mode keys).

## Command-line keys

Keys the boot chain passes to the initramfs on the kernel command line. The initramfs
reads all four (built and host-tested, and on x86-64 under OVMF in QEMU; not yet run on a
real PC). Each is one word of the command line, matched whole; a key given twice is
refused (no partition taken, no request).

| Key | Meaning |
|---|---|
| `glassine.img=<id>` | the image this boot runs, 16 hex digits: the id of its image record ([kernel-artifacts.md](kernel-artifacts.md#kernel-records-trials-and-hand-off)) |
| `glassine.system=PARTUUID=<uuid>` | the system partition (deployments layout), by its partition identity (the GPT GUID, or the MBR form of "Partitions by identity"), lower case (compared in lower case). When given, it is used in place of `ROOT_PART`, and a partition of that name with another identity is never taken: a value that isn't `PARTUUID=` and a whole identity, or an identity no partition has, finds no partition, and so does one that two partitions carry (a cloned disk). The initramfs reads a partition's identity from the kernel's uevent (`PARTUUID=`, where the kernel gives it; Linux 6.12 doesn't), else from the disk's primary GPT entry of that partition's number, taken only when the entry's first block is the partition's start. It waits as long as for a name (15 s) |
| `glassine.userdata=PARTUUID=<uuid>` | userdata, the same way, in place of `USERDATA_PART` |
| `glassine.boot=PARTUUID=<id>` | part of a kernel set's base command line: this start came from that boot partition, not from `BOOT_PART` ([boot-partition.md](boot-partition.md#a-fat-area-behind-a-base-layer)) |
| `glassine.deploy.once=<deployment id>` | the one-shot deployment request ([010](../specs/010-uefi-deployments/spec.md) FR-042 to FR-047): start this deployment for this boot only, in place of the pick, with no state written. Only the boot chain adds it, for one start; it is never part of a stored command line. What the initramfs does with it is in "Deployments layout", step 3 |
| `glassine.trial=bare` | a trial boot ([Trial boots](#trial-boots)): the kernel was started by kexec from the running system to try it. Any other value (an empty one too) is a refused trial |
| `glassine.trial.base=<base id>` | the base a `bare` trial runs, given once |
| `glassine.trial.return=<minutes>` | how long the trial runs before it reboots into the daily system (1 or more, default 10) |

In the plain layout these keys are not read: `ROOT_PART` is found by its board value.
The running system's tools that work on the two partitions after the initramfs
(`glassine-deploy`, the first start, hibernation, the shutdown's read-only step,
`glassine-bootimg`'s userdata) find them
by the same two keys where `deploy.conf` names neither, under the same rules
([deployments.md](deployments.md#which-partitions)).
`DEVICE_PART` is found by its board value only.

A machine whose partition names are unique to it by construction (a device with one
disk) passes no identities. A PC's kernel sets always carry both
([boot-partition.md](boot-partition.md#the-command-line)).

## Boot modules

A kernel that builds the drivers of its disks or the file systems of the system
partition, userdata and the deployment's root as modules (a PC's distribution kernel
does) can't reach them on the system partition: they are what mounts it. So the modules
travel with the kernel, not with the initramfs and not on the system partition:

- **The archive.** `build-boot-modules.sh MODDIR OUT.cpio.gz` makes one kernel's
  boot-modules archive from its `modules/<release>/` tree
  ([kernel-artifacts.md](kernel-artifacts.md#on-the-system-partition)). It holds the
  modules `conf/boot-modules` names (NVMe and VMD, SATA, virtio, eMMC behind PCI or ACPI,
  USB disks; btrfs, ext4, overlay), with their dependencies (`modules.dep`) and soft
  dependencies (`modules.softdep`: btrfs's checksums), decompressed, under
  `lib/glassine-boot/modules/<release>/`, and `load`, their names in load order. A name
  the kernel builds in adds nothing. btrfs, ext4 and overlay are required: a kernel with
  one of them neither built in nor as a module fails the build. Reproducible: the same
  tree and list give the same bytes. Needs kmod (`modprobe --show-depends` resolves names
  and aliases exactly as the kernel's own tools do).
- **The kernel set.** Where the archive exists, it is the last part of a kernel set's
  initramfs: the kernel's microcode, the initramfs file, the board's configuration,
  then that kernel's archive ([boot-partition.md](boot-partition.md#files); the kernel
  unpacks concatenated archives in order). The initramfs file stays the same for every
  kernel, and each
  keeps its own identity ([kernel-artifacts.md](kernel-artifacts.md#the-four-artifacts)).
  A kernel with everything built in (the Note Air's) has no archive, and its boot image
  is unchanged.
- **At boot.** First thing after `/proc`, `/sys` and `/dev`, before the watchdog is
  armed and before any partition is looked for, the init loads `load`'s modules in order
  from `lib/glassine-boot/modules/<uname -r>/` (`insmod`; one already loaded counts as
  loaded) and logs `boot modules: N of M loaded`, naming any that failed. The boot goes
  on either way: a disk whose driver failed shows up as "root partition … not found".
  An archive for another release loads nothing and says so. No archive: no step, nothing
  logged. Everything else the booted system needs comes from the modules subvolume,
  bound on `/lib/modules/<release>` by the boot (below).

## Plain layout

`ROOT_PART` is checked (`fsck -p`) and mounted read-write. Then `switch_root`.

## Deployments layout

The data model is in [deployments.md](deployments.md). The default boot runs these
steps from `lib/glassine-root.sh`:

1. **The kernel trial** (`gr_kernel_mode`): with a `glassine.img=` on the command line,
   `state/kernel` is read from the system partition mounted `ro,rescue=nologreplay`. The
   image `writing` names makes a finishing boot, `candidate_img` a trial
   ([kernel-artifacts.md](kernel-artifacts.md), "A kernel trial"). Neither resumes. A
   trial on the test slot runs the default boot without waiting for the host, as a
   staged image's test boot does in the plain layout.
2. **Hibernation** (`gr_resume`), before anything else is mounted. See below.
3. **Boot** (`gr_boot`):
   - The system partition is mounted read-write and `state/.lock` is taken.
   - A trial takes its kernel try (`tries=0`, `requested` cleared, one write).
   - Userdata gets `e2fsck -p` and is mounted.
   - The deployment is picked (one try used) and assembled with its modules
     subvolume for `uname -r`. On a trial or a finishing boot, current is assembled
     instead, with no pick and no deployment try.
   - With an empty `DEFAULT_ROLE_MATCH` (a bootloader that marks neither slot) and
     either `HANDOFF=bootpart-test` or `HANDOFF=uefi` with `BOOT_OFFSET` (a base layer), a
     trial that fails before `switch_root` reboots at once: the trial was started once,
     so this is the old default.
   - With `glassine.deploy.once=<id>`, that deployment is assembled in place of the
     pick, for this start only: no try used or given back, `state/deploy` not written
     (also not when it names the candidate). It is dropped with a message, and the
     ordinary pick runs with nothing marked failed, when it names a deployment that
     isn't there, is staged or doesn't assemble, and on a trial or finishing boot or a
     boot without userdata. A hibernated session comes first: a resume drops it (said
     before the resume write). An id that isn't a deployment id
     (`[A-Za-z0-9._-]+`, no leading dot) is dropped before anything is read.
   - The person's storage is bound into it: `home/` and `flatpak/` under the userdata
     prefix on `/home` and `/var/lib/flatpak`, and `/var/tmp` made a shared bind of
     itself (`gr_storage`; [deployments.md](deployments.md#the-persons-storage)). A
     bind that fails leaves the deployment's own directory and is reported in
     `/run/glassine/storage`; the boot goes on.
   - Fallbacks:
     - a candidate that does not assemble is marked failed;
     - after that come current, then previous;
     - without userdata, or with no deployment that assembles, a bare boot: the base
       read-only with a tmpfs upper (nothing kept, nothing bound from userdata; only
       `/var/tmp` is made shared). The base is current's, or else the last by name.
       The first boot of an install is one: the first start then makes the first
       deployment in the booted system ([deployments.md](deployments.md#the-first-start)).
   - A state format newer than the initramfs is read but never written, and the boot is
     neither a trial nor a finishing boot.
4. The boot's pstore save, the log and the developer hooks run. `/var` is writable.
5. **Carry** (`gr_carry`):
   - A tmpfs goes on `/run` of the new root. If the base has no `/run`, it is made
     through the overlay.
   - The system partition, userdata and the merged overlay are moved to
     `/run/glassine/{system,userdata,root}`.
   - The booted id is written to `/run/glassine/booted`, and `trial`, `finishing` or
     nothing to `/run/glassine/kernel-boot` (`glassine-deploy-accept` skips the first
     two). The id of a deployment started by request goes to
     `/run/glassine/deploy-once` (empty otherwise; `glassine-deploy-accept` accepts
     nothing then, 010 FR-044). What the storage step did goes to
     `/run/glassine/storage`.
   - The kept assembly (below) is copied to `/run/glassine/kept/`, or
     `/run/glassine/kept.none` says why there is none (`test-role`, `kernel-trial`,
     `bare`). The restart record `/run/glassine/restart` says `kind=cold`.
   - The lock is released.
6. **Device data** (`gd_boot`, `lib/glassine-device.sh`), only when the root's
   `/usr/share/glassine/device-data.list` names files and the board has `DEVICE_PART`:
   the seed on `DEVICE_PART` is mounted `ro,noload` on `/run/glassine/device-part` and,
   if its files verify, `glassine/` bound read-only on `/run/glassine/device` and the
   firmware path set; otherwise nothing is bound and the seed service in sysinit fills
   it ([kernel-artifacts.md](kernel-artifacts.md#device-data-files-from-the-device-itself)).
   No list: no step, nothing logged.
7. `switch_root`.

### The soft start

A soft restart (`glassine-deploy restart`, [deployments.md](deployments.md#restart))
starts the next session without the firmware, the loader or a new kernel. The cold
start leaves the **kept assembly** in `/run/glassine/kept/`: `init`, `soft`, the
initramfs's busybox, `lib/glassine-boot/glassine-*.sh` and `board.conf`, `.complete`
written last (no developer hooks, no boot modules). The steps:

1. `glassine-deploy restart` writes `/run/glassine/restarting` and signals PID 1 (busybox
   init: `SIGQUIT` restarts; `SIGHUP` + `SIGQUIT` 2 s later for an init that read its
   inittab before the `::restart:` line was there. Init takes one signal per pass of its
   loop and sleeps 1 s after each, so a `SIGHUP` before every `SIGQUIT` would cost that
   second). Init runs the `shutdown`
   runlevel: `glassine-restart` takes over the watchdogs for the whole stop (a feeder per device a daemon petted); the
   shutdown switch runs as at a cold shutdown; `glassine-mount-ro`,
   `glassine-reboot-reason` and the loader's shutdown mark skip themselves while
   `restarting` exists. Init then ends every process and execs its `::restart:`
   action, `/usr/lib/glassine-boot/soft-start`.
2. `soft-start` execs the kept `soft` with the kept busybox. Without `restarting` or a
   complete kept assembly it makes both file systems read-only and reboots.
3. **Stage 1** (`soft`): the mounts private, a tmpfs stage, the kept assembly and the
   runtime files (`/carry`) copied onto it, `pivot_root` into it.
4. **Stage 2**: `/dev`, `/proc` and `/sys` moved onto the stage; every process left is
   killed and must be gone within `RESTART_LIMIT_S` (one in uninterruptible sleep turns
   the restart cold); the system partition and userdata mounted again (the same live
   file systems: userdata's mount count doesn't change); every mount of the old root
   unmounted, none lazily; the decision of `restart --check` made again; the pick and
   assembly of the cold start (`gr_soft_boot`, the same `gr_boot_pick`), a candidate's
   try taken as at a cold start; the carry (`gr_carry`: `kind=soft`, `from`, `count`,
   the switch's result, the runtime files that live per kernel run carried); the device
   data step; `switch_root` into the new root's init.

The watchdogs are fed between the steps. A step that fails or takes longer than
`RESTART_LIMIT_S` turns the restart cold: the reason goes to `restart.cold` under the
userdata prefix (the next session's record shows it once as `cold_reason=`), both file
systems are made read-only and the system reboots. Before the pick nothing is written,
so a cold turn costs no try. Test hooks (`test.conf` beside `soft`): `docs/testing.md`.

**The base must list `/` as `bind,ro` in `/etc/fstab`:** `overlay / overlay bind,ro 0 0`.
OpenRC's `root` service (pulled in by `localmount`) remounts `/` read-write unless
fstab says `ro`. It then remounts every fstab entry with `mount -o remount,<options>`,
so a plain `ro` would make the whole overlay read-only, `/etc` and `/var` included.
`bind,ro` changes only the `/` bind. Found by the QEMU test, 2026-10-29.

The test role's staged-image test boot is the kernel trial of step 1 in this layout:
the plain layout's pending record would be on userdata, which nothing mounts before the
hibernation step.

## Trial boots

A kernel started by kexec from the running daily system (the launcher is the board's,
not this repository's) to try the whole userspace on a new kernel. The word
`glassine.trial=bare` makes the initramfs boot a trial instead of a deployment. A trial is
one-shot by construction: it keeps nothing and returns to the daily system by itself.

What the initramfs does, in this order:

1. No developer mode (a `glassine.devmode=usb` the command line inherited is ignored), no
   hibernation resume, no loader record read or written, no deployment pick, no kernel
   trial record.
2. Every disk of the board's storage (everything but loop, RAM, compressed-RAM, device-mapper
   and network block devices) is set read-only at the block layer (`force_ro`; a partition
   follows its disk), then every disk and partition is read back as read-only. If one is
   not, or no disk was found, nothing is mounted and the machine reboots. This is the
   guarantee: a service that mounts userdata finds it read-only, and nothing can write
   a boot partition, `misc`, the partition table or a state record.
3. The system partition is mounted read-only without a log replay
   (`ro,rescue=nologreplay`): no state lock, no fsck, nothing read from `state/`.
   Userdata is never mounted (no fsck either).
4. The root is the base named by `glassine.trial.base=` on a tmpfs upper
   (`gr_boot_trial`, the same assembly as a bare boot), `/` read-only, `/etc`, `/var`,
   `/usr/local`, `/opt`, `/home` and `/root` writable on the tmpfs upper, the kernel's
   module set bound read-only. Nothing a session writes outlives it. `/run/glassine/booted`
   says `bare:<base>`, so the services that already skip a bare boot skip this one, and
   `/run/glassine/trial` (`kind=bare`, `base=`, `return_min=`) marks it.
5. The initramfs places, in the tmpfs upper only, an OpenRC service `glassine-trial` (boot
   runlevel) that reboots the machine after `glassine.trial.return` minutes (a plain
   `reboot`, then `reboot -f` 45 seconds later). A second return does not depend on
   OpenRC: a process in the new root (started by the initramfs in a chroot, so it outlives
   the switch_root) runs `reboot -f` two minutes after the service's reboot is due, so a
   system whose init is stuck still goes back. A hung kernel is the board's watchdog's.
   Services that must not run are replaced, in the upper, by ones that do nothing and
   succeed (so a service that needs one still starts): `glassine-first-start` (it would
   format), `glassine-powerd` (no suspend in a first trial) and the names in the board's
   `TRIAL_MASK` (services that would mount or write userdata).
   The base alone has no account and none of the running system's settings. A launcher
   may append one more cpio archive to the initramfs, with its files under `trial-state/`
   (a list it reads from the running system's `/etc`: `passwd`, `group`, `shadow`, SSH keys
   and host keys, the settings and the runlevel links; no home, no saved Wi-Fi
   networks). `gr_trial_state` copies those files, one by one, into the tmpfs upper (the
   archive is built on the device, in memory, and never ships with the initramfs), makes
   the first desktop account's home empty under `/home` (seeded from `/etc/skel`, owned
   by it) and appends `network=skipped` and `packs=` to `/etc/glassine/setup.conf`, so
   the first-run setup has nothing to ask. Without the archive the base's own accounts
   are all there is.
6. A trial that cannot start (an unknown kind, no or two bases, a base that is missing, a
   disk that stays writable, a failed mount) logs why and reboots at once. It never waits
   for a host, never opens a shell and never powers off.

While `/run/glassine/trial` exists, the tools that write a state or boot record do nothing
or refuse (exit 75, said on stderr):

| Tool | In a trial |
|---|---|
| `glassine-deploy` | `status`, `list` and `bases` read; every other command is refused (the switch, the restart and the accept included) |
| `glassine-deploy-accept`, `glassine-switch-hook`, `glassine-device-seed` | do nothing (exit 0, so their services do not fail) |
| `glassine-bootimg` | `status` and `kernels` read; `promote` does nothing; every other word is refused |
| `glassine-loader-mark` | `has-record`, `can-request` and `restart-check` answer; `healthy` and `shutdown` do nothing; every other word is refused |
| `glassine-hibernate`, `glassine-loader-update`, `glassine-splash-store`, `glassine-boot-raw` | refused |

The guard is the second layer; the read-only disks are the first. The end of a trial is a
normal reboot: the tmpfs and the read-only mounts need no shutdown step.

## Hibernation

The swap file is `<prefix>/swap/hibernate` on userdata, and the guard file sits next to
it ([format](deployments.md#the-hibernate-guard)). The rules:

1. **Nothing before it.** No fsck and no read-write mount of either partition before
   this step. A read-only ext4 mount would still replay the journal, and a btrfs mount
   its log tree. Userdata is read only with `debugfs`. The system partition may be
   mounted `ro,rescue=nologreplay` to read `state/`, and is unmounted again before the
   resume write.
2. **Finding the image.** `debugfs bmap` gives the file's first block. The swap header
   there must carry `S1SUSPEND` at byte 4086. Userdata's block size must be 4096 (the
   page size); otherwise there is no resume and nothing is written.
3. **When it resumes.** All five guard keys must match, and `state/` (read without a
   write) must boot the guard's deployment. A boot in the test role and a boot with
   `glassine.noresume` on the command line never resume.
4. **The resume write.** `resume_offset` = the block, then `maj:min` of userdata to
   `/sys/power/resume`. The watchdog is stopped right before (busybox's magic close;
   the SoC watchdog can't wait out an image load) and re-armed if the write returns.
5. **Otherwise: cancel.** `SWAPSPACE2` is written back over the signature on the raw
   device, followed by `sync` and `blockdev --flushbufs`. It is the only write before
   the mounts. If that fails, nothing is mounted and the boot stops.

The hibernate step is `glassine-hibernate` (the running system):

```
glassine-hibernate setup [MIB]   create the swap file (default: half the RAM)
glassine-hibernate check         would `now` hibernate? exit 0 = yes
glassine-hibernate now [--reboot]  hibernate; returns after the resume
```

`now` refuses while a switch runs (`switching`) or `glassine-deploy` holds the state
lock (exit 4), on a bare boot, without the swap file, a 4096-byte first block or
`disk` in `/sys/power/state`, and when the state would boot another deployment next
(a candidate on its last try, or one selected since this boot), because the initramfs
would then cancel the image (exit 3). Otherwise it holds the state lock across the
hibernate, switches the swap file on (if it isn't), writes the guard, then
`resume_offset` and `resume` (the same block and device the initramfs will use),
`shutdown` to `/sys/power/disk` (exit 3 if the kernel doesn't offer the mode), stops the watchdog daemon (magic close) and writes
`disk` to `/sys/power/state`. Before all that, before the device steps, it takes the
session's picture for the next start (GlassineOS/shell's `glassine-start-picture`, at
most 8 s: the screen with the shell's resume notice, in the display's resting
orientation; the shell decides what it shows) and writes it as it is as the splash
store's override (`glassine-splash-store override --picture`,
at most 10 s), so the next start shows it while the resume runs (011 FR-024 to
FR-028); a picture that can't be taken or written is said and changes nothing else, and
`HIBERNATE_PICTURE=no` in `deploy.conf` turns it off. `HIBERNATE_PICTURE=leave` is for a
display that keeps its picture without power: no picture is taken, the override is
"leave the screen" (`override --leave`), and the next start draws nothing over what the
display shows. When the kernel returns (resumed, or it refused), it
starts the watchdog again with its old arguments, removes the guard, switches the
swap file off again and makes sure it carries the plain swap signature. Then it removes
the override it wrote (also when the hibernate is cancelled). `--reboot`
writes `reboot` instead of `shutdown` (bring-up: a failed resume keeps pstore); a
kernel without `/sys/power/disk` can only use its default (power off), so `--reboot`
refuses there (exit 3). The watchdog is restarted directly, not through the init
system: a watchdog service's pidfile goes stale (the initramfs starts it, so
nothing reads that pidfile today).

The swap file is made by the `glassine-hibernate-setup` service (default runlevel) on a
deployments boot: `setup` in the background at the lowest CPU and I/O priority, so the
boot doesn't wait for the write. A ready file is kept. `HIBERNATE_SIZE_MB=0` in
`deploy.conf` turns hibernation off: the service does nothing.

Device steps belong to the board, not to this tool: executables in
`HIBERNATE_HOOKS` (default `/etc/glassine/hibernate.d`) run in name order with `pre`
before anything is written (a failure cancels the hibernate, exit 1), and in reverse
order with `post resumed` or `post failed` when the kernel returns or after a cancel.
A post hook must cope with a pre step that did not run. It never shuts
down or reboots by itself and never runs the shutdown switch.

## The splash store

`glassine-splash-store` is the running system's command for the splash store of
[specs/011](../specs/011-boot-splash/spec.md) (FR-003). Today it writes and removes the
one-time override; setting and removing the splash itself, and converting a picture into
the store's format, are not built yet (FR-003 keeps them; `glassine-boot-raw splash`
writes a finished image on the raw form).

```
glassine-splash-store has-store                       exit 0: this board has a store the system can write; 3: none
glassine-splash-store override --leave [--wait S]     the override "leave the screen" (kind 1)
glassine-splash-store override FILE [--wait S]        FILE, a format-2 image, as the override
glassine-splash-store override --picture PNM [--wait S]
                                                      PNM (binary P5 grey or P6 RGB) as the override: an image
                                                      for the mode of its size, grey8 or rgb888, LZ4 without
                                                      the filter (gspl-encode --compression fast)
glassine-splash-store override --remove [--wait S]    no override
```

- **Where:** from `board.conf` (`/etc/glassine-bootimg/board.conf`). `BOOT_FORM=raw`: the
  region `override` of the raw boot partition (`BOOT_PART`, found as the loader record's
  writers find it), by "Writing a region"; removal zeroes the region's first 4096
  bytes and reads them back. `HANDOFF=uefi`: `\glassine\splash\override.gspl` on the FAT
  boot partition, mounted for the one command under `/run/glassine/splash-store`, written
  by the store's rule (`.new`, synced, read back, the old file removed, renamed, each
  synced); an image larger than the free space less 64 KiB is refused. Any other board,
  a raw partition without a valid table or an `override` region, or a boot partition
  that holds no FAT: no store ([boot-partition.md](boot-partition.md#the-splash-store)).
- **"Leave the screen"** is the 64-byte header of format 2 with kind 1, every picture
  field and the payload length zero, and its CRC; no payload. An image is checked as the
  reader checks it (header, CRCs, length) before anything is written.
- **Bounded:** the device's lock is waited for `--wait` seconds (default 10); a TERM
  unmounts what it mounted. On the raw form it is the lock `glassine-boot-raw` and the
  record's writers take; on FAT it only keeps two of these writers apart (the record's
  writers hold the state lock and write other files). No state lock is taken: the
  shutdown step runs it after the system partition is out of the mount table.
- **Exit:** 0 written; 1 not written (a refused image, the lock held, a write or
  read-back that failed; said; the old override or none, never a part of one); 2 usage;
  3 no store.
- **Callers:** the cold shutdown (`glassine-mount-ro`, [deployments.md](deployments.md#the-shutdown-switch))
  writes "leave the screen" where the shell's shutdown screen left
  `/run/glassine/screen-keep` (GlassineOS/shell 009), so a bistable panel keeps the
  screen through the next start.

## Slots

On a dual-boot device the bootloader's A/B slots hold two systems (the Note Air:
A = Android, B = GlassineOS), not two copies of one. The bootloader's tries are then
the fallback between them, below the deployment tries of one system: a slot that
never reaches a working system (a broken kernel or initramfs) runs out of tries and
the bootloader boots the other slot.

`glassine-slot` (`src/glassine-slot.c`) reads and writes that state in the GPT
attributes of `boot_a`/`boot_b`, in the scheme of Qualcomm's bootloader (ABL): bits
48-49 priority, 50 active, 51-53 tries, 54 successful, 55 unbootable. ABL boots the
active slot with the highest priority; it counts one try per boot while the slot is
not successful, and with no tries left it marks it unbootable and boots the other
slot **only if that one is successful**. So a fallback target must have been marked
successful by its own system.

| Command | Does |
|---|---|
| `status [--porcelain]` | both slots, the booted one (`androidboot.slot_suffix`), and the one ABL boots next |
| `set-active a\|b [--successful]` | ABL's own `set_active` on its attributes: the slot gets priority 3, 7 tries, not successful; the other keeps its state with priority 2. `--successful`: marked successful at once, for a system that can't mark itself. Only on the layout below |
| `mark-successful [a\|b]` | the booted slot (default) works: successful, no tries counted (tries back to 7); no write when it already is |
| `reset-tries [a\|b]` | not successful again with 7 tries: after a kernel update in that slot |

`set-active` makes a slot the parent's default **permanently**. Where the loader runs only on
one slot (the dual-boot Note Air: the loader on slot B), switching to the other slot's system
this way takes the loader, the start menu and the recovery hand-over out of every later
start; a restart into the other system once is `reboot other:android`
(`glassine-reboot-clean`, a loader request; [handback.md](handback.md#the-other-system)).

**Floor and baseline, and the re-pin (the Note Air under ABL v3.6).** The ABL starts the
GlassineOS loader on **every** normal start, whichever slot the GPT names active, and
never writes the GPT on that path. The loader's answer decides: GlassineOS (the
**baseline** answer, or a kernel set) is slot B, held in RAM for that start when the GPT
names A; Android once is slot A; no valid answer (no loader, a broken loader region) is the
GPT's active slot as without the loader, the **floor**. So a stray `glassine-slot
set-active a` still boots GlassineOS, but the GPT keeps naming A: that is what the floor
boots if the loader is ever missing. To keep the floor pointing at GlassineOS, an accepted
start on slot B re-pins it: `glassine-deploy-accept` runs `glassine-slot set-active b
--successful` when `booted=b` and `next` is not `b` (`SLOT_TOOL` and `SLOT_PIN=b` in
deploy.conf, [deployments.md](deployments.md#accepting-a-candidate)); nothing is written when the GPT
names B already, and never on a start that is not healthy and accepted. The ABL passes the
GPT's active slot to the loader as the informative load-option word
`glassine.active_slot=a|b|-` ([handback.md](handback.md#starting-the-loader-the-parents-side)); loaders ignore
words they don't know.

With no `--disk` the tool finds the disk of
`boot_a` through `/dev/block/by-name/boot_a` (or `/dev/disk/by-partlabel/boot_a`), takes
that partition's parent from sysfs and opens the disk node in `/dev/<disk>`, then in
`/dev/block/<disk>` (a recovery's device manager has only the second), then
`/dev/block/<major>:<minor>`, each accepted only when it is a block device with the
disk's own major and minor.

ABL's `set_active` does more than the attributes when the slot changes: it swaps
the partition type GUIDs of each `_a`/`_b` pair, and on UFS it switches the boot LUN.
At boot it refuses a slot whose `boot` partition has the type GUID of that slot's
`system` partition, or that has no `system` partition. `glassine-slot` writes only
the attributes, which is the same thing on an eMMC disk where each `_a`/`_b` pair
shares its type GUID (the [A/B guide](https://docs.glassine.org/guides/ab-on-single-slot/)'s
layout). Anywhere else `set-active` refuses (exit 3); the other commands only touch
the attributes and work on any layout.

Only the two attribute words change; when the two GPT copies differ elsewhere it
refuses (exit 3). It writes the backup copy first, then the primary, each with
fsync, and reads both back. A cut between the writes leaves the primary (what ABL
reads) on the old state; a broken copy is rebuilt from the valid one on the next
write. Exit codes: 0, 1 I/O, 2 usage, 3 refused, 6 busy (`flock` on the disk).

Who marks a slot successful: GlassineOS's accept service, once a boot is healthy,
whichever deployment booted. A system without a marker (the Note Air's Android
today) must stay marked successful by hand, or each of its boots uses up a try.

## Files in the image

`build-initramfs.sh` adds `e2fsck`, `dumpe2fs` and `debugfs` (with their libraries)
and `/lib/glassine-boot/glassine-{state,root}.sh`. The build container needs
`busybox-static busybox-extras e2fsprogs e2fsprogs-extra cpio gzip`. btrfs and overlayfs
must be built into the kernel or loaded before `/init` needs them; no btrfs-progs is
used.
