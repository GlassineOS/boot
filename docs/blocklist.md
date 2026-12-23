# Block-list hand-off: a cold boot of a kernel file

Status: **design ([hub#54](https://github.com/GlassineOS/hub/issues/54), changed
2026-12-05 to a trial the loader requests), being built
([hub#56](https://github.com/GlassineOS/hub/issues/56),
[specs/005](../specs/005-blocklist-handoff/spec.md)); nothing has run on a device.** Where
the spec decides differently, the spec holds until each phase brings this page in line. It is the `HANDOFF=blocklist` row of
[kernel-artifacts.md](kernel-artifacts.md#kernel-records-trials-and-hand-off), for the
Note Air ([hub#53](https://github.com/GlassineOS/hub/issues/53)). The records, the trial
and accept are that page's; this page adds only how the bootloader gets the candidate's
image, and what each command does for it. The bootloader side is checked for feasibility
first ([hub#55](https://github.com/GlassineOS/hub/issues/55)); nothing is flashed before
this page is merged.

## The idea

Linux writes the candidate's packed boot image as an immutable file on userdata, and
writes the file's storage blocks and its checksum into a small **record** near the end
of the default slot. It also names the candidate as the **trial** in the loader's record
on the boot partition ([handback.md](handback.md)). `reboot-test` asks for the trial with
one request in that record and reboots normally. At that start the loader answers its
parent bootloader with `boot=set:<image id>` and the checksum; the bootloader reads the
block-list record, reads the blocks, checks them against the answer and boots the image
as if it came from the default slot. Without the request, or when any check fails, it
boots the default slot as it does today.

The bootloader starts the loader on every normal start, so no reboot reason of the
firmware takes part, and the same record carries the loader's own count and fallbacks.

Nothing the bootloader does in this path writes storage. The only writes are Linux's:
the file (through ext4), the record (4 KiB at a fixed place), the loader's trial keys and
request (its record slots, by the writer of [boot-partition.md](boot-partition.md#the-running-systems-writer))
and, on accept, the default slot (as `bootpart-test` writes it today). The loader writes
its own record slots, as at every start.

## Where the image file lives

**userdata** (decided 2026-11-07, hub#54): `<USERDATA_PREFIX>/kernel/<id>.img`, where
`<id>` is the image id (`glassine.img=`). This holds what the bootloader reads, the
candidate and a failed candidate kept for `retry`: the bootloader can't read btrfs, and
the system partition's blocks aren't stable.

An image that can go back into the default slot (`current_img`, `previous_img`,
`writing`, the seeded first image) stays in `state/bootimg/<id>.img` on the system
partition, as on other boards. The bootloader never reads those, a format of userdata
can't touch them, and `rollback` and `repair` need neither userdata nor a pack.
`state/bootimg/<id>.manifest` stays where kernel-artifacts.md puts it.

Why userdata (ext4) and not the system partition (btrfs):

- ext4 doesn't move a file's data blocks while the file exists, unless something asks it
  to. Online defrag (`EXT4_IOC_MOVE_EXT`) needs the file open for reading and writing
  (`fs/ext4/ioctl.c`, `linux@d476aaa`), and the VFS refuses to open an immutable file
  for writing. `resize2fs` and `e2fsck` are caught below.
- btrfs maps a file through its chunk tree, and a balance relocates chunks, no-COW
  files included. Nothing in btrfs guarantees that a file keeps its physical blocks.
- There's a precedent: the hibernate image is already read from userdata's raw blocks
  ([boot.md](boot.md#hibernation)).

The file is allocated (`fallocate`, which keeps it in few extents) and then written in
full. An extent left unwritten reads as zeros through ext4 but as old data on the raw
device, as with the swap file (`sbin/glassine-hibernate`). Then it is made immutable.
Its blocks are listed with `FIEMAP`, and the writer refuses any extent flagged
`UNWRITTEN`, `UNKNOWN`, `DELALLOC`, `ENCODED`, `DATA_ENCRYPTED`, `NOT_ALIGNED`,
`DATA_INLINE`, `DATA_TAIL` or `SHARED`. It also refuses a file system whose block size
isn't 4096, a userdata mounted with `data=journal` (data could still be in the journal),
a directory with encryption set, and more extents than the record holds. It doesn't
retry that last case: the same bytes would end up as fragmented.

**What can still break the file, and what happens then.** Every one of these ends in a
checksum mismatch and a boot of the default slot. None of them can make the bootloader
read outside the partition the record names (Linux only ever names `USERDATA_PART`), or
boot a damaged image:

| Event | Effect |
|---|---|
| Android's Format Data, or a `mke2fs` of userdata | the file is gone; its blocks hold other data |
| Android full-disk encryption turned on | the blocks become ciphertext. On this device that also erases or locks `/home` (the Note Air page on docs.glassine.org, "Storage, slots and data"), so it isn't a supported state anyway |
| `resize2fs` shrinking userdata (from Android, a recovery or a host) | blocks may move |
| `e2fsck` cloning blocks that two files claim (the initramfs runs `e2fsck -p` on every boot, and Android runs its own) | that file's blocks change |
| someone with root runs `chattr -i` and rewrites or deletes it | anything |

`glassine-bootimg reboot-test` reads the image back through the raw device (below)
before it writes the request, so all of these are caught before the reboot, as long
as they happen before `reboot-test`. After it, the shutdown still writes userdata, but
not this file: its blocks are allocated and the file is immutable. On Android, the
immutable flag also keeps apps and the media scanner from deleting it.

Android's encryption (hub#54's question): this device's Android uses full-disk
encryption, which is turned off (2026-06-08,
[Dead ends](https://docs.glassine.org/dead-ends/#decrypting-stock-androids-data-from-recovery-or-another-os)).
If it were turned on, the case is the table's second row: the bootloader reads
ciphertext, the checksum fails, and the default slot boots.

## The record

**Where:** 4096 bytes at offset `size - 65536` of the default slot, where `size` is the
partition's real size (`blockdev --getsize64`) and the default slot is board key
`BLOCKLIST_RECORD_PART` (on the Note Air, the 64 MiB default slot). The 60 KiB after the
record stay untouched: Android verified boot keeps its footer at the very end of a partition, and
the record must not be confused with it or overwrite it. The bootloader already opens
this partition on every boot. A header v0 image ends where its sizes say it does, so
nothing should read past the image; #55 checks that this bootloader doesn't. Every
image these boards boot ends before the record: the packer's limit is
`PART_SIZE - 65536`, where `PART_SIZE` is board.conf's constant, and `install` checks
that the real partition is at least that big.

Alternatives considered, and why not:

| Place | Why not |
|---|---|
| `misc` beyond Android's 64 KiB | Android and the bootloader keep the boot control block there (the stale recovery request in the Note Air page on docs.glassine.org, "Undoing each step"), and how the vendor's Android uses the rest isn't documented |
| userdata's last 16 KiB (outside the ext4 file system) | the room Android's encryption footer needs, and Android's to write |
| a new GPT partition | a partition-table change, on a layout that isn't final yet |
| a file on userdata | the bootloader would need a block list to find the block list |
| a region of the raw `glassine-boot` partition | **open, the person decides.** It would take the record out of the default slot, so no writer ever has to guard the default image's bytes (the RAM copy and the before-and-after check below), and the bootloader already reads that partition through its region table. It needs a new region in a table that devices already carry (a table change in the loader, the writer and the installer), and the record would then sit apart from the slot it describes. Not chosen: the check below makes the risk small, and the table change touches every installed device |

Writing inside the default slot on every `install` and `cancel` is the cost of this
choice. The writer limits the risk:
- It writes only those 4096 bytes, at that offset.
- Before the first write, it parses the default slot's header and works out where the
  default image ends (header, then kernel and ramdisk, each padded to the page size).
  If the image reaches the record area, it refuses.
- It keeps a copy of the default image's bytes in RAM (`/run`), compares their sha256
  after the write, and writes the copy back on a mismatch.
- It never reads or writes the whole partition. Today's promote saves the whole default
  slot as `prev.img` (`sbin/glassine-bootimg`, `head -c $bsz`). With a record inside the
  slot, writing that copy back would bring back a stale record, so with this hand-off
  only the image's bytes are saved.

**Format 1** (binary, little-endian, so the bootloader's parser stays small):

| Offset | Size | Field |
|---|---|---|
| 0 | 8 | magic `GLBLKLST` |
| 8 | 4 | `format` = 1 |
| 12 | 4 | `extent_count`, 1 to 248 |
| 16 | 16 | image id, the `glassine.img=` value (16 ASCII hex digits) |
| 32 | 32 | partition name, ASCII, NUL-padded (`userdata`) |
| 64 | 8 | `image_size` in bytes, a multiple of 4096 (packed images always are) |
| 72 | 32 | sha256 of the image |
| 104 | 24 | zero |
| 128 | 16 each | extents: `first_block` (u64), `block_count` (u64), in 4096-byte blocks from the start of the partition |

Block size and page size are fixed at 4096 in format 1, and Linux refuses anything
else. The record has no checksum of its own. A torn or wrong record can only make the
bootloader read blocks inside the named partition, and the image's sha256 rejects
those. A record of all zeros is "no record". It is keyed on the image id, not the
release, because a new device tree or initramfs for the same release is a candidate
with its own id ([kernel-artifacts.md](kernel-artifacts.md)).

**The bootloader accepts a record only if** the magic and `format` match, bytes 104 to
127 are zero, `1 ≤ extent_count ≤ 248`, every extent lies inside the named partition
(checked without overflow), the extents add up to exactly `image_size / 4096` blocks,
and `image_size` is at most the boot partition's real size (from the partition table)
minus 65536. The bootloader doesn't know board.conf. Its limit is never the smaller
one, because the real size is at least `PART_SIZE`. It checks the partition name only
if there is room (optional, below): without that check, a wrong name can make it read
another partition, but never write one, and the sha256 still rejects what it reads.

## How the answer names the record

The loader's answer ([handback.md](handback.md#the-answer)) is `boot=set:<id>` with
`set_rec=<hex>`. On this hand-off:

- `<id>` is the image id: the record's bytes 16 to 31, the 16 lower-case hex digits of
  `glassine.img=`.
- `set_rec` is the sha256 of the image as 64 lower-case hex digits: the record's bytes 72
  to 103 written as hex. It is never empty here: `install` writes it into the loader
  record's `trial_rec` before anything can ask for the trial, and `reboot-test` refuses
  a loader record whose `trial_rec` is anything else.
- So the bootloader can check that the record it found is the one the loader meant, by
  the id and by the checksum, before it reads a block. A record for another image (an
  older candidate, a stale record) or an answer with an empty or different `set_rec`
  boots the default slot.

The record's format is not changed by this: format 1 stays as it is.

## The trial

**Key: the loader's trial request.** `install` names the candidate in the loader record
on the boot partition: `trial=<id>`, `trial_rec=<sha256 of the image>`
([boot-partition.md](boot-partition.md#keys)). `reboot-test` writes `request=trial`
last, alone, and reboots with a plain reboot. At the next start the loader reads a
record with both slots valid, writes it with `request` empty and `started=<id>`,
`started_why=request` (durable, before it answers), and answers
`boot=set:<id>` with `set_rec=<trial_rec>`. The bootloader boots what the answer names or
its baseline, the default slot.

**The tries.** A trial has one try: the one start that took the request. The loader does
not count that start in `unmarked`, so a trial that fails never moves the loader toward
its limit; the start after it is counted as any start is, and takes the default slot
(the loader's default set is empty under a parent, so its answer is `baseline`). A
healthy boot of the trial writes the healthy mark like any start
([boot-partition.md](boot-partition.md#keys)). The loader's count and fallback
(`unmarked`, the limit, the previous set or the recovery) apply to every start without
a request, as ever.

**Why it's entered once.** The loader clears the request in its own durable write
**before** it answers. A hang inside the trial, a watchdog bite, a panic (`panic=5`), a
long press or a power loss finds no request at the next start and boots the default
slot. `reboot-test` refuses while a trial is running, so the request can't be set again
from inside one.

**What the loader doesn't consult.** The record's `parent_sets` (`no`: no "Previous
kernel" in the start menu) is the board's statement about the loader's `previous` set,
which this hand-off leaves empty: the previous kernel's blocks are not held anywhere the
bootloader reads, so it comes back only by `rollback`, which writes the default slot. A
trial answer does not depend on it, and a board keeps `LOADER_PARENT_SETS=no`.

**Which role the image boots in:** the default role, as from the default slot (on the
Note Air, `skip_initramfs` is appended as on a normal boot). The initramfs knows a trial
from `glassine.img=` = `candidate_img` (kernel-artifacts.md, "A kernel trial"). Nothing
in the initramfs changes for this hand-off.

**What a failure looks like:**

| What fails | Next boot |
|---|---|
| no request, or the loader can't take it (one slot valid, no valid loader in its region) | as today: the count decides; `reboot-test` checks both before it reboots, and a request the loader left stays in the record until `cancel` or the next writer clears it |
| the block-list record is missing or rejected (id, `set_rec`, extents, a block that can't be read, the sha256) | the default slot, in this same boot |
| the candidate panics | a reset, then the default slot (the request is gone) |
| the candidate hangs, with the watchdog armed | the watchdog resets, then the default slot |
| the candidate hangs before anything arms the watchdog | **a long press**, then the default slot (below) |
| the candidate boots but fails its health check, or ends before it | the default slot at the next boot |
| the shutdown after `reboot-test` is cut (a hang and a long press, a power loss) | the request is in the record already, so the next start is the trial, not a failure |

In every row, the next boot is the previous kernel, and `state/kernel` marks the
candidate failed. A trial that reached the initramfs leaves `tries=0`. One that didn't
leaves `tries=1`: either the loader or the bootloader rejected the request or the
record, or the kernel died before the initramfs. That's what kernel-artifacts.md's
generic `requested` key is for. `reboot-test` sets it. At the next boot,
`glassine-bootimg-promote` finds it set, with `tries=1` and a boot that isn't the
candidate's. It runs the record and read-back checks again, and marks the candidate
failed with reason `handoff` if they fail, or `no-boot` if they pass or can't run (no
`python3`, userdata not mounted, the partition can't be read). `no-boot` means the
kernel died before the initramfs, or the loader never took the request: `status` says
both and offers `retry`. Then it clears `requested`, and the failure clears the block-list
record and the loader's trial (below). If the bootloader passes `glassine.handoff_err=`
(optional, below), that decides it instead.

**Open: a hang before the watchdog is armed.** The Note Air page says a hang with no
armed watchdog needs a long press
(the Note Air page on docs.glassine.org, "Suspend and debugging").
Today the kernel arms it when its watchdog driver probes. A candidate that dies before
that (a bad device tree, an early panic with no console) waits for a long press, and
hub#57's "without manual steps" fails for it. #55 must answer whether the boot chain
leaves the SoC watchdog armed into Linux, or whether the bootloader can arm it through
a UEFI protocol, never by touching a raw register
(the Note Air page on docs.glassine.org, "Bricks"). If neither is
possible, the person decides whether a long press for this case is acceptable.

## What the bootloader has to do (for #55)

The build has about 16 bytes free (hub#53), so this is the smallest set that's safe.

**Required:** (the loader runs on every normal start; the answer is
[handback.md](handback.md#the-answer)'s)

1. On `boot=set:<id>` with a `set_rec`, go on to 2; on any other answer, do what
   handback.md says. A `set:` answer with an empty `set_rec` or a malformed one boots
   the default slot.
2. Read the record from the boot partition of the slot it would boot now (the active
   slot, not a partition by name, so a slot switch can't make it read the other slot's
   record) and check it (above), and also that its image id is `<id>` and that the
   lower-case hex of its sha256 is `set_rec`.
3. Allocate a buffer through UEFI (no fixed address, nothing the UEFI memory map
   doesn't cover). Read the extents of the named partition with the block I/O it
   already uses for boot partitions, and compare the sha256.
4. Boot the buffer exactly as an image read from the default slot: the same header
   checks, the same device-tree selection, the same command-line additions.
5. On any failure in 1 to 4, boot the default slot as if the answer were `baseline`. No
   retry and no write to storage.

**Optional,** only if there's room:
- append `glassine.handoff_err=<step>` on a rejected record, so Linux can tell a
  rejected record from an early crash without guessing;
- refuse a record whose partition name isn't `userdata`.

Also for #55 to check, without building anything: nothing in this bootloader reads the
default slot past the image (an AVB footer, for example), and the loader's answer reaches
it unchanged (handback.md's open points).

**How Linux knows the bootloader can do it:** `install` refuses `HANDOFF=blocklist`
unless the sha256 of the whole `BLOCKLIST_ABL_PART` partition (read-only; not the ELF file it holds) is one of the board key
`BLOCKLIST_ABL_SHA256` (space-separated, the builds known to read format 1 and to answer
`set:`). This costs the bootloader nothing. An old bootloader can't be handed anything,
and `install` says so. It doesn't hold for the loader: `install` and `reboot-test` check
that the boot partition's `loader` region holds a valid loader and that the record has
both slots valid, as `glassine-loader-mark request` does.

## The commands with `HANDOFF=blocklist`

Generic behaviour (the checks, `state/kernel`, defer, exit codes) is as
kernel-artifacts.md says. What is specific:

**`install <release>`:**

1. The checks of kernel-artifacts.md, plus:
   - the `abl` check above;
   - the board keeps a loader record on the raw boot partition (`BOOT_FORM=raw`), the
     partition's `loader` region holds a valid loader and the record in use can be
     read (the trial, above);
   - userdata passes the file-system checks above;
   - the default slot is at least `PART_SIZE`;
   - the default image ends before the record area.
2. Pack the image (`lib/glassine-bootimg-pack`) to a temporary file on userdata, so a
   pack that fails leaves an existing candidate alone. Then clear the record: write
   4096 zero bytes and read them back, with the default-image check. A failed clear
   stops the install.
3. Copy the image to `<prefix>/kernel/.<id>.img.new` (allocated, then written in full).
   Then `fsync`, rename it to `<id>.img`,
   `fsync` the directory, `chattr +i`, `sync`. An existing `<id>.img` with the right
   sha256 is kept as it is. One with another sha256 is unlocked (`chattr -i`) and
   removed first, because a rename can't replace an immutable file. That is safe after
   step 2: no record names it any more.
4. Map it with `FIEMAP` and check the extents (above).
5. Read the image back through the raw partition at those extents with `O_DIRECT`, past
   the block device's cache, as the bootloader will, and compare the sha256. On a
   mismatch, remove the file, say so, and exit 1.
6. Write the record (`O_DIRECT`, `O_SYNC`), read it back, and check the default image's
   bytes are unchanged.
7. Name the trial in the loader record: `trial=<id>` and `trial_rec=<sha256>`, and an
   old `request=trial` cleared, written twice so both slots are valid (the writer of
   boot-partition.md; nothing else in the record changes). A failed write leaves no
   candidate: the block-list record is cleared again.
8. `state/kernel`: `candidate`, `candidate_img`, `tries=1` (`gs_write` under
   `state/.lock`).

The block-list record goes first, then the trial, then `state/kernel`, so a cut install
leaves at worst a record, or a record and a trial, and no candidate. A trial with no
request does nothing (the loader takes a request, never a bare `trial`), and a record
with no trial is never read, so both are harmless; the next `install`, `cancel` or boot's
promote clears them.

**`reboot-test`:**
- It refuses during a trial, when the loader can't take a request (no valid loader in
  the `loader` region, a record that can't be read), and below the shutdown switch's
  battery rule (`SWITCH_MIN_CAPACITY`, or the charger), so the trial, and an accept
  inside it, start with enough battery.
- The block-list record must name `candidate_img`, and steps 4 and 5 must pass again.
  This catches a moved or changed file. The loader record must name the candidate as
  `trial` with `trial_rec` = the image's sha256 (a missing trial is written again from
  the manifest). If a check fails, it refuses and names `install`.
- Then `requested=<candidate_img>` goes into `state/kernel`, then `request=trial` into
  the loader record, written last and alone, then once more with no change, so both
  slots hold it (the loader takes a request only from a record with both slots valid).
  A request that can't be written takes `requested` back and refuses. Then the orderly
  plain reboot (`glassine-reboot-clean`, no reason). A reboot that doesn't start takes
  the request and `requested` back.

**Writing the default slot** (accept, `rollback`, `repair`):

1. Keep the default image's own bytes in RAM (`/run`), with the length taken from its
   header, never the whole partition.
2. `state/kernel`: `writing=<id>` and `writing_op=accept`, `rollback` or `repair`
   (kernel-artifacts.md).
3. Write with `O_DIRECT`: the image's first 4 KiB as zeros, then the rest, then its
   first 4 KiB, so a cut write leaves no valid header. Read it back with `O_DIRECT`,
   past the block device's cache, and compare the sha256. One retry. The image ends
   before the record area. Today's `write_dev` reads back through the page cache
   (`dd conv=fsync`, then `head -c`, `sbin/glassine-bootimg:61-75`), so it checks the
   cache, not the eMMC. It changes with this.
4. If both tries fail while Linux runs, the RAM copy from step 1 goes back the same way,
   as today's promote does with its saved slot (`sbin/glassine-bootimg:230-235`).
   - If that passes: `writing` and `writing_op` are cleared, and `state/kernel` is as it
     was before the command, except that a failed accept marks the candidate failed
     (reason `default slot write`). The command exits 1.
   - If it fails too: `repair`'s sources are tried in turn.
   - If none passes: `writing` stays, `status` says the default slot holds no bootable
     image, and the next boot needs the escape in the table below. Nothing reboots by
     itself.

**accept** (`glassine-bootimg-promote`, in the trial, after the health check):

1. Copy `<id>.img` to `state/bootimg/` and check it against its manifest, before it
   replaces anything. A good image of that id already there (a rollback target or a
   seed, installed again) is used as it is. A copy that fails removes only its
   temporary file, marks the candidate failed and leaves the default slot alone. `install` has
   already refused if the system partition had no room. Then write the default slot
   (above) from that copy, with `writing_op=accept`.
2. `state/kernel`: `current` ← the candidate, the old one to `previous`; the candidate
   keys, `requested`, `writing` and `writing_op` cleared.
3. Clear the loader record's `trial`, `trial_rec` and any `request`, written twice so
   both slots are clear (boot-partition.md's writer), then the block-list record. The
   loader's keys go first in every clear below, so nothing can ask for a record that is
   about to go.

So a cold boot without a request runs the accepted kernel (hub#54's last point): yes,
accept writes the default slot. Without that, the accepted kernel would run only on
trial boots.

The two clears matter: the loader reads `trial` and `request` at every start, and the
running system's shutdown step and a soft restart read the record's names (`gp_names`) to
tell the baseline from a set. After accept, the default slot holds the image the trial
named, and no key may still name it.

If accept or `rollback` is cut after its write and before its state write, the next
boot runs the new image from the default slot. kernel-artifacts.md ("A kernel trial")
calls a boot whose `glassine.img=` equals `writing` a **finishing boot**: it is not a
trial, takes no try, and promote completes what `writing_op` names. After a finishing
accept it also clears the record (accept step 3). For an accept, that boot's kernel
already passed the health check in the trial. If the write was cut
before the last header write, nothing in the default slot is bootable (the table
below).

**fail** (promote, when the candidate failed): clear the loader's trial and request and
the block-list record, then the generic failure. The file is kept for `retry`.

**`retry`:** for a failed candidate whose file is still there, steps 4 to 8 of
`install`: the extents and read-back again, the record again, the trial again, then the
candidate keys.
A file whose blocks don't hold its image is removed, and needs `install` again. One
that couldn't be read back is kept, and `retry` can run again.

**`cancel`:** clear the loader's trial and request, then the block-list record (with the
default-image check), then the candidate keys and `requested`. The default image isn't
touched, and the file is kept for a later `install`. A clear that fails is logged, says
which record still names the candidate, and doesn't stop the cancel (the candidate keys
must go, so the recovery's escape routes work). A record that is left is harmless
unless it is the request: a `request=trial` still there starts whatever the block-list
record names, once, so the message of a failed request clear says so.

`glassine-deploy`'s cancel-first (`reset --now`, `rollback` from the recovery) leaves
both records, and promote clears them on the next boot of the default kernel, as it does
any record that doesn't name the candidate. The one window is a request no start has
taken yet: `reboot-test` ran, and the next start was a recovery start (the bootloader
doesn't run the loader for it). The next normal start then boots the cancelled
candidate once, as a trial `state/kernel` no longer knows, and takes the default slot the
start after. The image passed `install`'s checks, and nothing is written for that boot.

**`rollback`:** as kernel-artifacts.md says (it cancels a kernel candidate first). It
refuses below the battery rule. The previous image is written to the default slot
(above, `writing_op=rollback`), then `current` and `previous` swap, and `writing` and
`writing_op` are cleared. The previous image comes from `state/bootimg/`, so a format of
userdata doesn't affect it.

**`repair`** (new, mostly for the recovery): writes a known-good image to the default
slot. Each source is checked against its manifest's sha256 first.
- If `writing` names an accept or a rollback whose image file is there, it writes that
  image and leaves `writing` and `writing_op` as they are, so the next boot finishes
  that operation. For an accept, that image passed the health check.
- Otherwise it writes `current_img`'s image (`writing_op=repair`): from its file, or
  else a fresh pack of `current` from the system partition.

**Files kept:** on userdata, those of `candidate_img` and `failed_img`; in `state/bootimg/`,
those of `current_img`, `previous_img` and `writing`. Others are removed (on userdata
`chattr -i`, then `rm`), never while a record names them.

## Each step that touches the bootloader or a partition

The failure mode and escape route of each step, for the irreversible-operation gate of
#55. The gate's own text isn't in the organization yet
([hub#58](https://github.com/GlassineOS/hub/issues/58)), so this table may need recasting
in its form.

| Step | Writes | If it fails or is cut off | Escape |
|---|---|---|---|
| flash the changed bootloader (#55, once) | `abl` | the bootloader doesn't start: XBL drops to EDL if the signature is rejected; if it starts and crashes, only the drained-battery EDL route is left ([How to undo](https://docs.glassine.org/guides/qualcomm-boot-and-edl/#how-to-undo)) | write the last working `abl` over EDL; the cable tried on this device and the battery charged before the first flash |
| install, retry: the image file | userdata, through ext4 | an incomplete or missing file; no record names it yet | none needed: the next install writes it again |
| install, retry, cancel, accept, fail: the block-list record | 4 KiB of the default slot, 64 KiB before its end | a torn record: the id, `set_rec` and sha256 checks reject it, and the default slot boots | none needed. A write that changed the default image's bytes (a bug) is caught by the before-and-after check, and the RAM copy is written back before the command exits |
| install, retry, cancel, accept, fail: the loader record's `trial` and `trial_rec` | one slot of the loader record on the boot partition, the slot not in use | a cut write leaves the slot not valid and the other slot whole ([handback.md](handback.md#the-loader-record-under-a-parent)); a trial with no request starts nothing | none needed |
| reboot-test: the request | the same, last | a request that is not written: refused, nothing requested. A request written and a cut shutdown: the next start is the trial, as asked. A request the loader can't take (one slot valid): never taken, and promote fails the candidate as `no-boot` | none needed; `cancel` clears a request |
| the loader's own writes at the start | the loader record (`request` cleared, `started`) | as for any start: a cut leaves the old record or the new one | none needed |
| the bootloader's block-list read | nothing | the default slot boots | none needed |
| the trial kernel | nothing before its own health check | a reset, then the default slot; a long press for an early hang (open, above) | a long press |
| accept, rollback, repair: the default image | the default slot | a write that fails while Linux runs: the old image's bytes go back from RAM (above). **A cut write leaves no bootable default image**, with no valid header because the header goes last. The block-list record still names the accepted image, but the loader asks for it only with a request, and nothing can write one without a running Linux; the loader's answer for the next start is the default slot | cover closed at power-on → fastboot → `fastboot oem reboot-recovery` → the recovery runs `glassine-bootimg repair` once it carries it. Until then, the only escape is writing the default slot over EDL from a host. That is also the last resort afterwards |

A cut accept after the default slot is whole and before the clears leaves a block-list
record and a `trial` and `trial_rec` that name the image the default slot holds, and no
request: promote's next boot (the finishing boot, `writing` set) completes the state and
clears both.

The recovery has to carry what `repair` needs: `glassine-bootimg`, and for a fresh pack,
`lib/glassine-bootimg-pack` with its Python. Whether `HANDOFF=blocklist` waits for that
is the person's decision (below).

#55 also says what the bootloader does with a default image that fails its own checks,
including one with no valid header.
If it could boot a valid record then, without a request, the last row would recover by
itself. That is optional and isn't required for a go.

## Board keys

| Key | Note Air | Meaning |
|---|---|---|
| `HANDOFF` | `blocklist` | set only once this page, the writer (#56) and the bootloader side (#55) are done and the board has `BOOT_FORM=raw` with a valid loader in its boot partition. **Decided (the person, 2026-12-06):** it may be switched on before the recovery carries `glassine-bootimg repair` and the packer. The escape route when the default slot can't boot is the same as today's manual write of the kernel: cover closed at power-on, fastboot, then EDL from a host. `repair` comes with the GlassineOS recovery and shortens it, but the first trial doesn't depend on it, since a trial never writes the default slot and only an accept does |
| `BOOT_FORM` | `raw` | the loader record's place: the raw boot partition, which holds the trial and its request |
| `BLOCKLIST_RECORD_PART` | its default slot | the default slot, which holds the record |
| `BLOCKLIST_ABL_PART` | `abl` | the partition the next key's hashes are of |
| `BLOCKLIST_ABL_SHA256` | the sha256 of the whole `BLOCKLIST_ABL_PART` partition (`sha256sum` of the device, as `install` computes it; not of the ABL ELF file inside it) for each build from #55 | the builds known to read format 1 and answer `set:` |
| `LOADER_PARENT_SETS` | `no` | stays: the loader's previous set is empty on this hand-off |

The image partition is `USERDATA_PART`, and the directory is `<USERDATA_PREFIX>/kernel`.
No device constant goes into the tools (principle VI). The key `BLOCKLIST_REBOOT_REASON`
does not exist: no reboot reason takes part.

## Where it lives

- In this repository:
  - [kernel-artifacts.md](kernel-artifacts.md): the hand-off table links here; the
    generic `requested`, `writing` and `writing_op` keys, and the finishing boot in "A
    kernel trial"; with `blocklist`, `state/bootimg/<id>.img` holds only what can go
    back into the default slot.
  - [boot.md](boot.md) and `conf/board.conf.example`: the board keys above.
  - `sbin/glassine-bootimg` and `lib/glassine-kernel.sh`: `install`, `reboot-test`,
    `retry`, `cancel`, `rollback` and the verdict for `blocklist`; no whole-slot copies;
    the default-slot write with `O_DIRECT` and the header last; the loader record's
    trial and request through the writer of `lib/glassine-bootpart.sh`. `repair` is the
    last phase.
  - `lib/glassine-blocklist` (Python): the record's encoding and decoding, the `FIEMAP`
    mapping and checks, and the raw read-back, which promote's `handoff` or `no-boot`
    verdict also uses. Reading the record's id and clearing it are ash, in
    `lib/glassine-kernel.sh`, with the default-image check. The host tests read the
    record with a simulated bootloader reader of their own (`test/blocklist/reader.py`),
    written from the rules above, and the loader's side with a port of its reader
    (`test/bootraw`).
  - `openrc/glassine-bootimg-promote`: accept with `writing`, the finishing boot, fail
    clears both records, the `requested` check.
  - `lib/glassine-bootimg-pack`: the `PART_SIZE - 65536` limit for these boards.
  - `test/blocklist`: host tests for `install`, `accept`, `cancel`, `rollback`, `retry`
    and `reboot-test` on real ext4 and a raw boot partition. They cover:
    - a file whose blocks changed after `install`;
    - a torn record, and a torn loader record slot;
    - a default image that reaches the record area;
    - a cut accept or rollback between its steps, and a finishing boot of each;
    - a failed default-slot write, put back from RAM;
    - a loader that can't take the request (no loader region, one valid slot);
    - a request that isn't written, and a reboot that doesn't start;
    - too many extents;
    - unwritten extents;
    - `reboot-test` during a trial, and the stale request after a cancel.
  - [testing.md](testing.md) and README.md (Kernel updates).
- Elsewhere:
  - the loader asks for no change: it already answers `set:<trial>` with `set_rec` on
    `request=trial` under a parent (GlassineOS/loader, `core/src/plan.rs`);
  - the bootloader (its home: hub#58), with the steps above;
  - the recovery image: `glassine-bootimg repair` and what it needs;
  - the Note Air's device package: `HANDOFF=blocklist` and the keys above, last;
  - docs.glassine.org (Boot flow, the Note Air page), once hub#57 has passed on the
    device.

## Not covered here

- The bootloader patch itself (#55), the writer's code (#56) and the device test (#57).
- Other devices: a board with a spare slot uses `bootpart-test`.
