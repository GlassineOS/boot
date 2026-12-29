# Testing

`make check` runs nineteen host suites in Docker (Alpine 3.22, `test/restart` 3.24; busybox userland as on the
device). Each prints `ok`/`FAIL` lines; exit 0 = all pass.

| Suite | Container | What it proves |
|---|---|---|
| `test/bootimg` | plain | `glassine-bootimg`'s state machine: install, test boot, promote, fail, retry, rollback, on 64 MiB slot files; a device with numbered slots (`slots.sh`, specs/016): slots by identity in a sysfs stand-in, a 32-bit zImage compressed with gzip, xz or lzo (a cut or wrong one refused), `CMDLINE_MAX`/`_WORDS`, `WRITE_MIN_SECTOR`, the same or an unknown slot, trial, accept, rollback, failed trial, read-back mismatch on both slots, all with nothing written where refused |
| `test/initramfs` | plain, stubs for mount/switch_root/reboot/USB servers | the init's roles, developer mode (never on by default, nothing listens without it), hooks, other board configs; the boot modules (loaded in the archive's order before any partition is looked for, a failure named and the boot going on, one already loaded counted, an archive for another release loading nothing, no archive: no step, nothing logged); in the deployments layout: the libraries are sourced, the root partition is looked up, no staged-image peek; the partitions in a sysfs stand-in by `glassine.system=`/`glassine.userdata=PARTUUID=` whatever their names (upper case compared in lower case), and never by the board's name when a key is given (an identity no partition has, a value that isn't `PARTUUID=<uuid>` or only a prefix of one, a key given twice, two partitions with the identity), whole words only, the identity read from a disk image's GPT when the uevent has none (and not taken when the entry's first block isn't the partition's start), by the board's name without a key and in the plain layout; a `glassine.deploy.once=` that isn't a deployment id or is given twice, dropped; an MBR disk image (identity from the uevent or the disk's table: found, none, two, not whole); a failed kernel trial with no slot roles reboots, a failed start that is no trial does not |
| `test/modules` | plain, Alpine's `linux-lts` of the container's architecture (CI: arm64 and x86-64), laid out as `modules/<release>/` | `build-boot-modules.sh` on a real kernel's tree: the list's drivers and file systems, every module after its `modules.dep` dependencies, btrfs's soft dependencies (`modules.softdep`) before it or built in, each module once and decompressed (ELF), nothing else in the archive, reproducible; `--list` and `--module`; an optional name the kernel lacks (absent), a required one (the build fails, named); a kernel with everything built in (an empty load list); a `kernel.manifest` naming another release and a tree without `modules.dep` (refused) |
| `test/deploy` | plain, fake mounts | the state library (key=value, atomic writes, format check), `glassine-deploy` commands and porcelain, the hibernation gate, the shutdown hook's rules (user shutdown, charger, battery threshold, failure exit) on a stub; the accept service's re-pin of the GlassineOS slot (`SLOT_PIN`: booted b with next a pins once after a healthy or accepted start; none when next is b already, booted a, unhealthy, a bare or trial boot, `SLOT_PIN` empty or a failing accept; a failing `set-active` logged), the accept service's rules (only the booted candidate, nothing on a start by request (`deploy-once`), uptime wait, crashed service, failing or timed-out health check); the account merge (kept users and groups, a taken gid, swapped system IDs, memberships, passwords by name, a lost system account, shadow owner and mode, subuid) and the owner remap (one pass, spaces, links, setuid); `packages` (added/removed world entries, raised/lowered/changed versions, a deployment not running); the clean-up after an accept and a switch (exactly current, previous, candidate, staged, the last failed one, the booted one and a mounted one stay, an overlay of a similar id does not protect another one, a cut delete finished by the next clean-up, nothing while current is not on userdata, a replaced staged deployment), `remove` (the refusals, the previous one asked for and its key cleared, the failed key, the hibernation gate, a cut delete), the replay's space check (exit 5, nothing staged; none with `--no-replay`); a PC's partitions by the command line's identities (a `deploy.conf` naming neither, a sysfs stand-in with a second disk's partition of the same name): read and written on the named one only, upper case compared in lower case; refused (list, select, `hibernate-invalidate`, remove: exit 1, nothing written; status goes on, the reason on stderr) with a key missing, given twice, only part of an identity, not `PARTUUID=`, an identity no partition or two carry, a key only as part of a word, and a `deploy.conf` name that is another partition than the key's; the same one through another path, and a name with no key, used; `init` not refused; the boot partition's lookup refuses a system identity two partitions carry |
| `test/root` | **privileged** (loop devices, mounts), own PID namespace (`unshare`) | real btrfs + ext4 + overlayfs: the locked root (read-only `/`, writable `/etc` `/var` `/usr/local` `/opt`, copy-up, whiteouts, rename-replace, base unchanged), modules, bare boot, persistence, the try counter, reset → switch → candidate → accept/failed, interrupted switch, stale marker, space check, the clean-up leaving a kept deployment mounted as a real overlay and `remove` taking it once unmounted, cut meta write, userdata mounted elsewhere; the hibernation step (no image, `noresume`, no guard, userdata mounted since, other kernel build, other deployment, every check passing → the resume write with the watchdog stopped, then cancel when the kernel returns); the hibernate step (`glassine-hibernate`: setup and its space check, the refusals, the guard as the initramfs reads it, the resume files, swap on/off, the watchdog stopped and restarted without the state lock, device hooks in order and a failing pre hook, `--reboot`, the loader's healthy mark written again after the resume of a session that had it, with the state lock released, the next boot not resuming into it, a refused hibernate, unwritable resume files, the board's `DEVICE_PART` mounted read-write); the machine ID (`gr_machine_id`: a base's copy replaced once, said, the base untouched, kept on the next boot, an ID of the device's own, a base without one, a copy carried from an older base still present, the bare boot, a failed write: said, the boot goes on); `gr_boot` with its fallbacks and a newer state format; the one-shot deployment request (`glassine.deploy.once=`: that deployment with no pick and no try, `state/deploy` byte for byte unchanged, the candidate's tries untouched, `deploy-once` recorded by the carry; dropped with a message and the ordinary pick for a deployment that isn't there, doesn't assemble (nothing marked failed) or is staged, on a kernel trial, without userdata); `gr_carry` and `glassine-deploy` working on the carried mounts; the shutdown switch in the running deployment after OpenRC-style unmounts, with a submount that must not be carried (nor home and Flatpak's data, and the person's `/home` bind is never taken for userdata's own mount); the power-off step (`gr_shutdown_ro`: userdata kept alive only by the overlay made read-only with a clean journal, the overlay's upper read-only after it, the system partition read-only with a mount of it still in the table, a file system that isn't mounted left unwritten); the person's storage (`gr_storage`: `home/` and `flatpak/` made on userdata `root:root 0755` and bound, writes landing on userdata, the deployment's own `/home` hidden and not moved, `/var/tmp` a shared bind of itself, the record in `/run/glassine/storage` and `status`'s keys, a bind that fails and a directory that can't be made: logged, the deployment's own directories, nothing written, the next boot binding both; a bare boot binding nothing); the initramfs's device data step (`gd_boot` on a real ext4 `DEVICE_PART`: no seed, a seed that verifies with a line not held, bound read-only with the firmware path, `firmware_class.path` on the command line, a damaged copy, a stray file, a journal that needs recovery, the partition's other files untouched); `receive` (wrong checksum, cut stream, two subvolumes, a name that exists, `.zst`, an incremental stream onto the received base, `--modules`), `bases`, `stage` (unknown base, bad name, a base without accounts) → switch with the account merge and the remapped owners → the candidate's root on the new base; `glassine` on a real locked root (the acknowledgement, a read-only command, `add` writable for its run only and landing in the upper, apk's exit code, a second change waiting for the lock, unlock/lock, called as `apk`, outside a deployment); the hibernate picture (stand-ins for the picture tool and the store): written before the device steps, removed once the kernel returns or the hibernate is cancelled, a tool that fails or hangs past its limit and `HIBERNATE_PICTURE=no` leave the hibernate going on with no override |
| `test/firststart` | **privileged** (loop devices, mounts) | `glassine-deploy init`: the refusals (not a mount point, tmpfs, a subvolume mount, a pool that is not empty, a second init) and the layout with and without the marker. The first start on a pool image made as an image builder does (160 MiB in a 320 MiB partition) and the bare boot made by the real `gr_boot`/`gr_carry`: a stock ext4 userdata the initramfs mounted, and a garbage one; the kernel recorded, the pool grown, userdata formatted (4096-byte blocks, no `orphan_file`, `USERDATA_RESERVE_KIB` left free), the first deployment (`kind=install`) the candidate, the marker gone, the reboot; the next boot boots the candidate and the accept makes it current. No marker: userdata byte for byte unchanged, nothing written. The marker on a deployment boot with nothing selected: refused. A power cut after each step (kernel, grow, format, stage, marker removed) and the next boot: from the top, no second format, a userdata file kept after a cut that left a candidate selected; a failing `mke2fs` (formatted again next time) and a stage cut before its switch. A PC's `deploy.conf` naming neither partition: refused without `glassine.userdata=` and with an identity two partitions carry (neither userdata touched), and with both keys the first start formats the one named while a second disk's userdata of the same name stays byte for byte the same. `stage` with no current: refused with a replay, `kind=install` with `--no-replay`, then `switch` |
| `test/replay` | **privileged** (loop devices, mounts) **and network** (Alpine's package repositories), real `apk` | `glassine-deploy stage` replaying the user's packages on a new base, with a real Alpine base, a btrfs system partition and an ext4 userdata: added and removed packages land in the new deployment's build layer and world, the running root is untouched, and the switch selects a candidate that has them; `--no-replay`; the offline replay from the cache; a package that no longer resolves (exit 7: nothing staged, the chroot mounts and the new deployment removed); `--without`, also for an entry the user changed (the base's entry and package stay); the packages' migrate lists (old deployment and new base) carried by the switch; a repository the user added; a version that would go down (exit 7, named) and `--accept-downgrades`; a replay staged from a deployment that is not the booted one (its read-only view: the cache must still be writable) |
| `test/update` | **privileged** and **network** (Alpine packages), Alpine 3.22 | `glassine-deploy update` (spec 014) between a publisher pool and a device pool on real btrfs send streams, a local HTTP server with ranges and a cut hook, a minisign key made on the spot: `--check` writes nothing; one delta; a chain of three; the full stream from off the chain; an interrupted download resumed by a range request; a tampered channel, an unknown key, a second key, another target; a tampered stream; a replayed older serial; a stream `receive` refuses and one that is not the base named; no room (exit 5); `--auto` waiting on battery and a metered network; the update lock (exit 6); the periodic job's setting (automatic, notify, off, unknown) and loop. Each failure leaves `state/deploy`, the bases and the deployments unchanged |
| `test/bootpart` | **privileged** (loop devices, FAT mounts) | the `uefi` hand-off: `lib/glassine-bootpart.sh` against the installer's golden bytes (both slots of its loader record read, `set.rec` and the set id made byte for byte, the board archive the installer's and the packer's), every write of the loader record judged by `loader_model.py` (a port of the loader's `record.rs` and `setrec.rs`): the other slot, seq + 1, unknown keys kept in order, the loader's own bytes; a slot not valid, holding a NUL, too large a record, a write cut (both tries, once), a byte that doesn't read back, a cut at any byte (the old record or the new, the same one the loader reads), a slot cut in its newlines (still the new record), no valid slot; `glassine-bootimg` with `HANDOFF=uefi` through install (the installer's set seeded, the initrd's parts and their order, refusals), reboot-test, the loader taking the request, accept, rollback, cancel, a trial that never started, retry, a set file that doesn't read back, a cut record write in install and in accept, a cut right after the record named the new default (the finishing boot completes it), leftovers removed, no record; the boot partition found on the system partition's disk; the healthy mark and the shutdown step (`glassine-deploy-accept` and `glassine-loader-mark` themselves, after the loader's own count write): the loader reads `unmarked=0` after a healthy accept, with and without a candidate, on a deploy-once and a finishing boot, with every other key kept; nothing on a bare boot, a kernel trial, a failed health check or a hand-off without a record; the mark cut (both tries, once), a byte that doesn't read back, a cut at any byte, the state lock held (busy), no record (none made); the rollback after the limit (`rollback --limit`: the record's default = the previous set and previous = the failed one by the loader's rules, the state swapped with the failed kernel listed, the notice, a candidate cancelled; nothing on a default or choice start, another running set, a state that disagrees, a second run; a cut record write both times and once, a byte that doesn't read back, a cut right after the record named the set completed by the next promote; the accept calling it only on the limit start of this boot's set); the shutdown step's one off for default, limit and choice, none for a trial, another set, a start already marked, a failed check, a bare boot, a count of 0, and its cut and mismatched writes; on a real FAT image: mounted only for the command, long lower-case names, too little room refused, the mark mounted and unmounted; `glassine-splash-store` on the FAT form (a directory, then the real FAT): `has-store` (none with another hand-off, no boot partition on the system partition's disk, a partition without FAT), `\glassine\splash\override.gspl` as the model's kind-1 header and as an image, checked by the loader's checks, a refused image (the old one kept), a `.new` left by a cut removed, a `.new` that doesn't read back (the old override kept), a cut after the `.new` and after the old one's removal (the old override, or none and the whole new `.new`), `--remove`; on the real FAT mounted only for the command, read back after a remount, and too little free space refused with nothing written; `glassine-splash-store override --picture` (a stand-in encoder): grey8 for P5, rgb888 for P6, `--compression fast`, no PNM, a missing file and a failing encoder refused with the old override kept |
| `test/bootarea` | **privileged** (loop devices, FAT mounts) | a FAT area behind a base layer (`HANDOFF=uefi` with `BOOT_OFFSET`) on an MBR disk in a file, with real partitions: `bootarea make` and `base` (refusals with nothing written: the default slot, the system and data partitions, a whole disk, `WRITE_MIN_SECTOR`, wrong identities, bad offsets, a set that doesn't fit, a record already there; nothing outside the area changed; FAT16; read-back failures; a killed run; the base image's first block last), the record and the sets judged by `loader_model.py`; then install with a device tree, reboot-test, accept, rollback, cancel, retry, `rollback --limit`, the healthy mark and the shutdown step, a start from the second partition, the room rule, an install cut after each of its writes, hibernation's refusal, the splash store. The recovery image (`test/bootarea/recovery.sh`): `bootarea make --recovery`; `recovery install` with refusals and nothing written (a wrong image of each kind, the second partition, a pending candidate, write or trial), a first installation and an update cut at each of its writes (whole and half-written) with the next run finishing it, read-back mismatches, no room, the previous set taken out and written back or said to be gone; kernel writers beside it; lost clusters freed where the room is short; `reboot recovery` and its refusals; the marks with a recovery there |
| `test/bootraw` | **privileged** (a loop device) | the raw form (`glassine-boot-raw`, the raw backend of `lib/glassine-bootpart.sh`), judged by `raw_model.py` (a port of the loader's `raw.rs`, `gspl.rs` checks and `record.rs`) and the loader's golden bytes (`golden/`: the 16 MiB table, a loader header): `init` writes the golden table in both copies and nothing else, refuses a valid table (either copy), a FAT boot sector (unless `--force`), below 16 MiB and an odd size; a backup that doesn't read back (the primary not written; over another table the old one in use) and a primary that doesn't (the backup in use); the primary damaged at every byte (the loader's reader) and at a sample (ours) is refused and the backup used, both damaged: no table; the loader region (the golden header, a larger and a smaller loader over it, the largest, too large or empty refused with nothing written, a byte that doesn't read back); the splash regions (format 2 read back, leave the screen only as the override, format 1, bad CRCs, a wrong length or layout and an image larger than its region refused with nothing written, `clear`); the loader record through `glassine-loader-mark` with `BOOT_FORM=raw` (healthy, shutdown, display-retry, `glassine-deploy-accept`; the Note Air's record under its parent, `default` and `started` empty: the mark, the shutdown step's one off on a baseline start with and without an image id, none when this boot runs a set either slot names or `started_why` isn't `default`; only the other slot written; a slot of zeros or cut over zeros written over; a NUL in the only slot, no table, an empty record region: nothing written; `BOOT_FORM=raw` with `HANDOFF=uefi` or unknown; a slot that doesn't read back both times and once; the device locked; found by GPT name, two of that name refused; no partition of that name or one of zeros: `glassine-deploy-accept` still accepts its candidate (exit 0) and says the mark failed, the shutdown step writes nothing); the loader update (`glassine-loader-update`: no table and no partition of that name: nothing written; `HANDOFF=uefi`, no `BOOT_FORM`, no files: nothing; an empty loader region: the splash and the loader written and read back; the same files: no block written; a different loader: the new one; a write that doesn't read back in the writer or after it: exit 1, the region emptied, no loader, then written again by the next run; a splash refused: nothing written; the device locked; from `glassine-deploy-accept`: after the mark, after a candidate's accept, never when the accept fails, the mark can't be written or a check fails); a cut at every byte of every write sequence (init over zeros and over another table, the loader over none, a larger and a smaller one, an image, the override's removal, the healthy mark's slot): the old item, none or the new one, and real cuts (the process killed inside a write) at the steps' edges equal to the replay; on a loop device: init, the loader, an image and the mark found by GPT name; `glassine-splash-store` (011 FR-003) on the raw form: `has-store` (a table with an `override` region; none: no table, no such region, a board with neither form), `override --leave` byte for byte the model's kind-1 header (its fields and CRC recomputed with zlib), an image, `--remove`, refused images (bad CRC, format 1, larger than the region; nothing written), usage, the device locked (`--wait 1`), a write that doesn't read back (no override, never a half one), `--leave`, an image and `--remove` cut at every byte (the old override, none or the new) and killed at the steps' edges, and on the loop device found by GPT name |
| `test/blocklist` | **privileged** (loop devices, mounts) | the block-list hand-off's library on real ext4: `FIEMAP` and the extent checks, the record, the raw read-back, the ash record helpers on a slot, a simulated bootloader reader written from `docs/blocklist.md`, and `glassine-bootimg` with `HANDOFF=blocklist` through install, reboot-test, trial, accept, cancel, retry and rollback, cut and failed writes included; userdata by `glassine.userdata=PARTUUID=` with no device given (its blocks read there; an identity no partition carries or a key twice: no device, no-boot, the reason logged) |
| `test/seed` | **privileged**, a directory per partition (`GLASSINE_SEED_FAKE`), one real vfat image on a loop device | `glassine-device-seed` and the list and manifest formats: no list, an empty list, no `DEVICE_PART`, invalid lists (a source on `DEVICE_PART`, bad names, a name twice), a newer format; the first seed, its manifest, the firmware path without a newline (not with `firmware_class.path` on the command line); later boots read nothing; a damaged copy, a source gone, a changed source and `refresh` (now and at the next boot), a grown and a shorter list, split images by their program headers (synthetic ELF32 and ELF64 `.mdt` files: the hash segment, a segment with no file bytes and one inside the `.mdt` need no part, parts the headers don't need not copied, a needed part missing, a `.mdt` that isn't ELF, no `.mdt`, fewer parts on a refresh, a damaged seed `.mdt`), an upper-case 8.3 split image on a real vfat source, a name the kernel's firmware provides; writes cut off before and after the manifest's rename (the cut refresh done again), a failed write, a refused read-write mount, no manifest, a stray file, a journal replay, a bad waveform, `blkid` output of busybox and util-linux, an unknown file system |
| `test/devmode` | plain, stubs for the network, the address server, the SSH server and `ssh-keygen`, a configfs stand-in | `glassine-devmode`: nothing without `glassine.devmode=usb` (no call, no folder, nothing said), a bare boot and a plain boot (no folder, said), no `DEVMODE_ADDR`; the developer folder `root:root 0700` (a looser mode fixed), the host key made once, the NCM gadget on the first UDC, NetworkManager told to leave its interface alone, the address and the developer range on that interface, the SSH server's configuration (one listen address, the folder's keys, no passwords), status, a second start, stop, no developer range, `DEVMODE_NETDEV`, a UDC that appears while start waits, no UDC after the wait; `wifi.sh`: the Wi-Fi switch and allowing a computer, with a real OpenSSH server and client and a stand-in `nmcli` |
| `test/reboot` | plain, stubs for busybox's reboot, poweroff and halt, init's reboot, `glassine-reboot` and `glassine-loader-mark` | `reboot`, `glassine-reboot-clean` and the `glassine-reboot-reason` service (reasons, loader requests, refusals, a refused recovery that must not reach the bootloader's reason, a reboot that doesn't start); the shutdown record (`next=`): `reboot`, `poweroff` (also `-f`) and `halt` write it only when none is there, the directory made, a `/run/glassine` that can't be written changes nothing; `glassine-reboot-clean` writes its reason over one that is there, none when it refuses, removes it when the reboot (or the forced `glassine-reboot`) doesn't start; the cold shutdown step (`glassine-mount-ro`'s `keep_screen`): `glassine-splash-store override --leave --wait 5` only with `screen-keep`, never during a soft restart, nothing without the tool, a failing tool and one that hangs (ended by the timeout) never stop the step |
| `test/slot` | plain (a disk image, sgdisk as an independent writer and checker) | `glassine-slot`: status and the next-boot rule (with ABL's first-boot default when no slot is active), set-active / mark-successful / reset-tries bits (checked with sgdisk), only the two attribute words change, no write when nothing changes, the refusals (no booted slot, no boot_a/boot_b, copies differing beyond the attributes (entries or headers), both copies broken, set-active where ABL's set_active would also swap type GUIDs or refuse the slot), cut writes after each step and the re-run, a broken or zeroed primary/backup rebuilt from the other (refused with no room for the rebuilt primary's entries), a 64-entry table whose rebuilt backup array goes where ABL keeps it (16 KiB before the last LBA) and stays valid after ABL's attribute write (modelled in `test/slot/gpt.py`), read-back mismatch, busy; the plain build (what `make` installs) without the test hooks |
| `test/restart` | **privileged** (loop devices, mounts), Alpine 3.24, own PID and mount namespace per soft start (`unshare -mpf`) | the soft restart (spec 013) on real btrfs + ext4 + overlayfs: the kept assembly (`gr_keep`, nothing of the developer hooks, a cut copy without `.complete`); a cold and a soft start of the same state leave the same `state/deploy` byte for byte, the same mounts and runtime keys (SC-002, SC-004; candidate, current, previous, failed candidate, a deployment by request); userdata's mount count unchanged (FR-023); every rule of `restart --check` and its reason word, the switch prediction (battery, space → exit 5), `status`'s keys; the refusals before anything stops (exits 2, 1, 8, 6, 9) and the fallback when PID 1 doesn't begin; `--restart` on `select`; the hibernate step refusing during a restart (SC-007); the accept's healthy record and its wait from the session's start; the kept `soft` as PID 1 of a namespace reaching the incoming init (SC-003, the golden loader record unchanged), cut at every step → cold with no try used (SC-006), a process in uninterruptible sleep (a frozen file system) and a mount that doesn't unmount → cold (SC-005), the pick's fallbacks (FR-014). Test hooks in `test.conf` beside `soft`: `GLASSINE_SOFT_REBOOT`, `_STAGE`, `_INIT`, `_CMDLINE`, `_CUT`, `_KMSG`, `_KEEP_RW`; the shutdown record `next=restart` written by a cold and a soft restart (before PID 1 is signalled) and never by a refused one, and neither it nor the shell's `screen-keep` carried into the incoming session |
| `test/identity` | plain (disk images, sfdisk and sgdisk; sysfs and `/dev` stand-ins) | `PARTUUID=` lookup, MBR and GPT, from the uevent or the disk's table; refusals (none, two, not whole, a GPT disk's protective entry); deploy.conf's `SYSTEM_DEV`/`USERDATA_DEV` by identity; `DEVICE_PART`; `BOOT_PART` refusing one; the `WRITE_MIN_SECTOR` check |

`test/root` also runs on a device (for its kernel's btrfs, ext4 and overlayfs): the
same `inner.sh` in an Alpine chroot with this repository at `/p` (the chroot
directory bind-mounted onto itself, so `unshare --mount-proc` can make it private). It runs itself in a
new PID namespace, because the hibernate checks stop and restart the watchdog daemon
they find by name, and outside one they would find the device's real one.

CI (`.github/workflows/test.yml`) runs them, all but `test/bootraw` and `test/features` (`test/root`, `test/firststart`, `test/replay`, `test/blocklist`, `test/bootpart`, `test/bootarea`, `test/seed` and `test/restart` need a privileged Docker, `test/replay` also the network) and also builds the initramfs twice and
compares the two (reproducible), on arm64 and on x86-64, and runs `test/modules` on both.

`test/qemu/armv7.sh OUTDIR` (not in `make check`; needs a buildx builder for `linux/arm/v7`,
no privileges, no loop devices) runs the lifecycle of a device with numbered slots
([016](../specs/016-numbered-boot-slots/spec.md)) on an emulated 32-bit ARM machine: the
initramfs built as armv7, Alpine's `linux-virt` and `linux-lts` zImages, an MBR disk with
the partitions found by `PARTUUID=`, and `glassine-bootimg` in the guest. The script stands
in for the bootloader (slot 1, or slot 2 once after the reason `recovery`). Nine boots:
install and trial, accept, a trial whose start disk panics, one that fails in the initramfs
and restarts, an unhealthy one; each ends on the last good kernel. The drivers are boot
modules appended to the start disks (the device's kernel has them built in). It shows
nothing about the device's bootloader (the one-time start is **not yet shown on hardware**),
storage, watchdogs or restart reason.

`test/qemu/armv7-loader.sh OUTDIR` (not in `make check`; an hour or more, emulated) runs
the whole chain of a device behind a base layer
([boot-partition.md](boot-partition.md#a-fat-area-behind-a-base-layer)) on the same disk:
the base layer (U-Boot), the GlassineOS loader and Alpine's armv7 kernels. It needs three
files from outside this repository, named by `UBOOT`, `LOADER` and `PACK` (see the head of
the script), and says it was skipped (exit 77) without them. The driver stands in for the
maker's bootloader and, by killing QEMU after a limit, for a watchdog. It goes from a first
start the old way over `bootarea make` and `base` to an accepted update, trials that fail
in four ways, a default set damaged or hanging, neither set starting, and power cuts in
install, the trial request and accept (at every write of the loader's files, and at random
moments). Its step `g` covers the recovery with a stand-in image (a kernel and a memory image
that says so and restarts): there from `bootarea make`, started once by `reboot recovery`,
started when both sets are damaged, updated, and the update cut at each of its writes, each time
followed by a start of the recovery the record names and a run that finishes the update. Steps
can be named (`armv7-loader.sh OUTDIR g`): `c` to `f` run `a` and `b` first, `g` alone starts
from the new disk. After every start, everything outside the boot area and the system and data
partitions is compared. A cut is a killed QEMU: what the guest had written has reached the
disk, so it says nothing about a disk's own write cache or a torn sector. It shows nothing
about the maker's bootloader, the reader's storage, watchdog or suspend, and the loader's
menu and splash.

`test/qemu/test.sh` (not in `make check`: about 45 minutes, emulated) boots the real
initramfs and a real OpenRC system in QEMU (arm64, Alpine's virt kernel) from a GPT disk
with a btrfs system partition, an ext4 userdata, an empty ext4 `devdata` (the board's
`DEVICE_PART`) and two source partitions (ext4 `srcext`, vfat `srcvfat`), through twelve
boots:

1. d1 boots. Checks: `/run/glassine/booted` and the moved mounts survive OpenRC, `/` is
   read-only, `/etc` and `/var` are writable, the modules subvolume is bound, the state
   lock is free. Then a reset, a change after it, `--user-shutdown`, `poweroff`: the
   switch runs in the shutdown runlevel.
2. The reset boots as the candidate (1 try left), the migrate list is carried
   (including the change made after the reset), other files aren't; the
   `glassine-deploy-accept` service accepts it after 40 s with its health check
   passing; `glassine-hibernate setup` + `check` + `now`.
3. The initramfs resumes the image (memory state kept, the guard removed); hibernate
   again.
4. With `glassine.noresume`: the image is cancelled, the initramfs logs why, the
   accepted deployment boots fresh, and the accept service leaves it alone. Then a
   full reset and a user shutdown.
5. The full reset boots as the candidate: nothing carried, the same home and Flatpak
   data. `flatpak/` on userdata is then replaced by a file.
6. The storage step can't make `flatpak/`: logged, `status` says `flatpak=failed`, the
   deployment's own `/var/lib/flatpak`, the file untouched, home still bound. A
   device-data list from here on, in the deployment's upper directory (boots 1–6 have
   none: no device-data step in the log, `DEVICE_PART` reads as built).
7. The initramfs finds no seed; the seed service fills it: a split image, a rename into
   a directory, the waveform, a vfat source; complete, bound read-only, the firmware
   path without a newline; `glassine-hibernate` refuses while `DEVICE_PART` is mounted
   read-write. A copy is damaged.
8. The initramfs binds nothing; the service copies it again. A changed source is left
   out until `refresh --now`; a source gone keeps the seed's copy. A grown list's fill is
   cut off (sysrq power off) right after the manifest's rename.
9. Complete with the grown list after the cut. A shorter list, a name the kernel's
   firmware provides, a split image missing a part its program headers need, a source on `DEVICE_PART`: none changes
   the manifest. A refresh is cut off before the manifest's rename.
10. The initramfs binds nothing; the cut refresh is done again at boot: complete, the
    new bytes, no temp file. A developer key goes into `devmode/`.
11. With `glassine.devmode=usb` (a dummy interface stands in for the USB gadget): the
    developer folder `root:root 0700` with its host key, the address server, SSH
    listening only on `DEVMODE_ADDR`, a login with the key, refused with another key and
    with a password. A reset and a user shutdown.
12. With `glassine.devmode=usb`: the reset's deployment, the same host key, the login.

Boots 1–10 have no `glassine.devmode`: no SSH server, no address server, no developer
folder.

After every device-data boot the source partitions read as the test left them.

Every boot of a deployment checks the person's storage: `home/` and `flatpak/` bound
from userdata, `/var/tmp` shared, d1's own `/home` (in its build layer) hidden and
reported by `status`, the files written on d1 still there after the reset.

After boots 1 and 4, which power off, both file systems are checked as the next boot
finds them (`btrfs check --readonly`; userdata's journal needs no replay and
`e2fsck -fn` passes).

The initramfs is followed by the virt kernel's boot modules (`build-boot-modules.sh`: the
default list, plus vfat and dummy for the device-data source and the developer-mode
stand-in), as a kernel set carries them, and the agent in the base (`test/qemu/agent.sh`) drives each stage. The
virt kernel has no watchdog driver, so the watchdog stop around the resume is covered by
`test/root` only.

`test/qemu/test.sh --base FULL.btrfs.zst [--base2 DELTA.btrfs.zst] [--base2-file PATH]`
boots an outside base instead, as an image builder makes it (GlassineOS/images runs it
as its acceptance test). The harness keeps its kernel, modules (a `modules/<release>`
subvolume) and initramfs (the deployments board configuration). The base is received
with `btrfs receive` into `bases/` (read-only, with a received UUID, as on a device)
and never changed. What the test adds goes into the first deployment's own build layer
(`build-base.sh`): the agent (`agent-base.sh`, as `/usr/local/sbin/qtest-agent`), its
OpenRC service and runlevel link, two health checks, the base's `deploy.conf` with the
test disk's devices and `ACCEPT_AFTER=40`, a guard that keeps `bluetooth` from starting
(the virt kernel has no Bluetooth, and a crashed service would block every accept), a
pass in place of the base's health checks of its graphical session (`*desktop*`: no
panel in the VM), and a migrate list naming all of these, so each switch carries them into the next
deployment like any other setting. The guest runs the base's own `glassine-deploy` and
has QEMU user networking for the live package. Boots, each followed by a read-only
check of both file systems from the host (`btrfs check`, `e2fsck -fn`, ext4
`needs_recovery`):

1. d1 (the candidate, no current yet) comes up: booted, `/` the read-only overlay of
   its build layer and base, the machine id filled in, every enabled service of
   sysinit, boot and default started and none crashed; the boot-success step accepts
   it. `apk add tree` live through the base's wrapper, and `packages` names it; a file
   of the base's migrate list and an account changed; the delta received; `stage`
   replays the package; a user shutdown switches.
2. The staged deployment boots as the candidate on the second base: the second base's
   file, the migrate list, the machine id and the account carried, the package
   replayed; accepted; `rollback`.
3. d1 again, with its own state; accepted; `reset`; a user shutdown.
4. The reset: the migrate list kept, the package gone; accepted; another `reset`,
   marked to fail its health check.
5. and 6. That candidate is not accepted (its two tries).
7. The reset boots as current again, the candidate is marked failed.

A boot that does not power off within `QTEST_BOOT_TIMEOUT` fails, and the run stops
after the first boot with a failed check (`--keep-going` goes on). Hibernation needs
this repository's code in the base, so it stays on the default path.

`test/qemu/x86_64.sh` (not in `make check`; CI's `qemu-x86_64` job, a few minutes with
KVM, about five without) starts the initramfs as a PC does: `qemu-system-x86_64 -M q35`
under OVMF with `-kernel/-initrd`, so the firmware runs Alpine's `linux-lts` EFI stub. Its
disk and file system drivers are all modules. The initramfs is `build-initramfs.sh`'s
(a deployments board) followed by the kernel's boot modules, made from its
`modules/<release>/` tree. The disk is GPT: a btrfs `system` (a small base, the kernel's
modules subvolume, `state/`) and an ext4 `userdata` (deployment `d1`); the base's
`/sbin/init` is a check script (`test/qemu/x86_64-init.sh`). Six boots, each started
by UEFI firmware (`efi: EFI v`) and powering off by itself:

1. virtio-blk: every boot module loaded; btrfs, ext4, overlay and `virtio_blk` loaded;
   btrfs's checksum soft dependency there; the system partition and userdata mounted
   under `/run/glassine/`, `/` the deployment's read-only overlay, `d1` booted, the
   modules subvolume bound on `/lib/modules/<release>`.
2. The same disk on NVMe (`nvme` loaded).
3. The initramfs without the boot modules: no boot-modules step, the system partition
   not found, the default boot fails and powers off.
4. The disk as a PC install makes it: the partitions renamed (`pc-system`, `pc-data`,
   not the board's names), the command line naming them by their GPT identities
   (`glassine.system=PARTUUID=`, `glassine.userdata=PARTUUID=`): found by the identity
   (read from the GPT: the 6.12 kernel's uevent has no `PARTUUID=`), `d1` booted as in boot 1.
5. The same with `glassine.deploy.once=d2`: `d2` boots this once, `deploy-once` says
   so, `state/deploy` still has `d1` current and no candidate.
6. The first partition named `system` again and the key naming an identity no
   partition has: not found, the partition with the board's name not taken, the
   default boot fails and powers off.

## Proven where

| Behaviour | Host test | Hardware |
|---|---|---|
| plain layout boot, roles, developer mode | ✅ (stubs) | ✅ the daily boot today |
| deployments: state, pick, fallbacks, locked root, reset/switch/accept | ✅ real file systems; ✅ QEMU | not yet |
| the person's storage (home and Flatpak on userdata, `/var/tmp` shared, failures) across a reset and a full reset | ✅ real file systems; ✅ QEMU | not yet |
| device data: the list, the seed, the initramfs step, the seed service, cut writes, the clashes with the kernel's firmware | ✅ plain directories (test/seed); ✅ real ext4 (test/root, test/bootimg); ✅ QEMU | not yet |
| developer access in the booted system (SSH with the folder's keys only, on `DEVMODE_ADDR` only) | ✅ stubs (test/devmode); ✅ QEMU, a dummy interface for the USB gadget | not yet (the USB gadget itself) |
| developer access switched on over USB or Wi-Fi, a computer allowed on the device (specs/017) | ✅ stubs, and a real SSH server and client on loopback (test/devmode); ⬜ on a device |
| the kernel loading firmware from the seed in the same boot | no: the virt kernel has no firmware test driver; QEMU checks only the parameter's value | not yet |
| the boot-success service accepting a healthy candidate | ✅ stubs (test/deploy); ✅ QEMU | not yet |
| initramfs end to end in the deployments layout (mounts moved, `switch_root`, OpenRC start) | ✅ QEMU (2026-10-29) | not yet |
| hibernation decision + cancel | ✅ real devices; ✅ QEMU (`noresume`) | not yet |
| the hibernate step (guard, resume files, swap, watchdog) | ✅ real ext4, stubbed swapon and `/sys/power`; ✅ QEMU (a real hibernate and resume) | not yet |
| a real resume through the initramfs (the kernel reads the image) | ✅ QEMU (2026-10-29) | not yet; the kernel's own `test_resume` passed on the Note Air (2026-10-27) |
| OpenRC: keeps the pre-mounted `/run`; the shutdown runlevel runs the switch, then leaves userdata and the system partition read-only (clean at the next boot); the lock survives `localmount` and `root` | ✅ QEMU, with the base's `bind,ro` fstab line ([boot.md](boot.md#deployments-layout)) | not yet |
| the watchdog stop around the resume | ✅ order only (test/root) | not yet |
| the initramfs's extra tools run on arm64 | ✅ (arm64 container, QEMU) | not yet |
| the initramfs on x86-64 (UEFI, a distribution kernel with its drivers as modules: the boot modules, virtio and NVMe) | ✅ QEMU under OVMF (2026-11-16, TCG) | not yet (no real PC) |
| the partitions by their identities on the command line, and the one-shot deployment request | ✅ stubs (test/initramfs); ✅ real file systems (test/root); ✅ QEMU under OVMF, partitions not named as the board says | not yet (no real PC) |
| `glassine-slot` (GPT slot attributes, both copies) | ✅ disk images, sgdisk-checked (test/slot) | not yet |
| soft restart: the decision, the refusals, the soft start's steps and its cold turns | ✅ real file systems, the soft start as PID 1 of a namespace (test/restart) | not yet |
| soft restart: busybox init's shutdown and `::restart:` action on the hand-over's signal (`SIGQUIT` alone, and the `SIGHUP` retry for an inittab changed after init's start) | ✅ busybox init as PID 1 of a namespace (test/restart) | not yet |
| soft restart: OpenRC's `shutdown` runlevel during it, the watchdog fed throughout, the time it takes (SC-001, SC-008) | no | not yet |
| the device kernel (mainline 7.3, SDM636) | no: the host kernel, Alpine's virt kernel 6.12 in QEMU | not yet |

What the host can't prove: the device kernel's overlayfs, btrfs and hibernation
behaviour, timing under the hardware watchdog (and the SoC's 31 s limit), and the
device's own init scripts (the image's services, the kit).
